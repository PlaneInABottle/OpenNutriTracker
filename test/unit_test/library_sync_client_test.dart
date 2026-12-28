import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';

const _endpoint = 'https://sync.example.test:8449';
const _host = 'sync.example.test';
const _token = 'test-token-secret';

String _sha(List<int> bytes) => crypto.sha256.convert(bytes).toString();

String _manifestJson({
  String version = '0123456789ab',
  required String mealsSha,
  required int mealsBytes,
  required String recipesSha,
  required int recipesBytes,
  List<Map<String, Object>> photos = const [],
  List<Map<String, Object>> favourites = const [],
  List<Map<String, Object>> activityTemplates = const [],
  Map<String, Object>? diary,
}) => jsonEncode({
  'schema': 1,
  'library_version': version,
  'generated_at': '2026-12-10T00:00:00Z',
  'counts': {'meals': 1, 'recipes': 1},
  'files': {
    'meals': {
      'url': '/v1/library/meals.csv',
      'sha256': mealsSha,
      'bytes': mealsBytes,
    },
    'recipes': {
      'url': '/v1/library/recipes.csv',
      'sha256': recipesSha,
      'bytes': recipesBytes,
    },
    'diary': ?diary,
  },
  if (photos.isNotEmpty) 'photos': photos,
  if (favourites.isNotEmpty) 'favourites': favourites,
  if (activityTemplates.isNotEmpty) 'activity_templates': activityTemplates,
});

LibrarySyncClient _clientServingManifest(String body) => LibrarySyncClient(
  // bytes: bodies may carry Turkish names, and Response(String) encodes
  // latin1.
  client: MockClient((_) async => http.Response.bytes(utf8.encode(body), 200)),
);

Future<LibrarySyncFailure> _failureOf(Future<Object?> future) async {
  try {
    await future;
  } on LibrarySyncFailure catch (failure) {
    return failure;
  }
  fail('expected a LibrarySyncFailure');
}

