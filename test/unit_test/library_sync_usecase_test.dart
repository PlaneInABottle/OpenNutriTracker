import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opennutritracker/core/data/data_source/config_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_activity_template_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_activity_template_dbo.dart';
import 'package:opennutritracker/core/data/data_source/custom_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/favourite_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/intake_data_source.dart';
import 'package:opennutritracker/core/data/data_source/tracked_day_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_dbo.dart';
import 'package:opennutritracker/core/data/data_source/weight_log_data_source.dart';
import 'package:opennutritracker/core/data/data_source/recipe_data_source.dart';
import 'package:opennutritracker/core/data/dbo/config_dbo.dart';
import 'package:opennutritracker/core/data/dbo/favourite_meal_dbo.dart';
import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/meal_dbo.dart';
import 'package:opennutritracker/core/data/dbo/recipe_dbo.dart';
import 'package:opennutritracker/core/data/dbo/tracked_day_dbo.dart';
import 'package:opennutritracker/core/data/dbo/weight_log_dbo.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/custom_activity_template_repository.dart';
import 'package:opennutritracker/core/data/repository/favourite_meal_repository.dart';
import 'package:opennutritracker/core/data/repository/intake_repository.dart';
import 'package:opennutritracker/core/data/repository/recipe_repository.dart';
import 'package:opennutritracker/core/data/repository/tracked_day_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/weight_log_repository.dart';
import 'package:opennutritracker/core/domain/entity/recipe_entity.dart';
import 'package:opennutritracker/core/domain/entity/recipe_ingredient_entity.dart';
import 'package:opennutritracker/core/domain/usecase/compute_recipe_nutrition_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/save_recipe_usecase.dart';
import 'package:opennutritracker/core/utils/csv_meal_importer.dart';
import 'package:opennutritracker/core/utils/csv_recipe_importer.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_nutriments_entity.dart';
import 'package:opennutritracker/features/settings/domain/usecase/backup_library_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/sync_library_usecase.dart';

import '../helpers/fake_hive_db_provider.dart';
import '../helpers/hive_test_setup.dart';

