part of 'server_sync_bloc.dart';

abstract class ServerSyncEvent extends Equatable {
  const ServerSyncEvent();
}

/// The dialog opened: load the stored configuration into state.
class ServerSyncLoadRequested extends ServerSyncEvent {
  const ServerSyncLoadRequested();

  @override
  List<Object?> get props => [];
}

/// Upload a journal backup with the stored configuration.
class ServerSyncBackupRequested extends ServerSyncEvent {
  const ServerSyncBackupRequested();

  @override
  List<Object?> get props => [];
}

/// Save the typed [endpoint] and, when non-blank, [token].
class ServerSyncSaveRequested extends ServerSyncEvent {
  final String endpoint;
  final String token;

  const ServerSyncSaveRequested({required this.endpoint, required this.token});

  @override
  // The token is part of the event's identity for the handler, but an
  // Equatable props list ends up in logs and test failures — keep it out.
  List<Object?> get props => [endpoint];
}

/// Save the typed configuration, then run a sync with it.
class ServerSyncNowRequested extends ServerSyncEvent {
  final String endpoint;
  final String token;

  const ServerSyncNowRequested({required this.endpoint, required this.token});

  @override
  List<Object?> get props => [endpoint];
}
