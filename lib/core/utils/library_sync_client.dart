import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:opennutritracker/core/utils/app_const.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/core/utils/ont_http_client.dart';

/// How long a library-sync request may take before the server counts as
/// unreachable. The library is small static files, so ten seconds is a
/// generous budget for a server that is actually up.
const librarySyncTimeout = Duration(seconds: 10);

/// The largest manifest/CSV response body the sync will accept, in bytes.
const librarySyncMaxBodyBytes = 5 * 1024 * 1024;

/// The largest diary response body the sync will accept, in bytes.
///
/// The diary grows with every logged meal and has no small server-side cap,
/// so it gets its own much larger budget instead of sharing the manifest/CSV
/// limit (which made older, valid diaries fail permanently).
const librarySyncMaxDiaryBytes = 25 * 1024 * 1024;

/// The largest photo the sync will accept, in bytes. A synced photo is a
/// compressed WebP thumbnail, so ten megabytes is already far above any
/// legitimate file; anything bigger is treated as a failed integrity
/// check rather than written to disk.
const librarySyncMaxPhotoBytes = 10 * 1024 * 1024;

/// How long a backup upload may take. A journal backup is the one
/// payload that can be megabytes, so it gets more than the ten seconds
/// a manifest or CSV gets.
const librarySyncBackupTimeout = Duration(seconds: 20);

/// The largest backup body this client will send, in bytes. Checked
/// before anything is posted; the server enforces its own limit too.
const librarySyncMaxBackupBytes = 10 * 1024 * 1024;

/// Why a library sync could not complete.
///
/// The token and the full request URL never appear in a failure: it
/// carries only the host and the HTTP status, which is all a log line or
/// an error message may say about a configured server.
enum LibrarySyncFailureType {
  notConfigured,
  unreachable,
  unauthorized,
  notFound,
  serverError,
  badPayload,
  payloadTooLarge,
  checksumMismatch,
  storageError,
}

class LibrarySyncFailure implements Exception {
  final LibrarySyncFailureType type;
  final String? host;
  final int? statusCode;

  const LibrarySyncFailure(this.type, {this.host, this.statusCode});

  @override
  String toString() =>
      'LibrarySyncFailure(${type.name}, host: $host, status: $statusCode)';
}

/// One file the manifest advertises: where to fetch it and the sha256
/// its bytes must hash to before anything is written.
class LibrarySyncFileRef {
  final String url;
  final String sha256;
  final int bytes;

  const LibrarySyncFileRef({
    required this.url,
    required this.sha256,
    required this.bytes,
  });

  static final _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

  /// The file described by [json], or null when it is not the shape the
  /// frozen server contract promises.
  static LibrarySyncFileRef? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final url = json['url'];
    final sha256 = json['sha256'];
    final bytes = json['bytes'];
    if (url is! String || url.isEmpty) return null;
    if (sha256 is! String || !_sha256Pattern.hasMatch(sha256)) return null;
    if (bytes is! int || bytes < 0) return null;
    return LibrarySyncFileRef(url: url, sha256: sha256, bytes: bytes);
  }

  /// Whether [value] is a 64-hex sha256 — the shape both files and photos
  /// carry in the manifest.
  static bool isSha256(String value) => _sha256Pattern.hasMatch(value);
}

/// One photo the manifest advertises for the local record named [name].
///
/// [kind] is `recipe` or `meal`; [path] is the slug the photo is stored
/// under on this device (`recipe_images/...` or `meal_images/...`), and
/// also where it is fetched from, under `/v1/library/photos/`. The path
/// is only a claim until the sync validates it — see
/// `SyncLibraryUsecase.validatedPhotoPath`, which a path must pass before
/// it is ever handed to the storage helper.
class LibrarySyncPhotoRef {
  final String kind;
  final String name;
  final String path;
  final String sha256;
  final int bytes;

  const LibrarySyncPhotoRef({
    required this.kind,
    required this.name,
    required this.path,
    required this.sha256,
    required this.bytes,
  });

