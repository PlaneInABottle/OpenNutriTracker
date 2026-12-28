import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:opennutritracker/core/utils/secure_app_storage_provider.dart';

/// Stores the library-sync configuration: the server address the user
/// entered (empty until they do — there is no compiled-in server), the
/// access token for it, the shared library version the last successful
/// sync landed, and when that sync happened.
///
/// The diary phase's version marker and applied entry ids are per
/// profile and live in the encrypted DiarySyncBox instead — sharing
/// one marker across profiles would make a second profile skip its own
/// diary import (see DiarySyncStore).
///
/// Same shape as [AiCredentialStorage]: everything lives in the platform
/// keystore behind [SecureAppStorageProvider.secureAppStorage], so the
/// token is never in Hive or preferences. Nothing in here logs a value —
/// the token in particular must never reach a log line.
/// Secure storage could not be read or written. Carries no underlying
/// platform message and no stored value, so it is safe to log and surface.
class LibrarySyncStorageException implements Exception {
  const LibrarySyncStorageException();

  @override
  String toString() => 'LibrarySyncStorageException';
}

class LibrarySyncCredentials {
  static const _endpointTag = 'LibrarySyncEndpointTag';
  static const _tokenTag = 'LibrarySyncTokenTag';
  static const _versionTag = 'LibrarySyncVersionTag';
  // v1 stored a device-global diary marker under this tag; kept only so
  // [clearAll] removes it from installs upgrading from that build.
  static const _legacyDiaryVersionTag = 'LibrarySyncDiaryVersionTag';
  static const _syncedAtTag = 'LibrarySyncSyncedAtTag';

  final FlutterSecureStorage _storage;

  LibrarySyncCredentials([FlutterSecureStorage? storage])
    : _storage = storage ?? SecureAppStorageProvider.secureAppStorage;

  /// [endpoint] as a requestable base address, or null when what was
  /// typed cannot be requested at all.
  ///
  /// `https` is required — the token travels in its header, and Android's
  /// cleartext policy refuses plaintext besides. The one exception is a
  /// developer talking to a server on this device or machine:
  /// `localhost` and `127.0.0.1`. An `http://` tailnet address is
  /// rejected rather than silently downgraded; the dialog shows why.
  /// The scheme is never guessed on the user's behalf. A path the user
  /// typed is kept as typed, minus a trailing slash, so a
  /// reverse-proxied prefix survives.
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (_, stackTrace) {
      Error.throwWithStackTrace(
        const LibrarySyncStorageException(),
        stackTrace,
      );
    }
  }

  static Uri? normalizeEndpoint(String endpoint) {
    final uri = Uri.tryParse(endpoint.trim());
    if (uri == null) return null;
    if (uri.host.isEmpty) return null;
    final isLocalDevHost = uri.host == 'localhost' || uri.host == '127.0.0.1';
    final allowedScheme =
        uri.scheme == 'https' || (uri.scheme == 'http' && isLocalDevHost);
    if (!allowedScheme) return null;
    final path = uri.path.endsWith('/')
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;
    return uri.replace(path: path);
  }

  /// The host part of [endpoint] and nothing else — the only piece of an
  /// endpoint an error message or log line may carry.
  static String? hostOf(String endpoint) {
    final uri = Uri.tryParse(endpoint.trim());
    if (uri == null || uri.host.isEmpty) return null;
    return uri.host;
  }

  /// The stored server address, or empty when nothing usable is
  /// stored. Empty is the not-configured state: the sync refuses with
  /// `notConfigured` rather than falling back to any compiled-in
  /// address.
  Future<String> readEndpoint() async {
    final value = await _guard(() => _storage.read(key: _endpointTag));
    if (value == null || value.isEmpty) return '';
    return normalizeEndpoint(value)?.toString() ?? '';
  }

  /// Stores [endpoint] in its normalized form. An address that cannot be
  /// requested is refused rather than stored; a blank one clears the
  /// stored value, which then reads back as empty (not configured).
  Future<void> writeEndpoint(String endpoint) async {
    final trimmed = endpoint.trim();
    if (trimmed.isEmpty) {
      await _guard(() => _storage.delete(key: _endpointTag));
      return;
    }
    final normalized = normalizeEndpoint(trimmed);
    if (normalized == null) return;
    await _guard(
      () => _storage.write(key: _endpointTag, value: normalized.toString()),
    );
  }

  /// The stored access token, or null when none is stored.
  Future<String?> readToken() async {
    final value = await _guard(() => _storage.read(key: _tokenTag));
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  /// Stores [token]. A blank token clears the stored one rather than
  /// storing an empty credential that would fail later as a puzzling 401.
  Future<void> writeToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await _guard(() => _storage.delete(key: _tokenTag));
      return;
    }
    await _guard(() => _storage.write(key: _tokenTag, value: trimmed));
  }

  /// The library version the last successful sync wrote, or null when no
  /// sync has completed on this device.
  Future<String?> readVersion() async {
    final value = await _guard(() => _storage.read(key: _versionTag));
    if (value == null || value.isEmpty) return null;
    return value;
  }

  Future<void> writeVersion(String version) =>
      _guard(() => _storage.write(key: _versionTag, value: version));

  /// When the last successful sync finished, or null when none has.
  Future<DateTime?> readSyncedAt() async {
    final value = await _guard(() => _storage.read(key: _syncedAtTag));
    if (value == null || value.isEmpty) return null;
    return DateTime.tryParse(value);
  }

  Future<void> writeSyncedAt(DateTime syncedAt) => _guard(
    () => _storage.write(key: _syncedAtTag, value: syncedAt.toIso8601String()),
  );

  /// Removes the server address, token, library version, legacy diary
  /// marker and last-sync time. Used by the profile-data reset, which
  /// treats these device-wide credentials as leaving with the profile so
  /// the next person cannot sync against the previous user's server.
  Future<void> clearAll() => _guard(
    () => Future.wait([
      _storage.delete(key: _endpointTag),
      _storage.delete(key: _tokenTag),
      _storage.delete(key: _versionTag),
      _storage.delete(key: _legacyDiaryVersionTag),
      _storage.delete(key: _syncedAtTag),
    ]),
  );
}
