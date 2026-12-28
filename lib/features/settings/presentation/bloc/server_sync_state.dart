part of 'server_sync_bloc.dart';

/// What the dialog shows about the stored configuration.
///
/// Carries [endpoint] (never a secret) and whether a token exists —
/// never the token itself.
class ServerSyncInfo extends Equatable {
  final String endpoint;
  final bool hasToken;
  final String? libraryVersion;
  final DateTime? lastSyncedAt;

  const ServerSyncInfo({
    required this.endpoint,
    required this.hasToken,
    this.libraryVersion,
    this.lastSyncedAt,
  });

  @override
  List<Object?> get props => [endpoint, hasToken, libraryVersion, lastSyncedAt];
}

abstract class ServerSyncState extends Equatable {
  const ServerSyncState();
}

class ServerSyncInitial extends ServerSyncState {
  const ServerSyncInitial();

  @override
  List<Object?> get props => [];
}

class ServerSyncLoading extends ServerSyncState {
  /// Last known configuration, or null before the first read finishes.
  final ServerSyncInfo? info;

  const ServerSyncLoading({this.info});

  @override
  List<Object?> get props => [info];
}

class ServerSyncLoaded extends ServerSyncState {
  final ServerSyncInfo info;

  /// True for the state right after a save, so the dialog can confirm it.
  final bool justSaved;

  const ServerSyncLoaded({required this.info, this.justSaved = false});

  @override
  List<Object?> get props => [info, justSaved];
}

class ServerSyncSuccess extends ServerSyncState {
  final LibrarySyncResult result;
  final ServerSyncInfo info;

  const ServerSyncSuccess({required this.result, required this.info});

  @override
  List<Object?> get props => [result, info];
}

/// A backup upload landed; the server stored it as [storedName].
class ServerSyncBackupSuccess extends ServerSyncState {
  final ServerSyncInfo info;
  final String storedName;

  const ServerSyncBackupSuccess({required this.info, required this.storedName});

  @override
  List<Object?> get props => [info, storedName];
}

/// A sync (or its configuration) failed. Carries only the failure type,
/// the host and the HTTP status — enough for the dialog's message and
/// nothing that could leak a credential.
class ServerSyncFailureState extends ServerSyncState {
  final ServerSyncInfo info;
  final LibrarySyncFailureType type;
  final String? host;
  final int? statusCode;

  const ServerSyncFailureState({
    required this.info,
    required this.type,
    this.host,
    this.statusCode,
  });

  @override
  List<Object?> get props => [info, type, host, statusCode];
}