  /// The photo described by [json], or null when it is not the shape the
  /// frozen server contract promises. Semantic path checks (prefix,
  /// segments, extension) are deliberately not made here: an unusable
  /// path is a per-photo skip the sync counts, not a reason to reject
  /// the whole manifest.
  static LibrarySyncPhotoRef? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final kind = json['kind'];
    final name = json['name'];
    final path = json['path'];
    final sha = json['sha256'];
    final bytes = json['bytes'];
    if (kind != 'recipe' && kind != 'meal') return null;
    if (name is! String || name.isEmpty) return null;
    if (path is! String || path.isEmpty) return null;
    if (sha is! String || !LibrarySyncFileRef.isSha256(sha)) return null;
    if (bytes is! int || bytes < 0) return null;
    return LibrarySyncPhotoRef(
      kind: kind as String,
      name: name,
      path: path,
      sha256: sha,
      bytes: bytes,
    );
  }
}

/// One favourite the manifest asks this device to star: the record of
/// [kind] (`meal` or `recipe`) called [name]. Additive only — a
/// favourite the server does not list is never removed for that.
class LibrarySyncFavouriteRef {
  final String kind;
  final String name;

  const LibrarySyncFavouriteRef({required this.kind, required this.name});

  static LibrarySyncFavouriteRef? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final kind = json['kind'];
    final name = json['name'];
    if (kind != 'meal' && kind != 'recipe') return null;
    if (name is! String || name.isEmpty) return null;
    return LibrarySyncFavouriteRef(kind: kind as String, name: name);
  }
}

/// One custom activity template the manifest carries: saved by [name],
/// so a later sync with the same name updates it in place.
class LibrarySyncActivityTemplateRef {
  final String name;
  final double typicalKcal;
  final String notes;

  const LibrarySyncActivityTemplateRef({
    required this.name,
    required this.typicalKcal,
    this.notes = '',
  });

  static LibrarySyncActivityTemplateRef? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final name = json['name'];
    final kcal = json['typical_kcal'];
    final notes = json['notes'];
    if (name is! String || name.isEmpty) return null;
    // The server accepts finite non-negative numbers up to 10000 kcal and
    // the stored template keeps a double (activity kcal can be fractional),
    // so mirror that bound rather than accepting huge doubles.
    if (kcal is! num) return null;
    final kcalValue = kcal.toDouble();
    if (!kcalValue.isFinite || kcalValue < 0 || kcalValue > 10000) {
      return null;
    }
    if (notes != null && notes is! String) return null;
    return LibrarySyncActivityTemplateRef(
      name: name,
      typicalKcal: kcalValue,
      notes: (notes as String?) ?? '',
    );
  }
}

/// The parsed `GET /v1/library/manifest` answer.
class LibrarySyncManifest {
  final int schema;
  final String libraryVersion;
  final String? generatedAt;
  final Map<String, LibrarySyncFileRef> files;

  /// Photos to apply after the CSVs. Empty for a manifest without the
  /// (backwards-compatible) `photos` section.
  final List<LibrarySyncPhotoRef> photos;

  /// Favourites to star after photos and templates. Additive only.
  final List<LibrarySyncFavouriteRef> favourites;

  /// Custom activity templates to upsert by name.
  final List<LibrarySyncActivityTemplateRef> activityTemplates;

  const LibrarySyncManifest({
    required this.schema,
    required this.libraryVersion,
    this.generatedAt,
    required this.files,
    this.photos = const [],
    this.favourites = const [],
    this.activityTemplates = const [],
  });

  LibrarySyncFileRef? get mealsFile => files['meals'];
  LibrarySyncFileRef? get recipesFile => files['recipes'];
  LibrarySyncFileRef? get diaryFile => files['diary'];