/// In-memory stand-in for the platform keystore, following the pattern
/// in `ai_credential_storage_test.dart`.
class _MemoryStorage implements FlutterSecureStorage {
  final store = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => store[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      store.remove(key);
    } else {
      store[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => store.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _shaHex(List<int> bytes) => crypto.sha256.convert(bytes).toString();

List<int> _photoBytes(String name) =>
    File('test/fixture/library/photos/$name').readAsBytesSync();

String _fixture(String name) =>
    File('test/fixture/library/$name').readAsStringSync();

MealNutrimentsEntity _nutriments(double? kcal) => MealNutrimentsEntity(
  energyKcal100: kcal,
  carbohydrates100: null,
  fat100: null,
  proteins100: null,
  sugars100: null,
  saturatedFat100: null,
  fiber100: null,
);

/// A fake library server over in-memory Hive boxes. The manifest is
/// rebuilt per request from the currently served contents, so a test
/// can bump [version] or swap a fixture between syncs the way the real
/// server would publish a new library.
class _Harness {
  late final Box<MealDBO> mealBox;
  late final Box<RecipeDBO> recipeBox;
  late final Box<FavouriteMealDBO> favouriteBox;
  late final Box<CustomActivityTemplateDBO> templateBox;
  late final Box<IntakeDBO> intakeBox;
  late final Box<UserActivityDBO> activityBox;
  late final Box<TrackedDayDBO> trackedDayBox;
  late final Box<WeightLogDBO> weightLogBox;
  late final Box<ConfigDBO> configBox;
  late final CustomMealDataSource mealDataSource;
  late final RecipeRepository recipeRepository;
  late final SaveRecipeUseCase saveRecipeUseCase;
  late final LibrarySyncCredentials credentials;
  late final SyncLibraryUsecase usecase;
  late final FavouriteMealRepository favouriteRepository;
  late final CustomActivityTemplateRepository templateRepository;
  late final BackupLibraryUsecase backupUsecase;

  String version = '111111111111';
  String mealsContent = '';
  String recipesContent = '';
  bool corruptMealsBody = false;
  int manifestRequests = 0;
  int csvRequests = 0;
  int photoRequests = 0;

  /// Manifest photo entries and the bytes served for each slug under
  /// `/v1/library/photos/`; a slug absent here answers 404.
  List<Map<String, Object>> photosManifest = [];
  final Map<String, List<int>> photoFiles = {};

  /// What the injected photo writer was asked to store, by slug.
  final Map<String, List<int>> writtenPhotos = {};

  List<Map<String, Object>> favouritesManifest = [];
  List<Map<String, Object>> templatesManifest = [];

  /// What the fake server saw of the last backup upload.
  bool backupUnauthorized = false;
  String? lastBackupAuth;
  String? lastBackupBody;
  int backupRequests = 0;

  Future<void> setUp() async {
    final tag = DateTime.now().microsecondsSinceEpoch;
    mealBox = await Hive.openBox<MealDBO>('library_sync_meals_$tag');
    recipeBox = await Hive.openBox<RecipeDBO>('library_sync_recipes_$tag');
    favouriteBox = await Hive.openBox<FavouriteMealDBO>(
      'library_sync_favourites_$tag',
    );
    templateBox = await Hive.openBox<CustomActivityTemplateDBO>(
      'library_sync_templates_$tag',
    );
    intakeBox = await Hive.openBox<IntakeDBO>('library_sync_intake_$tag');
    activityBox = await Hive.openBox<UserActivityDBO>(
      'library_sync_activity_$tag',
    );
    trackedDayBox = await Hive.openBox<TrackedDayDBO>(
      'library_sync_tracked_$tag',
    );
    weightLogBox = await Hive.openBox<WeightLogDBO>('library_sync_weight_$tag');
    configBox = await Hive.openBox<ConfigDBO>('library_sync_config_$tag');
    final provider = FakeHiveDBProvider(
      customMealBox: mealBox,
      recipeBox: recipeBox,
      favouriteMealBox: favouriteBox,
      customActivityTemplateBox: templateBox,
      intakeBox: intakeBox,
      userActivityBox: activityBox,
      trackedDayBox: trackedDayBox,
      weightLogBox: weightLogBox,
      configBox: configBox,
    );
    mealDataSource = CustomMealDataSource(provider);
    recipeRepository = RecipeRepository(RecipeDataSource(provider));
    favouriteRepository = FavouriteMealRepository(
      FavouriteMealDataSource(provider),
      mealDataSource,
      RecipeDataSource(provider),
    );
    templateRepository = CustomActivityTemplateRepository(
      CustomActivityTemplateDataSource(provider),
    );
    saveRecipeUseCase = SaveRecipeUseCase(
      recipeRepository,
      ComputeRecipeNutritionUseCase(),
    );
    credentials = LibrarySyncCredentials(_MemoryStorage());
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('token-xyz');

    final client = LibrarySyncClient(
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/v1/library/manifest')) {
          manifestRequests++;
          return http.Response.bytes(utf8.encode(_manifestJson()), 200);
        }
        if (path.endsWith('/v1/library/meals.csv')) {
          csvRequests++;
          // bytes, not Response(String): the fixture is full of Turkish
          // characters and the String constructor encodes latin1.
          return http.Response.bytes(
            utf8.encode(
              corruptMealsBody ? 'corrupted,body\nX,1\n' : mealsContent,
            ),
            200,
          );
        }
        if (path.endsWith('/v1/library/recipes.csv')) {
          csvRequests++;
          return http.Response.bytes(utf8.encode(recipesContent), 200);
        }
        if (path.endsWith('/v1/backup')) {
          backupRequests++;
          lastBackupAuth = request.headers['Authorization'];
          lastBackupBody = request.body;
          if (backupUnauthorized) {
            return http.Response.bytes(utf8.encode('{}'), 401);
          }
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({'stored': 'journal-backup-test.json', 'bytes': 123}),
            ),
            200,
          );
        }
        if (path.contains('/v1/library/photos/')) {
          photoRequests++;
          final slug = path.substring(
            path.indexOf('/photos/') + '/photos/'.length,
          );
          final bytes = photoFiles[slug];
          if (bytes == null) return http.Response.bytes(const [], 404);
          return http.Response.bytes(
            bytes,
            200,
            headers: {'etag': '"${_shaHex(bytes)}"'},
          );
        }
        return http.Response('{}', 404);
      }),
    );
    usecase = SyncLibraryUsecase(
      client,
      credentials,
      mealDataSource,
      recipeRepository,
      saveRecipeUseCase,
      templateRepository,
      favouriteRepository,
      photoWriter: (kind, relativePath, bytes) async {
        writtenPhotos[relativePath] = bytes;
      },
    );
    backupUsecase = BackupLibraryUsecase(
      client,
      credentials,
      IntakeRepository(IntakeDataSource(provider)),
      UserActivityRepository(UserActivityDataSource(provider)),
      TrackedDayRepository(TrackedDayDataSource(provider)),
      WeightLogRepository(WeightLogDataSource(provider)),
      favouriteRepository,
      ConfigRepository(ConfigDataSource(provider)),
    );
  }

  String _manifestJson() {
    Map<String, Object> file(String url, String content) {
      final bytes = utf8.encode(content);
      return {'url': url, 'sha256': _shaHex(bytes), 'bytes': bytes.length};
    }

    return jsonEncode({
      'schema': 1,
      'library_version': version,
      'generated_at': '2026-12-10T00:00:00Z',
      'counts': {'meals': 0, 'recipes': 0},
      'photos': photosManifest,
      'favourites': favouritesManifest,
      'activity_templates': templatesManifest,
      'files': {
        'meals': file('/v1/library/meals.csv', mealsContent),
        'recipes': file('/v1/library/recipes.csv', recipesContent),
      },
    });
  }

  Map<String, Object> photoEntry(
    String kind,
    String name,
    String path,
    List<int> bytes, {
    bool corruptSha = false,
  }) => {
    'kind': kind,
    'name': name,
    'path': path,
    'sha256': corruptSha ? '0' * 64 : _shaHex(bytes),
    'bytes': bytes.length,
  };

  Future<void> tearDown() async {
    await mealBox.deleteFromDisk();
    await recipeBox.deleteFromDisk();
    await favouriteBox.deleteFromDisk();
    await templateBox.deleteFromDisk();
    await intakeBox.deleteFromDisk();
    await activityBox.deleteFromDisk();
    await trackedDayBox.deleteFromDisk();
    await weightLogBox.deleteFromDisk();
    await configBox.deleteFromDisk();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    Hive.init('.');
    registerHiveAdaptersOnce();
  });

  late _Harness harness;

  setUp(() async {
    harness = _Harness();
    harness.mealsContent = _fixture('meals.csv');
    harness.recipesContent = _fixture('recipes.csv');
    await harness.setUp();
  });

  tearDown(() async {
    await harness.tearDown();
  });

  test(
    'idempotency: a second sync changes nothing and creates nothing',
    () async {
      final expectedMeals = CsvMealImporter.parse(
        harness.mealsContent,
      ).meals.length;
      final expectedRecipes = CsvRecipeImporter.parse(
        harness.recipesContent,
      ).recipes.length;
      expect(expectedMeals, greaterThan(0));
      expect(expectedRecipes, greaterThan(0));

      final first = await harness.usecase.run();
      expect(first.upToDate, isFalse);
      expect(first.createdMeals, expectedMeals);
      expect(first.updatedMeals, 0);
      expect(first.createdRecipes, expectedRecipes);
      expect(first.updatedRecipes, 0);
      expect(harness.mealBox.length, expectedMeals);
      expect(harness.recipeBox.length, expectedRecipes);
      expect(await harness.credentials.readVersion(), '111111111111');
      expect(await harness.credentials.readSyncedAt(), isNotNull);

      final csvRequestsBefore = harness.csvRequests;
      final second = await harness.usecase.run();
      expect(second.upToDate, isTrue);
      expect(second.createdMeals, 0);
      expect(second.updatedMeals, 0);
      expect(second.createdRecipes, 0);
      expect(second.updatedRecipes, 0);
      expect(harness.mealBox.length, expectedMeals);
      expect(harness.recipeBox.length, expectedRecipes);
      expect(
        harness.csvRequests,
        csvRequestsBefore,
        reason: 'an up-to-date sync must not download the CSVs',
      );

      // Same contents under a new version: everything is an update, and
      // the record counts still do not move.
      harness.version = '222222222222';
      final third = await harness.usecase.run();
      expect(third.upToDate, isFalse);
      expect(third.createdMeals, 0);
      expect(third.createdRecipes, 0);
      expect(third.updatedMeals, expectedMeals);
      expect(third.updatedRecipes, expectedRecipes);
      expect(harness.mealBox.length, expectedMeals);
      expect(harness.recipeBox.length, expectedRecipes);
    },
  );

  test('one changed food updates only that meal', () async {
    await harness.usecase.run();
    final before = <String?, double?>{
      for (final meal in harness.mealDataSource.getAllCustomMeals())
        meal.name: meal.nutriments.energyKcal100,
    };

    harness.mealsContent = _fixture('meals-one-changed.csv');
    harness.version = '222222222222';
    final result = await harness.usecase.run();

    expect(result.createdMeals, 0);
    // Counters split by existence, not by content: every library meal
    // already has a local record, so every one is an update. Which
    // record's *contents* changed is proven by the snapshot below.
    expect(result.updatedMeals, before.length);
    expect(result.createdRecipes, 0);

    final after = <String?, double?>{
      for (final meal in harness.mealDataSource.getAllCustomMeals())
        meal.name: meal.nutriments.energyKcal100,
    };
    expect(after.length, before.length);
    final changed = <String?>[
      for (final name in before.keys)
        if (after[name] != before[name]) name,
    ];
    // meals-one-changed.csv differs from meals.csv in exactly one cell:
    // the kcal of Ekmek (beyaz), 276 -> 280.
    expect(changed, ['Ekmek (beyaz)']);
    expect(after['Ekmek (beyaz)'], 280);
  });

  test('a same-named recipe keeps its id, photo and creation time', () async {
    harness.recipesContent = _fixture('recipes-duplicate-name.csv');
    final createdAt = DateTime(2024, 1, 1, 12);
    await harness.saveRecipeUseCase.save(
      RecipeEntity(
        id: 'pre-existing-id',
        name: 'Pirinç Pilavı',
        description: 'the local copy',
        ingredients: [
          RecipeIngredientEntity(
            snapshotMeal: MealEntity(
              code: 'ing-1',
              name: 'Pirinç',
              brands: null,
              url: null,
              mealQuantity: '100',
              mealUnit: 'g',
              servingQuantity: null,
              servingUnit: 'g',
              servingSize: null,
              nutriments: _nutriments(341),
              source: MealSourceEntity.custom,
            ),
            amount: 60,
            unit: 'g',
            convertedAmountG: 60,
          ),
        ],
        totalWeightG: 60,
        aggregatedNutrimentsPer100: _nutriments(341),
        createdAt: createdAt,
        updatedAt: createdAt,
        servingsCount: 2,
        imagePath: 'recipe_images/pre-existing.webp',
      ),
    );
    expect(harness.recipeBox.length, 1);

    final result = await harness.usecase.run();

    expect(result.createdRecipes, 0);
    expect(result.updatedRecipes, 1);
    expect(harness.recipeBox.length, 1, reason: 'no duplicate may appear');
    final stored = harness.recipeRepository.getAllRecipes().single;
    expect(stored.id, 'pre-existing-id');
    expect(stored.imagePath, 'recipe_images/pre-existing.webp');
    expect(stored.createdAt, createdAt);
    expect(stored.ingredients, hasLength(2));
  });

  test('a header error writes nothing and stores no version', () async {
    harness.mealsContent = _fixture('meals-bad-header.csv');
    harness.version = '999999999999';

    await expectLater(
      harness.usecase.run(),
      throwsA(
        isA<LibrarySyncFailure>().having(
          (f) => f.type,
          'type',
          LibrarySyncFailureType.badPayload,
        ),
      ),
    );
    expect(harness.mealBox.length, 0);
    expect(harness.recipeBox.length, 0);
    expect(await harness.credentials.readVersion(), isNull);
  });

  test('a checksum mismatch writes nothing and stores no version', () async {
    harness.corruptMealsBody = true;

    await expectLater(
      harness.usecase.run(),
      throwsA(
        isA<LibrarySyncFailure>().having(
          (f) => f.type,
          'type',
          LibrarySyncFailureType.checksumMismatch,
        ),
      ),
    );
    expect(harness.mealBox.length, 0);
    expect(harness.recipeBox.length, 0);
    expect(await harness.credentials.readVersion(), isNull);
  });

  test('without a stored token the sync refuses before any request', () async {
    await harness.credentials.writeToken('');

    await expectLater(
      harness.usecase.run(),
      throwsA(
        isA<LibrarySyncFailure>().having(
          (f) => f.type,
          'type',
          LibrarySyncFailureType.notConfigured,
        ),
      ),
    );
    expect(harness.manifestRequests, 0);
    expect(harness.mealBox.length, 0);
  });

  group('photos', () {
    test('applied photos link recipe and meal records to the slug', () async {
      harness.recipesContent = _fixture('recipes-duplicate-name.csv');
      final pilav = _photoBytes('pilav.webp');
      final ekmek = _photoBytes('ekmek.webp');
      harness.photoFiles['recipe_images/pilav.webp'] = pilav;
      harness.photoFiles['meal_images/ekmek.webp'] = ekmek;
      harness.photosManifest = [
        harness.photoEntry(
          'recipe',
          'Pirinç Pilavı',
          'recipe_images/pilav.webp',
          pilav,
        ),
        harness.photoEntry(
          'meal',
          'Ekmek (beyaz)',
          'meal_images/ekmek.webp',
          ekmek,
        ),
      ];

      final result = await harness.usecase.run();

      expect(result.photosApplied, 2);
      expect(result.photosSkipped, 0);
      expect(harness.writtenPhotos['recipe_images/pilav.webp'], pilav);
      expect(harness.writtenPhotos['meal_images/ekmek.webp'], ekmek);
      final recipe = harness.recipeRepository.getAllRecipes().singleWhere(
        (r) => r.name == 'Pirinç Pilavı',
      );
      expect(recipe.imagePath, 'recipe_images/pilav.webp');
      // B1 regression: linking the photo must not collapse the CSV's
      // recipe_total_weight_g override (190g) to the ingredient sum (70g).
      expect(recipe.totalWeightG, 190);
      final meal = harness.mealDataSource.getAllCustomMeals().singleWhere(
        (m) => m.name == 'Ekmek (beyaz)',
      );
      expect(meal.localImagePath, 'meal_images/ekmek.webp');
    });

    test(
      'a sha mismatch skips only that photo and leaves the record bare',
      () async {
        harness.recipesContent = _fixture('recipes-duplicate-name.csv');
        final pilav = _photoBytes('pilav.webp');
        harness.photoFiles['recipe_images/pilav.webp'] = pilav;
        harness.photosManifest = [
          harness.photoEntry(
            'recipe',
            'Pirinç Pilavı',
            'recipe_images/pilav.webp',
            pilav,
            corruptSha: true,
          ),
        ];

        final result = await harness.usecase.run();

        expect(result.photosApplied, 0);
        expect(result.photosSkipped, 1);
        expect(harness.writtenPhotos, isEmpty);
        final recipe = harness.recipeRepository.getAllRecipes().single;
        expect(recipe.imagePath, isNull);
        // The CSVs landed, but the version (and sync time) must NOT
        // advance: an integrity skip is transient until retried, and
        // storing the version would make every later sync read
        // upToDate and never try this photo again.
        expect(await harness.credentials.readVersion(), isNull);
        expect(await harness.credentials.readSyncedAt(), isNull);

        // Retry with the corrupted sha fixed: the same manifest
        // version is fetched again and the photo lands this time.
        harness.photosManifest = [
          harness.photoEntry(
            'recipe',
            'Pirinç Pilavı',
            'recipe_images/pilav.webp',
            pilav,
          ),
        ];
        final retry = await harness.usecase.run();
        expect(retry.photosApplied, 1);
        expect(retry.photosSkipped, 0);
        expect(await harness.credentials.readVersion(), harness.version);
        expect(
          harness.recipeRepository.getAllRecipes().single.imagePath,
          'recipe_images/pilav.webp',
        );
      },
    );

    test(
      'a photo for a missing record is skipped without a download',
      () async {
        final pilav = _photoBytes('pilav.webp');
        harness.photoFiles['recipe_images/pilav.webp'] = pilav;
        harness.photosManifest = [
          harness.photoEntry(
            'recipe',
            'Olmayan Tarif',
            'recipe_images/pilav.webp',
            pilav,
          ),
        ];

        final result = await harness.usecase.run();

        expect(result.photosApplied, 0);
        expect(result.photosSkipped, 1);
        expect(harness.photoRequests, 0);
        expect(harness.writtenPhotos, isEmpty);
      },
    );

    test('an unusable path is skipped without a download or a write', () async {
      final pilav = _photoBytes('pilav.webp');
      harness.photosManifest = [
        harness.photoEntry(
          'recipe',
          'Pirinç Pilavı',
          'recipe_images/../evil.webp',
          pilav,
        ),
      ];

      final result = await harness.usecase.run();

      expect(result.photosSkipped, 1);
      expect(harness.photoRequests, 0);
      expect(harness.writtenPhotos, isEmpty);
    });

    test(
      'a photo download failure aborts before the version is stored',
      () async {
        harness.recipesContent = _fixture('recipes-duplicate-name.csv');
        final pilav = _photoBytes('pilav.webp');
        // No served bytes for the slug: the fake server answers 404.
        harness.photosManifest = [
          harness.photoEntry(
            'recipe',
            'Pirinç Pilavı',
            'recipe_images/pilav.webp',
            pilav,
          ),
        ];

        await expectLater(
          harness.usecase.run(),
          throwsA(
            isA<LibrarySyncFailure>().having(
              (f) => f.type,
              'type',
              LibrarySyncFailureType.notFound,
            ),
          ),
        );
        // CSV writes stand (no rollback), but the version must not
        // advance, so the retry re-runs the idempotent merge.
        expect(harness.mealBox.length, greaterThan(0));
        expect(harness.recipeBox.length, 1);
        expect(await harness.credentials.readVersion(), isNull);
      },
    );

    test('second sync is upToDate: photos are not downloaded again', () async {
      harness.recipesContent = _fixture('recipes-duplicate-name.csv');
      final pilav = _photoBytes('pilav.webp');
      harness.photoFiles['recipe_images/pilav.webp'] = pilav;
      harness.photosManifest = [
        harness.photoEntry(
          'recipe',
          'Pirinç Pilavı',
          'recipe_images/pilav.webp',
          pilav,
        ),
      ];

      final first = await harness.usecase.run();
      expect(first.photosApplied, 1);
      final countsAfterFirst = (
        harness.mealBox.length,
        harness.recipeBox.length,
      );
      final photoRequestsAfterFirst = harness.photoRequests;

      final second = await harness.usecase.run();

      expect(second.upToDate, isTrue);
      expect(second.photosApplied, 0);
      expect(harness.photoRequests, photoRequestsAfterFirst);
      expect((
        harness.mealBox.length,
        harness.recipeBox.length,
      ), countsAfterFirst);
      final recipe = harness.recipeRepository.getAllRecipes().single;
      expect(recipe.imagePath, 'recipe_images/pilav.webp');
    });
  });

  group('validatedPhotoPath', () {
    String? v(String kind, String path) =>
        SyncLibraryUsecase.validatedPhotoPath(kind, path);

    test('accepts well-formed slugs for their kind', () {
      expect(v('recipe', 'recipe_images/pilav.webp'), isNotNull);
      expect(v('meal', 'meal_images/ekmek.jpg'), isNotNull);
      expect(v('meal', 'meal_images/x.y.PNG'), isNotNull);
    });

    test('rejects traversal, nesting and separators', () {
      expect(v('recipe', 'recipe_images/../evil.webp'), isNull);
      expect(v('recipe', 'recipe_images/sub/evil.webp'), isNull);
      expect(v('recipe', 'recipe_images/evil\\x.webp'), isNull);
      expect(v('recipe', 'recipe_images/..webp'), isNull);
      expect(v('recipe', '../recipe_images/x.webp'), isNull);
    });

    test('rejects kind/prefix mismatches and bad extensions', () {
      expect(v('recipe', 'meal_images/x.webp'), isNull);
      expect(v('meal', 'recipe_images/x.webp'), isNull);
      expect(v('recipe', 'recipe_images/x.exe'), isNull);
      expect(v('recipe', 'recipe_images/x'), isNull);
      expect(v('recipe', 'recipe_images/.webp'), isNull);
      expect(v('video', 'recipe_images/x.webp'), isNull);
    });
  });

  group('micros overlay', () {
    test(
      'extended columns land on the saved meal; empty cells stay null',
      () async {
        harness.mealsContent = _fixture('meals-micros.csv');

        final result = await harness.usecase.run();

        expect(result.microsApplied, 1);
        final meals = harness.mealDataSource.getAllCustomMeals();
        final ekmek = meals.singleWhere((m) => m.name == 'Ekmek (beyaz)');
        // meals-micros.csv carries sodium=490 and vitamin_c=12.5 here.
        expect(ekmek.nutriments.sodium100, 490);
        expect(ekmek.nutriments.vitaminC100, 12.5);
        expect(ekmek.nutriments.iron100, isNull);
        expect(ekmek.nutriments.vitaminB12100, isNull);
        final simit = meals.singleWhere((m) => m.name == 'Simit');
        expect(simit.nutriments.sodium100, isNull);
      },
    );
  });

  group('favourites', () {
    MealEntity snackNamed(String name) => MealEntity(
      code: null,
      name: name,
      brands: null,
      thumbnailImageUrl: null,
      mainImageUrl: null,
      url: null,
      mealQuantity: '100',
      mealUnit: 'g',
      servingQuantity: null,
      servingUnit: 'g',
      servingSize: null,
      nutriments: _nutriments(368),
      source: MealSourceEntity.custom,
    );

    test(
      'additive: stars listed records, keeps unlisted, never toggles off',
      () async {
        // A favourite the server does not list: must survive untouched.
        await harness.favouriteRepository.addFavourite(snackNamed('Simit'));
        harness.favouritesManifest = [
          {'kind': 'meal', 'name': 'Ekmek (beyaz)'},
          {'kind': 'recipe', 'name': 'Pirinç Pilavı'},
          {'kind': 'recipe', 'name': 'Hayali Tarif'},
        ];

        final first = await harness.usecase.run();
        expect(first.favouritesApplied, 2);
        expect(first.favouritesSkipped, 1, reason: 'the missing recipe');

        final ekmekDbo = harness.mealDataSource.getAllCustomMeals().singleWhere(
          (m) => m.name == 'Ekmek (beyaz)',
        );
        expect(
          await harness.favouriteRepository.isFavourite(
            MealEntity.fromMealDBO(ekmekDbo),
          ),
          isTrue,
        );
        final pilav = harness.recipeRepository.getAllRecipes().singleWhere(
          (r) => r.name == 'Pirinç Pilavı',
        );
        expect(
          await harness.favouriteRepository.isFavourite(pilav.toMealEntity()),
          isTrue,
        );
        expect(
          await harness.favouriteRepository.isFavourite(snackNamed('Simit')),
          isTrue,
          reason: 'unlisted favourites are never removed',
        );

        // Second sync, same list: everything already starred stays starred
        // (a toggle would have unstarred it) and nothing is applied again.
        harness.version = '222222222222';
        final second = await harness.usecase.run();
        expect(second.favouritesApplied, 0);
        expect(second.favouritesSkipped, 3);
        expect(
          await harness.favouriteRepository.isFavourite(
            MealEntity.fromMealDBO(ekmekDbo),
          ),
          isTrue,
        );
        expect(
          await harness.favouriteRepository.isFavourite(pilav.toMealEntity()),
          isTrue,
        );
      },
    );
  });

  group('activity templates', () {
    test('two syncs upsert by name: one template, updated kcal', () async {
      harness.templatesManifest = [
        {'name': 'Koşu', 'typical_kcal': 300, 'notes': 'sabah koşusu'},
      ];

      final first = await harness.usecase.run();
      expect(first.templatesApplied, 1);
      var templates = await harness.templateRepository.allTemplates();
      expect(templates, hasLength(1));
      expect(templates.single.typicalKcal, 300);

      harness.version = '222222222222';
      harness.templatesManifest = [
        {'name': 'Koşu', 'typical_kcal': 350, 'notes': 'akşam koşusu'},
      ];
      final second = await harness.usecase.run();
      expect(second.templatesApplied, 1);
      templates = await harness.templateRepository.allTemplates();
      expect(templates, hasLength(1), reason: 'no duplicate may appear');
      expect(templates.single.typicalKcal, 350);
      expect(templates.single.notes, 'akşam koşusu');
    });
  });

  group('backup', () {
    test(
      'payload shape, auth header, no token in body, stored name back',
      () async {
        final stored = await harness.backupUsecase.run();

        expect(stored, 'journal-backup-test.json');
        expect(harness.backupRequests, 1);
        expect(harness.lastBackupAuth, 'Bearer token-xyz');
        expect(harness.lastBackupBody, isNot(contains('token-xyz')));
        final payload =
            jsonDecode(harness.lastBackupBody!) as Map<String, dynamic>;
        expect(
          payload.keys,
          containsAll(<String>[
            'exported_at',
            'intake',
            'activity',
            'tracked_days',
            'weight_log',
            'favourites',
            'goal_settings',
          ]),
        );
        final exportedAt = DateTime.tryParse(payload['exported_at'] as String);
        expect(exportedAt, isNotNull);
        expect(exportedAt!.isUtc, isTrue);
        expect(payload['intake'], isA<List>());
        expect(payload['goal_settings'], isA<Map>());
      },
    );

    test('401 is unauthorized', () async {
      harness.backupUnauthorized = true;
      await expectLater(
        harness.backupUsecase.run(),
        throwsA(
          isA<LibrarySyncFailure>().having(
            (f) => f.type,
            'type',
            LibrarySyncFailureType.unauthorized,
          ),
        ),
      );
    });
  });
}