void main() {
  group('sha256 via package:crypto', () {
    test('matches sha256sum for the library fixtures', () async {
      final meals = await File('test/fixture/library/meals.csv').readAsBytes();
      final recipes = await File(
        'test/fixture/library/recipes.csv',
      ).readAsBytes();
      // Values from the system sha256sum over the copied server files.
      expect(
        _sha(meals),
        'aece8e1027ae1d4c9306fa72a7c8fbc8bd4f88d04698dc2780f1ee57a18b3c87',
      );
      expect(
        _sha(recipes),
        'bc4b16c9663e35c33342bd6785bab7866ea7b4dd1d340880e081557691da0a71',
      );
    });
  });

  group('endpoint rule', () {
    test('https is required; http only for localhost/127.0.0.1', () async {
      expect(
        LibrarySyncCredentials.normalizeEndpoint('https://a.test:8449'),
        isNotNull,
      );
      expect(
        LibrarySyncCredentials.normalizeEndpoint('http://127.0.0.1:8080'),
        isNotNull,
      );
      expect(
        LibrarySyncCredentials.normalizeEndpoint('http://localhost:8080'),
        isNotNull,
      );
      // A tailnet address over plaintext is refused, IP and name alike.
      expect(
        LibrarySyncCredentials.normalizeEndpoint('http://100.64.0.5:8449'),
        isNull,
      );
      expect(
        LibrarySyncCredentials.normalizeEndpoint(
          'http://mirza-ux433fn.taile7eb55.ts.net:8449',
        ),
        isNull,
      );
      expect(LibrarySyncCredentials.normalizeEndpoint('ftp://a.test'), isNull);
    });

    test(
      'an http tailnet endpoint fails as notConfigured, unrequested',
      () async {
        var requests = 0;
        final client = LibrarySyncClient(
          client: MockClient((_) async {
            requests++;
            return http.Response('{}', 200);
          }),
        );
        final failure = await _failureOf(
          client.fetchManifest(
            endpoint: 'http://100.64.0.5:8449',
            token: _token,
          ),
        );
        expect(failure.type, LibrarySyncFailureType.notConfigured);
        expect(requests, 0);
      },
    );

    test('http loopback reaches the server (developer exception)', () async {
      final manifest = await _clientServingManifest(
        _manifestJson(
          mealsSha: 'a' * 64,
          mealsBytes: 10,
          recipesSha: 'b' * 64,
          recipesBytes: 20,
        ),
      ).fetchManifest(endpoint: 'http://127.0.0.1:8080', token: _token);
      expect(manifest.libraryVersion, '0123456789ab');
    });
  });

  group('fetchManifest', () {
    test('parses the manifest and sends the bearer token', () async {
      Uri? seenUrl;
      String? seenAuth;
      final client = LibrarySyncClient(
        client: MockClient((request) async {
          seenUrl = request.url;
          seenAuth = request.headers['Authorization'];
          return http.Response(
            _manifestJson(
              mealsSha: 'a' * 64,
              mealsBytes: 10,
              recipesSha: 'b' * 64,
              recipesBytes: 20,
            ),
            200,
          );
        }),
      );

      final manifest = await client.fetchManifest(
        endpoint: _endpoint,
        token: _token,
      );

      expect(seenUrl.toString(), '$_endpoint/v1/library/manifest');
      expect(seenAuth, 'Bearer $_token');
      expect(manifest.libraryVersion, '0123456789ab');
      expect(manifest.mealsFile?.sha256, 'a' * 64);
      expect(manifest.mealsFile?.bytes, 10);
      expect(manifest.recipesFile?.url, '/v1/library/recipes.csv');
      expect(manifest.photos, isEmpty, reason: 'no photos section');
    });

    test('parses the photos section', () async {
      final photoBytes = utf8.encode('fake-webp');
      final manifest = await _clientServingManifest(
        _manifestJson(
          mealsSha: 'a' * 64,
          mealsBytes: 10,
          recipesSha: 'b' * 64,
          recipesBytes: 20,
          photos: [
            {
              'kind': 'recipe',
              'name': 'Pirinç Pilavı',
              'path': 'recipe_images/pilav.webp',
              'sha256': _sha(photoBytes),
              'bytes': photoBytes.length,
            },
            {
              'kind': 'meal',
              'name': 'Ekmek (beyaz)',
              'path': 'meal_images/ekmek.jpg',
              'sha256': 'c' * 64,
              'bytes': 3,
            },
          ],
        ),
      ).fetchManifest(endpoint: _endpoint, token: _token);

      expect(manifest.photos, hasLength(2));
      expect(manifest.photos.first.kind, 'recipe');
      expect(manifest.photos.first.name, 'Pirinç Pilavı');
      expect(manifest.photos.first.path, 'recipe_images/pilav.webp');
      expect(manifest.photos.first.sha256, _sha(photoBytes));
      expect(manifest.photos.last.kind, 'meal');
    });

    test('parses favourites and activity templates', () async {
      final manifest = await _clientServingManifest(
        _manifestJson(
          mealsSha: 'a' * 64,
          mealsBytes: 10,
          recipesSha: 'b' * 64,
          recipesBytes: 20,
          favourites: [
            {'kind': 'meal', 'name': 'Ekmek (beyaz)'},
            {'kind': 'recipe', 'name': 'Pirinç Pilavı'},
          ],
          activityTemplates: [
            {'name': 'Koşu', 'typical_kcal': 300, 'notes': 'sabah'},
            {'name': 'Yürüyüş', 'typical_kcal': 612.5},
          ],
        ),
      ).fetchManifest(endpoint: _endpoint, token: _token);

      expect(manifest.favourites, hasLength(2));
      expect(manifest.favourites.first.kind, 'meal');
      expect(manifest.favourites.last.name, 'Pirinç Pilavı');
      expect(manifest.activityTemplates, hasLength(2));
      expect(manifest.activityTemplates.first.name, 'Koşu');
      expect(manifest.activityTemplates.first.typicalKcal, 300);
      expect(manifest.activityTemplates.first.notes, 'sabah');
      expect(manifest.activityTemplates.last.name, 'Yürüyüş');
      expect(manifest.activityTemplates.last.typicalKcal, 612.5);
      expect(manifest.activityTemplates.last.notes, '');
    });

    test('rejects a negative typical_kcal manifest as badPayload', () async {
      await expectLater(
        _clientServingManifest(
          _manifestJson(
            mealsSha: 'a' * 64,
            mealsBytes: 10,
            recipesSha: 'b' * 64,
            recipesBytes: 20,
            activityTemplates: [
              {'name': 'Negatif', 'typical_kcal': -300},
            ],
          ),
        ).fetchManifest(endpoint: _endpoint, token: _token),
        throwsA(
          isA<LibrarySyncFailure>().having(
            (f) => f.type,
            'type',
            LibrarySyncFailureType.badPayload,
          ),
        ),
      );
    });

    test(
      'rejects an out-of-range typical_kcal manifest as badPayload',
      () async {
        for (final kcal in [10000.1, 1e308]) {
          await expectLater(
            _clientServingManifest(
              _manifestJson(
                mealsSha: 'a' * 64,
                mealsBytes: 10,
                recipesSha: 'b' * 64,
                recipesBytes: 20,
                activityTemplates: [
                  {'name': 'Dev', 'typical_kcal': kcal},
                ],
              ),
            ).fetchManifest(endpoint: _endpoint, token: _token),
            throwsA(
              isA<LibrarySyncFailure>().having(
                (f) => f.type,
                'type',
                LibrarySyncFailureType.badPayload,
              ),
            ),
            reason: '$kcal',
          );
        }
      },
    );

    test('accepts and exposes an optional files.diary ref', () async {
      final diaryBytes = utf8.encode('{"entries":[]}');
      final manifest = await _clientServingManifest(
        _manifestJson(
          mealsSha: 'a' * 64,
          mealsBytes: 10,
          recipesSha: 'b' * 64,
          recipesBytes: 20,
          diary: {
            'url': '/v1/library/diary.json',
            'sha256': _sha(diaryBytes),
            'bytes': diaryBytes.length,
          },
        ),
      ).fetchManifest(endpoint: _endpoint, token: _token);

      expect(manifest.diaryFile, isNotNull);
      expect(manifest.diaryFile!.url, '/v1/library/diary.json');
      expect(manifest.diaryFile!.sha256, _sha(diaryBytes));
      expect(manifest.diaryFile!.bytes, diaryBytes.length);
    });

    test('diaryFile is null when absent from an old manifest', () async {
      final manifest = await _clientServingManifest(
        _manifestJson(
          mealsSha: 'a' * 64,
          mealsBytes: 10,
          recipesSha: 'b' * 64,
          recipesBytes: 20,
        ),
      ).fetchManifest(endpoint: _endpoint, token: _token);

      expect(manifest.diaryFile, isNull);
    });

    test('401 is unauthorized, with host and status but no token', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response('{}', 401)),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.unauthorized);
      expect(failure.host, _host);
      expect(failure.statusCode, 401);
      expect(failure.toString(), isNot(contains(_token)));
    });

    test('404 is notFound', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response('{}', 404)),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.notFound);
      expect(failure.statusCode, 404);
    });

    test('503 is serverError', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response('{}', 503)),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.serverError);
      expect(failure.statusCode, 503);
    });

    test('a slow answer is unreachable once the timeout passes', () async {
      final client = LibrarySyncClient(
        timeout: const Duration(milliseconds: 50),
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return http.Response('{}', 200);
        }),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.unreachable);
      expect(failure.host, _host);
    });

    test('a transport failure is unreachable', () async {
      final client = LibrarySyncClient(
        client: MockClient((request) async {
          throw http.ClientException('socket boom', request.url);
        }),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.unreachable);
    });

    test('a non-JSON body is badPayload', () async {
      final failure = await _failureOf(
        _clientServingManifest(
          'not json',
        ).fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test('JSON of the wrong shape is badPayload', () async {
      final failure = await _failureOf(
        _clientServingManifest(
          jsonEncode({'hello': 'world'}),
        ).fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test('a manifest file without a sha256 is badPayload', () async {
      final failure = await _failureOf(
        _clientServingManifest(
          _manifestJson(
            mealsSha: 'not-a-sha',
            mealsBytes: 10,
            recipesSha: 'b' * 64,
            recipesBytes: 20,
          ),
        ).fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test('a manifest over the size limit is badPayload', () async {
      final big = List<int>.filled(librarySyncMaxBodyBytes + 1, 0x61);
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(big, 200)),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test('a malformed photos entry is badPayload', () async {
      final failure = await _failureOf(
        _clientServingManifest(
          _manifestJson(
            mealsSha: 'a' * 64,
            mealsBytes: 10,
            recipesSha: 'b' * 64,
            recipesBytes: 20,
            photos: [
              {
                'kind': 'video',
                'name': 'X',
                'path': 'recipe_images/x.webp',
                'sha256': 'a' * 64,
                'bytes': 1,
              },
            ],
          ),
        ).fetchManifest(endpoint: _endpoint, token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test('no token is notConfigured and nothing is requested', () async {
      var requests = 0;
      final client = LibrarySyncClient(
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      final failure = await _failureOf(
        client.fetchManifest(endpoint: _endpoint, token: '  '),
      );
      expect(failure.type, LibrarySyncFailureType.notConfigured);
      expect(requests, 0);
    });

    test('an unusable endpoint is notConfigured', () async {
      final failure = await _failureOf(
        _clientServingManifest(
          '{}',
        ).fetchManifest(endpoint: 'ftp://sync.example.test', token: _token),
      );
      expect(failure.type, LibrarySyncFailureType.notConfigured);
    });
  });

  group('fetchCsv', () {
    const body = 'name,kcal_per_100g\nApple,52\n';

    LibrarySyncFileRef refFor(String content, {String? sha, int? bytes}) {
      final encoded = utf8.encode(content);
      return LibrarySyncFileRef(
        url: '/v1/library/meals.csv',
        sha256: sha ?? _sha(encoded),
        bytes: bytes ?? encoded.length,
      );
    }

    test('returns the body when sha256, bytes and ETag all agree', () async {
      final ref = refFor(body);
      final client = LibrarySyncClient(
        client: MockClient(
          (_) async =>
              http.Response(body, 200, headers: {'etag': '"${ref.sha256}"'}),
        ),
      );
      expect(
        await client.fetchCsv(endpoint: _endpoint, token: _token, file: ref),
        body,
      );
    });

    test('a sha256 mismatch is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      final failure = await _failureOf(
        client.fetchCsv(
          endpoint: _endpoint,
          token: _token,
          file: refFor(body, sha: '0' * 64),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
      expect(failure.host, _host);
    });

    test('a byte-count mismatch is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      final failure = await _failureOf(
        client.fetchCsv(
          endpoint: _endpoint,
          token: _token,
          file: refFor(body, bytes: utf8.encode(body).length + 1),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
    });

    test(
      'an ETag that disagrees with the manifest is checksumMismatch',
      () async {
        final client = LibrarySyncClient(
          client: MockClient(
            (_) async =>
                http.Response(body, 200, headers: {'etag': '"${'0' * 64}"'}),
          ),
        );
        final failure = await _failureOf(
          client.fetchCsv(
            endpoint: _endpoint,
            token: _token,
            file: refFor(body),
          ),
        );
        expect(failure.type, LibrarySyncFailureType.checksumMismatch);
      },
    );

    test(
      'an absolute URL to another host is badPayload, unrequested',
      () async {
        var requests = 0;
        final client = LibrarySyncClient(
          client: MockClient((_) async {
            requests++;
            return http.Response(body, 200);
          }),
        );
        final failure = await _failureOf(
          client.fetchCsv(
            endpoint: _endpoint,
            token: _token,
            file: LibrarySyncFileRef(
              url: 'https://evil.example.test/v1/library/meals.csv',
              sha256: _sha(utf8.encode(body)),
              bytes: utf8.encode(body).length,
            ),
          ),
        );
        // The bearer token must never be sent to a host the manifest
        // merely claims: nothing was requested at all.
        expect(failure.type, LibrarySyncFailureType.badPayload);
        expect(requests, 0);
      },
    );

    test('an absolute URL on the same origin is accepted', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      final result = await client.fetchCsv(
        endpoint: _endpoint,
        token: _token,
        file: LibrarySyncFileRef(
          url: '$_endpoint/v1/library/meals.csv',
          sha256: _sha(utf8.encode(body)),
          bytes: utf8.encode(body).length,
        ),
      );
      expect(result, body);
    });

    test('401 on the file is unauthorized', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response('', 401)),
      );
      final failure = await _failureOf(
        client.fetchCsv(endpoint: _endpoint, token: _token, file: refFor(body)),
      );
      expect(failure.type, LibrarySyncFailureType.unauthorized);
    });

    test('a body over the size limit is badPayload', () async {
      final big = 'a' * (librarySyncMaxBodyBytes + 1);
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(big, 200)),
      );
      final failure = await _failureOf(
        client.fetchCsv(
          endpoint: _endpoint,
          token: _token,
          file: LibrarySyncFileRef(
            url: '/v1/library/meals.csv',
            sha256: '0' * 64,
            bytes: big.length,
          ),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test('bytes that are not UTF-8 are badPayload', () async {
      final bytes = <int>[0xff, 0xfe, 0x00, 0x80];
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
      final failure = await _failureOf(
        client.fetchCsv(
          endpoint: _endpoint,
          token: _token,
          file: LibrarySyncFileRef(
            url: '/v1/library/meals.csv',
            sha256: _sha(bytes),
            bytes: bytes.length,
          ),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });
  });

  group('fetchJsonFile', () {
    const body = '{"entries":[{"id":"1"}]}';

    LibrarySyncFileRef refFor(String content, {String? sha, int? bytes}) {
      final encoded = utf8.encode(content);
      return LibrarySyncFileRef(
        url: '/v1/library/diary.json',
        sha256: sha ?? _sha(encoded),
        bytes: bytes ?? encoded.length,
      );
    }

    test('sends Accept json and returns verified body', () async {
      final ref = refFor(body);
      Uri? seenUrl;
      String? seenAuth;
      String? seenAccept;
      final client = LibrarySyncClient(
        client: MockClient((request) async {
          seenUrl = request.url;
          seenAuth = request.headers['Authorization'];
          seenAccept = request.headers['Accept'];
          return http.Response.bytes(
            utf8.encode(body),
            200,
            headers: {'etag': '"${ref.sha256}"'},
          );
        }),
      );
      final result = await client.fetchJsonFile(
        endpoint: _endpoint,
        token: _token,
        file: ref,
      );
      expect(result, body);
      expect(seenUrl.toString(), '$_endpoint/v1/library/diary.json');
      expect(seenAuth, 'Bearer $_token');
      expect(seenAccept, 'application/json');
    });

    test('a sha256 mismatch is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      final failure = await _failureOf(
        client.fetchJsonFile(
          endpoint: _endpoint,
          token: _token,
          file: refFor(body, sha: '0' * 64),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
      expect(failure.host, _host);
    });

    test('a byte-count mismatch is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      final failure = await _failureOf(
        client.fetchJsonFile(
          endpoint: _endpoint,
          token: _token,
          file: refFor(body, bytes: utf8.encode(body).length + 1),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
    });

    test('an ETag that disagrees is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient(
          (_) async =>
              http.Response(body, 200, headers: {'etag': '"${'0' * 64}"'}),
        ),
      );
      final failure = await _failureOf(
        client.fetchJsonFile(
          endpoint: _endpoint,
          token: _token,
          file: refFor(body),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
    });

    test(
      'an absolute URL to another host is badPayload, unrequested',
      () async {
        var requests = 0;
        final client = LibrarySyncClient(
          client: MockClient((_) async {
            requests++;
            return http.Response(body, 200);
          }),
        );
        final failure = await _failureOf(
          client.fetchJsonFile(
            endpoint: _endpoint,
            token: _token,
            file: LibrarySyncFileRef(
              url: 'https://evil.example.test/v1/library/diary.json',
              sha256: _sha(utf8.encode(body)),
              bytes: utf8.encode(body).length,
            ),
          ),
        );
        expect(failure.type, LibrarySyncFailureType.badPayload);
        expect(requests, 0);
      },
    );

    test('401, 404 and 500 map to their failure types', () async {
      for (final entry in {
        401: LibrarySyncFailureType.unauthorized,
        404: LibrarySyncFailureType.notFound,
        500: LibrarySyncFailureType.serverError,
      }.entries) {
        final client = LibrarySyncClient(
          client: MockClient((_) async => http.Response('', entry.key)),
        );
        final failure = await _failureOf(
          client.fetchJsonFile(
            endpoint: _endpoint,
            token: _token,
            file: refFor(body),
          ),
        );
        expect(failure.type, entry.value);
      }
    });

    test('a diary over the diary size limit is badPayload', () async {
      final big = 'a' * (librarySyncMaxDiaryBytes + 1);
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response(big, 200)),
      );
      final failure = await _failureOf(
        client.fetchJsonFile(
          endpoint: _endpoint,
          token: _token,
          file: LibrarySyncFileRef(
            url: '/v1/library/diary.json',
            sha256: '0' * 64,
            bytes: big.length,
          ),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });

    test(
      'a valid diary larger than the manifest/CSV limit is accepted',
      () async {
        final prefix =
            '{"entries":[{"id":"big","unit":"g","amount":1,"type":"snack",'
            '"meal":{"name":"X","source":"custom","nutriments":{}},'
            '"dateTime":"2026-05-13T12:30:00","pad":"';
        const suffix = '"}]}';
        final fillerBytes =
            librarySyncMaxBodyBytes +
            1 -
            utf8.encode(prefix).length -
            utf8.encode(suffix).length;
        final bigBody = '$prefix${'a' * fillerBytes}$suffix';
        final encoded = utf8.encode(bigBody);
        expect(encoded.length, greaterThan(librarySyncMaxBodyBytes));
        final ref = LibrarySyncFileRef(
          url: '/v1/library/diary.json',
          sha256: _sha(encoded),
          bytes: encoded.length,
        );
        final client = LibrarySyncClient(
          client: MockClient(
            (_) async => http.Response.bytes(
              encoded,
              200,
              headers: {'etag': '"${ref.sha256}"'},
            ),
          ),
        );
        final result = await client.fetchJsonFile(
          endpoint: _endpoint,
          token: _token,
          file: ref,
        );
        expect(result, bigBody);
      },
    );

    test('bytes that are not UTF-8 are badPayload', () async {
      final bytes = <int>[0xff, 0xfe, 0x00, 0x80];
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
      final failure = await _failureOf(
        client.fetchJsonFile(
          endpoint: _endpoint,
          token: _token,
          file: LibrarySyncFileRef(
            url: '/v1/library/diary.json',
            sha256: _sha(bytes),
            bytes: bytes.length,
          ),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.badPayload);
    });
  });

  group('fetchPhoto', () {
    final photoBytes = utf8.encode('fake-webp-photo-bytes');

    LibrarySyncPhotoRef photoRef({String? sha, int? bytes}) =>
        LibrarySyncPhotoRef(
          kind: 'recipe',
          name: 'Pirinç Pilavı',
          path: 'recipe_images/pilav.webp',
          sha256: sha ?? _sha(photoBytes),
          bytes: bytes ?? photoBytes.length,
        );

    test('fetches from the photos route and returns verified bytes', () async {
      Uri? seenUrl;
      final ref = photoRef();
      final client = LibrarySyncClient(
        client: MockClient((request) async {
          seenUrl = request.url;
          return http.Response.bytes(
            photoBytes,
            200,
            headers: {'etag': '"${ref.sha256}"'},
          );
        }),
      );
      final bytes = await client.fetchPhoto(
        endpoint: _endpoint,
        token: _token,
        photo: ref,
      );
      expect(
        seenUrl.toString(),
        '$_endpoint/v1/library/photos/recipe_images/pilav.webp',
      );
      expect(bytes, photoBytes);
    });

    test('a sha256 mismatch is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(photoBytes, 200)),
      );
      final failure = await _failureOf(
        client.fetchPhoto(
          endpoint: _endpoint,
          token: _token,
          photo: photoRef(sha: '0' * 64),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
      expect(failure.host, _host);
      expect(failure.toString(), isNot(contains(_token)));
    });

    test('a byte-count mismatch is checksumMismatch', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(photoBytes, 200)),
      );
      final failure = await _failureOf(
        client.fetchPhoto(
          endpoint: _endpoint,
          token: _token,
          photo: photoRef(bytes: photoBytes.length + 1),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
    });

    test('a body over the photo limit is checksumMismatch', () async {
      final big = List<int>.filled(librarySyncMaxPhotoBytes + 1, 0x61);
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(big, 200)),
      );
      final failure = await _failureOf(
        client.fetchPhoto(
          endpoint: _endpoint,
          token: _token,
          photo: photoRef(bytes: big.length),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.checksumMismatch);
    });

    test('401 on the photo is unauthorized', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(const [], 401)),
      );
      final failure = await _failureOf(
        client.fetchPhoto(
          endpoint: _endpoint,
          token: _token,
          photo: photoRef(),
        ),
      );
      expect(failure.type, LibrarySyncFailureType.unauthorized);
    });
  });

  group('postBackup', () {
    test(
      'posts JSON with the bearer token and returns the stored name',
      () async {
        Uri? seenUrl;
        String? seenAuth;
        String? seenBody;
        final client = LibrarySyncClient(
          client: MockClient((request) async {
            seenUrl = request.url;
            seenAuth = request.headers['Authorization'];
            seenBody = request.body;
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({'stored': 'journal-1.json', 'bytes': 42}),
              ),
              200,
            );
          }),
        );

        final stored = await client.postBackup(
          endpoint: _endpoint,
          token: _token,
          body: jsonEncode({'exported_at': '2026-12-10T00:00:00Z'}),
        );

        expect(stored, 'journal-1.json');
        expect(seenUrl.toString(), '$_endpoint/v1/backup');
        expect(seenAuth, 'Bearer $_token');
        expect(seenBody, isNot(contains(_token)));
      },
    );

    test('401 is unauthorized', () async {
      final client = LibrarySyncClient(
        client: MockClient((_) async => http.Response.bytes(const [], 401)),
      );
      final failure = await _failureOf(
        client.postBackup(endpoint: _endpoint, token: _token, body: '{}'),
      );
      expect(failure.type, LibrarySyncFailureType.unauthorized);
      expect(failure.toString(), isNot(contains(_token)));
    });

    test('an oversized body is refused before sending', () async {
      var requests = 0;
      final client = LibrarySyncClient(
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      expect(librarySyncMaxBackupBytes, 10 * 1024 * 1024);
      final big = 'a' * (librarySyncMaxBackupBytes + 1);
      final failure = await _failureOf(
        client.postBackup(endpoint: _endpoint, token: _token, body: big),
      );
      expect(failure.type, LibrarySyncFailureType.payloadTooLarge);
      expect(requests, 0);
    });
  });
}