  /// The manifest in [body], or null when the body is not one.
  static LibrarySyncManifest? tryParse(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    final schema = decoded['schema'];
    final version = decoded['library_version'];
    final filesJson = decoded['files'];
    if (schema != 1) return null;
    if (version is! String || version.isEmpty) return null;
    if (filesJson is! Map<String, dynamic>) return null;
    final files = <String, LibrarySyncFileRef>{};
    for (final entry in filesJson.entries) {
      final file = LibrarySyncFileRef.fromJson(entry.value);
      if (file == null) return null;
      files[entry.key] = file;
    }
    if (!files.containsKey('meals') || !files.containsKey('recipes')) {
      return null;
    }
    final photos = <LibrarySyncPhotoRef>[];
    final photosJson = decoded['photos'];
    if (photosJson != null) {
      if (photosJson is! List) return null;
      for (final entry in photosJson) {
        final photo = LibrarySyncPhotoRef.fromJson(entry);
        if (photo == null) return null;
        photos.add(photo);
      }
    }
    final favourites = <LibrarySyncFavouriteRef>[];
    final favouritesJson = decoded['favourites'];
    if (favouritesJson != null) {
      if (favouritesJson is! List) return null;
      for (final entry in favouritesJson) {
        final favourite = LibrarySyncFavouriteRef.fromJson(entry);
        if (favourite == null) return null;
        favourites.add(favourite);
      }
    }
    final templates = <LibrarySyncActivityTemplateRef>[];
    final templatesJson = decoded['activity_templates'];
    if (templatesJson != null) {
      if (templatesJson is! List) return null;
      for (final entry in templatesJson) {
        final template = LibrarySyncActivityTemplateRef.fromJson(entry);
        if (template == null) return null;
        templates.add(template);
      }
    }
    final generatedAt = decoded['generated_at'];
    return LibrarySyncManifest(
      schema: schema as int,
      libraryVersion: version,
      generatedAt: generatedAt is String ? generatedAt : null,
      files: files,
      photos: photos,
      favourites: favourites,
      activityTemplates: templates,
    );
  }
}

/// Talks to the library-sync server.
///
/// The transport is injectable so tests can answer with a `MockClient`;
/// left alone this wraps a plain client in [ONTHttpClient], the same
/// user-agent treatment the OFF data source gets. Every failure is a
/// [LibrarySyncFailure] — this client never throws anything else, and
/// never logs the token, the full URL or a response body.
class LibrarySyncClient {
  static final _log = Logger('LibrarySyncClient');

  final http.Client _client;
  final Duration timeout;

  LibrarySyncClient({http.Client? client, this.timeout = librarySyncTimeout})
    : _client =
          client ?? ONTHttpClient(AppConst.userAgentAppName, http.Client());

