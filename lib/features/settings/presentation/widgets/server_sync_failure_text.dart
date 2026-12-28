import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/generated/l10n.dart';

/// The user-facing words for a sync failure. Host and status only — the
/// same rule [LibrarySyncFailure] itself follows.
String serverSyncFailureText(
  S s, {
  required LibrarySyncFailureType type,
  String? host,
  int? statusCode,
}) {
  final resolvedHost = host ?? 'server';
  return switch (type) {
    LibrarySyncFailureType.notConfigured =>
      s.serverSyncFailureNotConfiguredLabel,
    LibrarySyncFailureType.unreachable => s.serverSyncFailureUnreachableLabel(
      resolvedHost,
    ),
    LibrarySyncFailureType.unauthorized => s.serverSyncFailureUnauthorizedLabel(
      resolvedHost,
    ),
    LibrarySyncFailureType.notFound => s.serverSyncFailureNotFoundLabel(
      resolvedHost,
    ),
    LibrarySyncFailureType.serverError => s.serverSyncFailureServerErrorLabel(
      resolvedHost,
      statusCode?.toString() ?? '-',
    ),
    LibrarySyncFailureType.badPayload => s.serverSyncFailureBadPayloadLabel(
      resolvedHost,
    ),
    LibrarySyncFailureType.payloadTooLarge =>
      s.serverSyncFailurePayloadTooLargeLabel,
    LibrarySyncFailureType.checksumMismatch =>
      s.serverSyncFailureChecksumMismatchLabel(resolvedHost),
    LibrarySyncFailureType.storageError => s.serverSyncFailureStorageErrorLabel,
  };
}
