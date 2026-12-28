import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/core/utils/tracked_day_lock.dart';
import 'package:opennutritracker/features/settings/domain/library_sync_result.dart';
import 'package:opennutritracker/features/settings/domain/usecase/backup_library_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/sync_library_usecase.dart';

part 'server_sync_event.dart';

part 'server_sync_state.dart';

/// Drives the server-sync dialog: loading the stored configuration,
/// saving a new endpoint/token, and running a sync.
///
/// The token is written through to secure storage and never held in a
/// state, so a state object can be logged or inspected without leaking
/// it. Failures carry only the failure type, the host and the HTTP
/// status (see [LibrarySyncFailure]).
class ServerSyncBloc extends Bloc<ServerSyncEvent, ServerSyncState> {
  static final _log = Logger('ServerSyncBloc');

  final SyncLibraryUsecase _syncLibraryUsecase;
  final BackupLibraryUsecase _backupUsecase;
  final LibrarySyncCredentials _credentials;
  final void Function()? _onDataChanged;
  ServerSyncInfo? _lastInfo;

  /// Serialises load/save/sync/backup handlers: set synchronously before the
  /// first await, cleared when the handler finishes. A second event that
  /// arrives while one is in flight is dropped rather than racing the
  /// credential writes or starting a second sync.
  var _busy = false;

  ServerSyncBloc(
    this._syncLibraryUsecase,
    this._backupUsecase,
    this._credentials, {
    void Function()? onDataChanged,
  }) : _onDataChanged = onDataChanged,
       super(const ServerSyncInitial()) {
    on<ServerSyncLoadRequested>((event, emit) async {
      if (_busy) return;
      _busy = true;
      try {
        emit(ServerSyncLoading(info: _lastInfo));
        try {
          emit(ServerSyncLoaded(info: await _readInfo()));
        } catch (e, stackTrace) {
          _log.severe('Loading server sync settings failed', e, stackTrace);
          emit(
            ServerSyncFailureState(
              info: _cachedInfo,
              type: LibrarySyncFailureType.storageError,
            ),
          );
        }
      } finally {
        _busy = false;
      }
    });

    on<ServerSyncSaveRequested>((event, emit) async {
      if (_busy) return;
      _busy = true;
      final startedOn = ProfileStamp.now();
      try {
        // Loading is emitted before the first await so the dialog disables
        // Save, Update now and Backup immediately while the secure-storage
        // writes run, instead of silently dropping a follow-up tap.
        emit(ServerSyncLoading(info: _lastInfo));
        try {
          final saved = await _saveConfiguration(
            event.endpoint,
            event.token,
            startedOn: startedOn,
          );
          emit(ServerSyncLoaded(info: await _readInfo(), justSaved: saved));
        } catch (e, stackTrace) {
          _log.severe('Saving server sync settings failed', e, stackTrace);
          emit(
            ServerSyncFailureState(
              info: await _safeReadInfo(),
              type: LibrarySyncFailureType.storageError,
            ),
          );
        }
      } finally {
        _busy = false;
      }
    });

    on<ServerSyncNowRequested>((event, emit) async {
      if (_busy) return;
      _busy = true;
      final startedOn = ProfileStamp.now();
      try {
        emit(ServerSyncLoading(info: _lastInfo));
        // Update now is also a save: what is typed in the dialog is what
        // the sync must use, pressed in either order.
        try {
          final saved = await _saveConfiguration(
            event.endpoint,
            event.token,
            startedOn: startedOn,
          );
          if (!saved) {
            // A profile reset/switch overtook this request while it waited
            // to write: do not start a sync that would read cleared
            // credentials or repopulate the reset profile.
            emit(ServerSyncLoaded(info: await _readInfo()));
            return;
          }
        } catch (e, stackTrace) {
          _log.severe('Saving server sync settings failed', e, stackTrace);
          emit(
            ServerSyncFailureState(
              info: await _safeReadInfo(),
              type: LibrarySyncFailureType.storageError,
            ),
          );
          return;
        }
        await _runSync(emit);
      } finally {
        _busy = false;
      }
    });

    on<ServerSyncQuickUpdateRequested>((event, emit) async {
      if (_busy) return;
      _busy = true;
      try {
        // Emit Loading before any await so the chip disables immediately,
        // and a repeated tap while setup is still incomplete transitions
        // Loading -> Failure again instead of deduplicating an identical
        // Failure state (which would make the chip look unresponsive after
        // the setup dialog is dismissed without saving).
        emit(ServerSyncLoading(info: _lastInfo));
        final ServerSyncInfo info;
        try {
          info = await _readInfo();
        } catch (e, stackTrace) {
          _log.severe('Loading server sync settings failed', e, stackTrace);
          emit(
            ServerSyncFailureState(
              info: _cachedInfo,
              type: LibrarySyncFailureType.storageError,
            ),
          );
          return;
        }
        if (info.endpoint.isEmpty ||
            LibrarySyncCredentials.normalizeEndpoint(info.endpoint) == null ||
            !info.hasToken) {
          emit(
            ServerSyncFailureState(
              info: info,
              type: LibrarySyncFailureType.notConfigured,
              host: LibrarySyncCredentials.hostOf(info.endpoint),
            ),
          );
          return;
        }
        await _runSync(emit);
      } finally {
        _busy = false;
      }
    });

    on<ServerSyncBackupRequested>((event, emit) async {
      if (_busy) return;
      _busy = true;
      try {
        emit(ServerSyncLoading(info: _lastInfo));
        try {
          final storedName = await _backupUsecase.run();
          emit(
            ServerSyncBackupSuccess(
              info: await _readInfo(),
              storedName: storedName,
            ),
          );
        } on LibrarySyncFailure catch (failure) {
          _log.warning(
            'Library backup failed (${failure.type.name}, '
            'host: ${failure.host}, status: ${failure.statusCode})',
          );
          emit(
            ServerSyncFailureState(
              info: await _safeReadInfo(),
              type: failure.type,
              host: failure.host,
              statusCode: failure.statusCode,
            ),
          );
        } on LibrarySyncStorageException catch (e, stackTrace) {
          _log.severe(
            'Library backup could not access secure storage',
            e,
            stackTrace,
          );
          emit(
            ServerSyncFailureState(
              info: await _safeReadInfo(),
              type: LibrarySyncFailureType.storageError,
            ),
          );
        } catch (e, stackTrace) {
          _log.severe('Library backup failed unexpectedly', e, stackTrace);
          emit(
            ServerSyncFailureState(
              info: await _safeReadInfo(),
              type: LibrarySyncFailureType.serverError,
            ),
          );
        }
      } finally {
        _busy = false;
      }
    });
  }