  /// Fetches and parses the manifest at [endpoint].
  Future<LibrarySyncManifest> fetchManifest({
    required String endpoint,
    required String token,
  }) async {
    final base = _baseOrThrow(endpoint, token);
    final host = LibrarySyncCredentials.hostOf(endpoint);
    final uri = _join(base, '/v1/library/manifest');
    final response = await _get(uri, token, host, accept: 'application/json');
    if (response.bodyBytes.length > librarySyncMaxBodyBytes) {
      throw _tooLarge(host, response.statusCode);
    }
    // Decoded by hand: Response.body falls back to latin1 without a
    // charset header, which mangles the non-ASCII record names a
    // manifest carries in its photos section.
    final String manifestBody;
    try {
      manifestBody = utf8.decode(response.bodyBytes);
    } on FormatException {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.badPayload,
        host: host,
        statusCode: response.statusCode,
      );
    }
    final manifest = LibrarySyncManifest.tryParse(manifestBody);
    if (manifest == null) {
      _log.warning('Manifest from $host was not a library manifest');
      throw LibrarySyncFailure(
        LibrarySyncFailureType.badPayload,
        host: host,
        statusCode: response.statusCode,
      );
    }
    _log.info('Library manifest fetched from $host');
    return manifest;
  }

  /// Fetches [file] and returns its decoded text.
  ///
  /// The bytes are checked against the manifest before anything is
  /// returned: the size limit, the advertised byte count, the sha256,
  /// and the `ETag` when the server sends one (the contract pins it to
  /// the same sha256). A mismatch is
  /// [LibrarySyncFailureType.checksumMismatch] and no content reaches
  /// the caller.
  Future<String> fetchCsv({
    required String endpoint,
    required String token,
    required LibrarySyncFileRef file,
  }) => _fetchTextFile(
    endpoint: endpoint,
    token: token,
    file: file,
    accept: 'text/csv',
  );

  /// Fetches a JSON document [file] and returns its decoded text.
  ///
  /// Same URL resolution and integrity contract as [fetchCsv]; only the
  /// advertised `Accept` media type differs.
  Future<String> fetchJsonFile({
    required String endpoint,
    required String token,
    required LibrarySyncFileRef file,
  }) => _fetchTextFile(
    endpoint: endpoint,
    token: token,
    file: file,
    accept: 'application/json',
    maxBytes: librarySyncMaxDiaryBytes,
  );

  Future<String> _fetchTextFile({
    required String endpoint,
    required String token,
    required LibrarySyncFileRef file,
    required String accept,
    int maxBytes = librarySyncMaxBodyBytes,
  }) async {
    final base = _baseOrThrow(endpoint, token);
    final host = LibrarySyncCredentials.hostOf(endpoint);
    final uri = _resolve(base, file.url, host);
    final response = await _get(uri, token, host, accept: accept);
    if (response.bodyBytes.length > maxBytes) {
      throw _tooLarge(host, response.statusCode);
    }
    final bytes = response.bodyBytes;
    _verifyIntegrity(
      bytes: bytes,
      expectedSha256: file.sha256,
      expectedBytes: file.bytes,
      response: response,
      host: host,
    );
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.badPayload,
        host: host,
        statusCode: response.statusCode,
      );
    }
  }

  /// Fetches [photo] and returns its bytes.
  ///
  /// Same integrity contract as [fetchCsv], plus the photo size limit:
  /// a body over [librarySyncMaxPhotoBytes], or one whose length is not
  /// the manifest's byte count, fails as
  /// [LibrarySyncFailureType.checksumMismatch] before any byte is
  /// handed back for writing. The caller validates [photo.path]
  /// semantically before writing; this client only fetches.
  Future<Uint8List> fetchPhoto({
    required String endpoint,
    required String token,
    required LibrarySyncPhotoRef photo,
  }) async {
    final base = _baseOrThrow(endpoint, token);
    final host = LibrarySyncCredentials.hostOf(endpoint);
    final uri = _join(base, _photoUrlPath(photo.path));
    final response = await _get(uri, token, host, accept: 'image/*');
    final bytes = response.bodyBytes;
    if (bytes.length > librarySyncMaxPhotoBytes) {
      _log.warning('Library photo from $host exceeded the size limit');
      throw LibrarySyncFailure(
        LibrarySyncFailureType.checksumMismatch,
        host: host,
        statusCode: response.statusCode,
      );
    }
    _verifyIntegrity(
      bytes: bytes,
      expectedSha256: photo.sha256,
      expectedBytes: photo.bytes,
      response: response,
      host: host,
    );
    return Uint8List.fromList(bytes);
  }

  /// Uploads the journal [body] to `POST /v1/backup` and returns the
  /// name the server stored it under.
  ///
  /// The body is the caller's already-encoded JSON; its contents are
  /// never logged here or in a failure (host and status only, as
  /// everywhere in this client). A body over
  /// [librarySyncMaxBackupBytes] is refused before sending.
  Future<String> postBackup({
    required String endpoint,
    required String token,
    required String body,
  }) async {
    final base = _baseOrThrow(endpoint, token);
    final host = LibrarySyncCredentials.hostOf(endpoint);
    if (utf8.encode(body).length > librarySyncMaxBackupBytes) {
      _log.warning('Library backup for $host exceeded the size limit');
      throw LibrarySyncFailure(
        LibrarySyncFailureType.payloadTooLarge,
        host: host,
      );
    }
    final uri = _join(base, '/v1/backup');
    final response = await _get(
      uri,
      token,
      host,
      accept: 'application/json',
      method: 'POST',
      body: body,
      timeout: librarySyncBackupTimeout,
    );
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.badPayload,
        host: host,
        statusCode: response.statusCode,
      );
    }
    final stored = decoded is Map<String, dynamic> ? decoded['stored'] : null;
    if (stored is! String || stored.isEmpty) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.badPayload,
        host: host,
        statusCode: response.statusCode,
      );
    }
    _log.info('Library backup stored by $host');
    return stored;
  }

  LibrarySyncFailure _tooLarge(String? host, int statusCode) {
    _log.warning('Library response from $host exceeded the size limit');
    return LibrarySyncFailure(
      LibrarySyncFailureType.badPayload,
      host: host,
      statusCode: statusCode,
    );
  }

  /// Throws [LibrarySyncFailureType.checksumMismatch] unless [bytes] is
  /// exactly [expectedBytes] long and hashes to [expectedSha256] (and
  /// the response `ETag`, when present, agrees).
  void _verifyIntegrity({
    required List<int> bytes,
    required String expectedSha256,
    required int expectedBytes,
    required http.Response response,
    required String? host,
  }) {
    final digest = crypto.sha256.convert(bytes).toString();
    final etag = _etagOf(response);
    if (bytes.length != expectedBytes ||
        digest != expectedSha256.toLowerCase() ||
        (etag != null && etag != expectedSha256.toLowerCase())) {
      _log.warning('Library file from $host failed its checksum');
      throw LibrarySyncFailure(
        LibrarySyncFailureType.checksumMismatch,
        host: host,
        statusCode: response.statusCode,
      );
    }
  }

  Uri _baseOrThrow(String endpoint, String token) {
    final host = LibrarySyncCredentials.hostOf(endpoint);
    final base = LibrarySyncCredentials.normalizeEndpoint(endpoint);
    if (base == null || token.trim().isEmpty) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.notConfigured,
        host: host,
      );
    }
    return base;
  }

  Future<http.Response> _get(
    Uri uri,
    String token,
    String? host, {
    required String accept,
    String method = 'GET',
    String? body,
    Duration? timeout,
  }) async {
    final request = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Accept'] = accept;
    if (body != null) {
      request.body = body;
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
    }
    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout ?? this.timeout);
    } on TimeoutException {
      _log.info('Library server at $host did not answer in time');
      throw LibrarySyncFailure(LibrarySyncFailureType.unreachable, host: host);
    } catch (_) {
      // The error is deliberately not bound or logged: a transport
      // failure can carry the request (and with it the token header)
      // and nothing here needs more than "it did not answer".
      _log.info('Library server at $host could not be reached');
      throw LibrarySyncFailure(LibrarySyncFailureType.unreachable, host: host);
    }
    final status = response.statusCode;
    if (status == 401) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.unauthorized,
        host: host,
        statusCode: status,
      );
    }
    if (status == 404) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.notFound,
        host: host,
        statusCode: status,
      );
    }
    if (status == 503 || status != 200) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.serverError,
        host: host,
        statusCode: status,
      );
    }
    return response;
  }

  /// [base] joined with an absolute [path], keeping any prefix the user
  /// configured on the base address.
  static Uri _join(Uri base, String path) =>
      base.replace(path: '${base.path}$path');

  /// The manifest's [url] as a request URI. Relative URLs resolve
  /// against [base]; an absolute one is accepted only when it is the
  /// same origin (scheme, host and port) as the configured endpoint.
  ///
  /// Anything else is [LibrarySyncFailureType.badPayload] before any
  /// request is made: a manifest pointing the downloads at another
  /// host must never receive the bearer token.
  static Uri _resolve(Uri base, String url, String? host) {
    final parsed = Uri.tryParse(url);
    if (parsed == null) {
      throw LibrarySyncFailure(LibrarySyncFailureType.badPayload, host: host);
    }
    if (parsed.hasScheme || parsed.hasAuthority) {
      final sameOrigin =
          parsed.scheme == base.scheme &&
          parsed.host == base.host &&
          parsed.port == base.port &&
          parsed.userInfo.isEmpty;
      if (!sameOrigin) {
        throw LibrarySyncFailure(LibrarySyncFailureType.badPayload, host: host);
      }
      return parsed;
    }
    return _join(base, url.startsWith('/') ? url : '/$url');
  }

  /// The request path for a photo slug: `/v1/library/photos/<path>`,
  /// each segment percent-encoded so an unusual (but validated)
  /// filename cannot change the route's shape.
  static String _photoUrlPath(String slug) {
    final encoded = slug.split('/').map(Uri.encodeComponent).join('/');
    return '/v1/library/photos/$encoded';
  }

  static String? _etagOf(http.Response response) {
    final raw = response.headers['etag'] ?? response.headers['ETag'];
    if (raw == null) return null;
    final trimmed = raw.trim();
    final unquoted = trimmed.startsWith('W/') ? trimmed.substring(2) : trimmed;
    if (unquoted.length >= 2 &&
        unquoted.startsWith('"') &&
        unquoted.endsWith('"')) {
      return unquoted.substring(1, unquoted.length - 1).toLowerCase();
    }
    return unquoted.toLowerCase();
  }
}
