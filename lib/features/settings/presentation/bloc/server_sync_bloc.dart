import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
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

  ServerSyncBloc(
    this._syncLibraryUsecase,
    this._backupUsecase,
    this._credentials,
  ) : super(const ServerSyncInitial()) {
    on<ServerSyncLoadRequested>((event, emit) async {
      emit(ServerSyncLoaded(info: await _readInfo()));
    });

    on<ServerSyncSaveRequested>((event, emit) async {
      await _saveConfiguration(event.endpoint, event.token);
      emit(ServerSyncLoaded(info: await _readInfo(), justSaved: true));
    });

    on<ServerSyncNowRequested>((event, emit) async {
      final info = await _readInfo();
      emit(ServerSyncLoading(info: info));
      try {
        // Update now is also a save: what is typed in the dialog is what
        // the sync must use, pressed in either order.
        await _saveConfiguration(event.endpoint, event.token);
        final result = await _syncLibraryUsecase.run();
        emit(ServerSyncSuccess(result: result, info: await _readInfo()));
      } on LibrarySyncFailure catch (failure) {
        _log.warning(
          'Library sync failed (${failure.type.name}, '
          'host: ${failure.host}, status: ${failure.statusCode})',
        );
        emit(
          ServerSyncFailureState(
            info: await _readInfo(),
            type: failure.type,
            host: failure.host,
            statusCode: failure.statusCode,
          ),
        );
      } catch (e, stackTrace) {
        _log.severe('Library sync failed unexpectedly', e, stackTrace);
        emit(
          ServerSyncFailureState(
            info: await _readInfo(),
            type: LibrarySyncFailureType.serverError,
          ),
        );
      }
    });

    on<ServerSyncBackupRequested>((event, emit) async {
      emit(ServerSyncLoading(info: await _readInfo()));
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
            info: await _readInfo(),
            type: failure.type,
            host: failure.host,
            statusCode: failure.statusCode,
          ),
        );
      } catch (e, stackTrace) {
        _log.severe('Library backup failed unexpectedly', e, stackTrace);
        emit(
          ServerSyncFailureState(
            info: await _readInfo(),
            type: LibrarySyncFailureType.serverError,
          ),
        );
      }
    });
  }

  /// Stores the typed endpoint (normalized) and, when a token was typed,
  /// the token. A blank token field means "keep the saved one" — the
  /// stored token is write-only in the dialog and is never read back
  /// into a text field.
  Future<void> _saveConfiguration(String endpoint, String token) async {
    await _credentials.writeEndpoint(endpoint);
    if (token.trim().isNotEmpty) {
      await _credentials.writeToken(token);
    }
  }

  Future<ServerSyncInfo> _readInfo() async {
    final token = await _credentials.readToken();
    return ServerSyncInfo(
      endpoint: await _credentials.readEndpoint(),
      hasToken: token != null,
      libraryVersion: await _credentials.readVersion(),
      lastSyncedAt: await _credentials.readSyncedAt(),
    );
  }
}