  /// Runs the sync and maps both known and unexpected failures into a
  /// [ServerSyncFailureState]. The caller owns [_busy] and the Loading
  /// emission, so Now can save typed configuration first while Quick uses
  /// the stored configuration as-is.
  Future<void> _runSync(Emitter<ServerSyncState> emit) async {
    try {
      final result = await _syncLibraryUsecase.run();
      emit(ServerSyncSuccess(result: result, info: await _safeReadInfo()));
      if (result.hasDataChanges) _notifyDataChanged();
    } on LibrarySyncFailure catch (failure) {
      _log.warning(
        'Library sync failed (${failure.type.name}, '
        'host: ${failure.host}, status: ${failure.statusCode})',
      );
      emit(
        ServerSyncFailureState(
          info: await _safeReadInfo(),
          type: failure.type,
          host: failure.host,
          statusCode: failure.statusCode,
        ),
      );
    } on LibrarySyncStorageException catch (e, stackTrace) {
      _log.severe(
        'Library sync could not access secure storage',
        e,
        stackTrace,
      );
      emit(
        ServerSyncFailureState(
          info: await _safeReadInfo(),
          type: LibrarySyncFailureType.storageError,
        ),
      );
    } catch (e, stackTrace) {
      _log.severe('Library sync failed unexpectedly', e, stackTrace);
      emit(
        ServerSyncFailureState(
          info: await _safeReadInfo(),
          type: LibrarySyncFailureType.serverError,
        ),
      );
    }
  }

  /// Runs the post-sync refresh callback; a listener failing must not turn
  /// a completed sync into a failure.
  void _notifyDataChanged() {
    final callback = _onDataChanged;
    if (callback == null) return;
    try {
      callback();
    } catch (e, stackTrace) {
      _log.warning('Post-sync refresh callback failed', e, stackTrace);
    }
  }

  /// Stores the typed endpoint (normalized) and, when a token was typed,
  /// the token. A blank token field means "keep the saved one" — the
  /// stored token is write-only in the dialog and is never read back
  /// into a text field.
  ///
  /// The writes run under the tracked-day lock and only while [startedOn]
  /// is still the active profile. That serializes them with a profile reset
  /// (which holds the same lock while it bumps the generation and clears
  /// these credentials): a save that reaches the lock before the reset
  /// lands before the clear, and one that arrives after it is skipped
  /// instead of restoring pre-reset credentials after the wipe. Returns
  /// false when the request was abandoned because the profile changed.
  Future<bool> _saveConfiguration(
    String endpoint,
    String token, {
    required ProfileStamp startedOn,
  }) async {
    final saved = await withTrackedDayLockOnProfile<bool>(() async {
      await _credentials.writeEndpoint(endpoint);
      if (token.trim().isNotEmpty) {
        await _credentials.writeToken(token);
      }
      return true;
    }, startedOn: startedOn);
    return saved ?? false;
  }

  ServerSyncInfo get _cachedInfo =>
      _lastInfo ?? const ServerSyncInfo(endpoint: '', hasToken: false);

  Future<ServerSyncInfo> _readInfo() async {
    final token = await _credentials.readToken();
    final info = ServerSyncInfo(
      endpoint: await _credentials.readEndpoint(),
      hasToken: token != null,
      libraryVersion: await _credentials.readVersion(),
      lastSyncedAt: await _credentials.readSyncedAt(),
    );
    _lastInfo = info;
    return info;
  }

  /// Reads the stored configuration, falling back to the last known value
  /// when secure storage itself fails so an error path can still emit a
  /// terminal failure state instead of staying in Loading forever.
  Future<ServerSyncInfo> _safeReadInfo() async {
    try {
      return await _readInfo();
    } catch (e, stackTrace) {
      _log.warning('Reading server sync settings failed', e, stackTrace);
      return _cachedInfo;
    }
  }
}
