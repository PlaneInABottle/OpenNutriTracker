import 'dart:async';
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
import 'package:opennutritracker/core/data/data_source/user_data_source.dart';
import 'package:opennutritracker/core/data/data_source/weight_log_data_source.dart';
import 'package:opennutritracker/core/data/data_source/recipe_data_source.dart';
import 'package:opennutritracker/core/data/dbo/config_dbo.dart';
import 'package:opennutritracker/core/data/dbo/favourite_meal_dbo.dart';
import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/meal_dbo.dart';
import 'package:opennutritracker/core/data/dbo/recipe_dbo.dart';
import 'package:opennutritracker/core/data/dbo/fasting_session_dbo.dart';
import 'package:opennutritracker/core/data/dbo/tracked_day_dbo.dart';
import 'package:opennutritracker/core/data/dbo/user_dbo.dart';
import 'package:opennutritracker/core/data/dbo/water_intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/weight_log_dbo.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/custom_activity_template_repository.dart';
import 'package:opennutritracker/core/data/repository/favourite_meal_repository.dart';
import 'package:opennutritracker/core/data/repository/intake_repository.dart';
import 'package:opennutritracker/core/data/repository/recipe_repository.dart';
import 'package:opennutritracker/core/data/repository/tracked_day_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/user_repository.dart';
import 'package:opennutritracker/core/data/repository/weight_log_repository.dart';
import 'package:opennutritracker/core/domain/entity/intake_entity.dart';
import 'package:opennutritracker/core/domain/entity/recipe_entity.dart';
import 'package:opennutritracker/core/domain/entity/recipe_ingredient_entity.dart';
import 'package:opennutritracker/core/domain/entity/tracked_day_entity.dart';
import 'package:opennutritracker/core/domain/entity/user_entity.dart';
import 'package:opennutritracker/core/domain/usecase/add_tracked_day_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/compute_recipe_nutrition_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/delete_all_user_data_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_kcal_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_macro_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/save_recipe_usecase.dart';
import 'package:opennutritracker/core/utils/ai_credential_storage.dart';
import 'package:opennutritracker/core/utils/csv_meal_importer.dart';
import 'package:opennutritracker/core/utils/csv_recipe_importer.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/daily_reminder_scheduler.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/core/utils/notification_service.dart';
import 'package:opennutritracker/core/utils/tracked_day_lock.dart';
import 'package:opennutritracker/core/utils/widget/calorie_widget_labels.dart';
import 'package:opennutritracker/core/utils/widget/calorie_widget_snapshot.dart';
import 'package:opennutritracker/core/utils/widget/calorie_widget_writer.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_nutriments_entity.dart';
import 'package:opennutritracker/features/settings/domain/diary_sync_store.dart';
import 'package:opennutritracker/features/settings/domain/usecase/apply_diary_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/backup_library_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/sync_library_usecase.dart';
import 'package:opennutritracker/generated/l10n.dart';

import '../helpers/fake_hive_db_provider.dart';
import '../helpers/hive_test_setup.dart';

/// In-memory stand-in for the platform keystore, following the pattern
/// in `ai_credential_storage_test.dart`.
class _MemoryStorage implements FlutterSecureStorage {
  final store = <String, String>{};
  bool failReads = false;
  bool failWrites = false;
  Completer<void>? deleteGate;
  final deleteEntered = Completer<void>();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failReads) throw StateError('simulated storage read failure');
    return store[key];
  }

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
    if (failWrites) throw StateError('simulated storage write failure');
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
  }) async {
    if (failWrites) throw StateError('simulated storage write failure');
    final gate = deleteGate;
    if (gate != null) {
      if (!deleteEntered.isCompleted) deleteEntered.complete();
      await gate.future;
    }
    store.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentNotificationService extends NotificationService {
  @override
  Future<void> cancelAllScheduled() async {}
}

class _NoopCalorieWidgetStore implements CalorieWidgetStore {
  @override
  int get generation => 0;

  @override
  Future<void> clear() async {}

  @override
  Future<void> relabel(S s) async {}

  @override
  Future<void> write(
    CalorieWidgetSnapshot snapshot,
    CalorieWidgetLabels labels, {
    int? generation,
  }) async {}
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

class _FakeKcalGoalUsecase extends GetKcalGoalUsecase {
  final double kcal;

  _FakeKcalGoalUsecase(this.kcal)
    : super(
        UserRepository(UserDataSource(FakeHiveDBProvider())),
        ConfigRepository(ConfigDataSource(FakeHiveDBProvider())),
        UserActivityRepository(UserActivityDataSource(FakeHiveDBProvider())),
      );

  @override
  Future<double> getKcalGoal({
    UserEntity? userEntity,
    double? totalKcalActivitiesParam,
    double? kcalUserAdjustment,
  }) async => kcal;
}

class _FakeMacroGoalUsecase extends GetMacroGoalUsecase {
  _FakeMacroGoalUsecase()
    : super(ConfigRepository(ConfigDataSource(FakeHiveDBProvider())));

  @override
  Future<double> getCarbsGoal(double totalCalorieGoal) async => 250;

  @override
  Future<double> getFatsGoal(double totalCalorieGoal) async => 65;

  @override
  Future<double> getProteinsGoal(double totalCalorieGoal) async => 110;
}

/// Delegates to the real tracked-day use case but throws on a chosen
/// phase, so the diary apply's compensation can be exercised.
class _FailingAddTrackedDayUsecase extends AddTrackedDayUsecase {
  final AddTrackedDayUsecase inner;
  bool failEnsure = false;
  bool failCalories = false;
  bool failMacros = false;

  _FailingAddTrackedDayUsecase(this.inner)
    : super(TrackedDayRepository(TrackedDayDataSource(FakeHiveDBProvider())));

  @override
  Future<bool> hasTrackedDay(DateTime day) => inner.hasTrackedDay(day);

  @override
  Future<TrackedDayEntity?> getTrackedDay(DateTime day) =>
      inner.getTrackedDay(day);

  @override
  Future<bool> addNewTrackedDayIfAbsent(
    DateTime day,
    double totalKcalGoal,
    double totalCarbsGoal,
    double totalFatGoal,
    double totalProteinGoal,
  ) async {
    if (failEnsure) throw StateError('simulated ensure-day failure');
    return inner.addNewTrackedDayIfAbsent(
      day,
      totalKcalGoal,
      totalCarbsGoal,
      totalFatGoal,
      totalProteinGoal,
    );
  }

  @override
  Future<void> addDayCaloriesTracked(
    DateTime day,
    double caloriesTracked,
  ) async {
    if (failCalories) throw StateError('simulated calories failure');
    return inner.addDayCaloriesTracked(day, caloriesTracked);
  }

  @override
  Future<void> addDayMacrosTracked(
    DateTime day, {
    double? carbsTracked,
    double? fatTracked,
    double? proteinTracked,
  }) async {
    if (failMacros) throw StateError('simulated macros failure');
    return inner.addDayMacrosTracked(
      day,
      carbsTracked: carbsTracked,
      fatTracked: fatTracked,
      proteinTracked: proteinTracked,
    );
  }

  @override
  Future<void> reconcileDayTracked(
    DateTime day,
    double calories,
    double carbs,
    double fat,
    double protein,
  ) => inner.reconcileDayTracked(day, calories, carbs, fat, protein);
}

/// Delegates to a real repository but throws on chosen intake ids, so a
/// sync can be failed partway through its diary phase.
class _FailingIntakeRepository extends IntakeRepository {
  final IntakeRepository inner;
  final Set<String> failingIds;

  _FailingIntakeRepository(this.inner, this.failingIds)
    : super(IntakeDataSource(FakeHiveDBProvider()));

  @override
  Future<IntakeEntity?> getIntakeById(String intakeId) =>
      inner.getIntakeById(intakeId);

  @override
  Future<void> upsertAllIntakeDBOs(List<IntakeDBO> intakeDBOs) async {
    if (intakeDBOs.any((dbo) => failingIds.contains(dbo.id))) {
      throw StateError('simulated diary write failure');
    }
    return inner.upsertAllIntakeDBOs(intakeDBOs);
  }
}

Map<String, Object?> _mealJson({
  String? code,
  String? name = 'Test Meal',
  String source = 'custom',
  double kcal100 = 200,
  double carbs100 = 10,
  double fat100 = 5,
  double proteins100 = 8,
}) => {
  'code': code,
  'name': name,
  'source': source,
  'nutriments': {
    'energyKcal100': kcal100,
    'carbohydrates100': carbs100,
    'fat100': fat100,
    'proteins100': proteins100,
  },
};

MealEntity _mealEntity({
  String? code,
  String name = 'Test Meal',
  double kcal100 = 200,
  double carbs100 = 10,
  double fat100 = 5,
  double proteins100 = 8,
  MealSourceEntity source = MealSourceEntity.custom,
}) => MealEntity(
  code: code,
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
  nutriments: MealNutrimentsEntity(
    energyKcal100: kcal100,
    carbohydrates100: carbs100,
    fat100: fat100,
    proteins100: proteins100,
    sugars100: null,
    saturatedFat100: null,
    fiber100: null,
  ),
  source: source,
);

Map<String, Object?> _entryJson({
  required String id,
  String unit = 'g',
  num amount = 100,
  String type = 'breakfast',
  String dateTime = '2026-05-13T12:30:00',
  Map<String, Object?>? meal,
}) => {
  'id': id,
  'unit': unit,
  'amount': amount,
  'type': type,
  'meal': meal ?? _mealJson(),
  'dateTime': dateTime,
};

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
  late final Box<String> diarySyncBox;
  late final Box<UserActivityDBO> activityBox;
  late final Box<UserDBO> userBox;
  late final Box<WaterIntakeDBO> waterBox;
  late final Box<FastingSessionDBO> fastingBox;
  late final Box<TrackedDayDBO> trackedDayBox;
  late final Box<WeightLogDBO> weightLogBox;
  late final Box<ConfigDBO> configBox;
  late final CustomMealDataSource mealDataSource;
  late final RecipeRepository recipeRepository;
  late final SaveRecipeUseCase saveRecipeUseCase;
  late final _MemoryStorage secureStorage;
  late final LibrarySyncCredentials credentials;
  late final DiarySyncStore diaryState;
  late final FakeHiveDBProvider provider;
  late final SyncLibraryUsecase usecase;
  late final FavouriteMealRepository favouriteRepository;
  late final CustomActivityTemplateRepository templateRepository;
  late final BackupLibraryUsecase backupUsecase;
  late final IntakeRepository intakeRepository;
  late final AddTrackedDayUsecase addTrackedDayUsecase;
  late final ApplyDiaryUsecase applyDiaryUsecase;
  late final _FakeKcalGoalUsecase kcalGoalUsecase;
  late final _FakeMacroGoalUsecase macroGoalUsecase;
  late final LibrarySyncClient client;

  String version = '111111111111';
  String mealsContent = '';
  String recipesContent = '';
  String diaryContent = '{"entries":[]}';
  bool includeDiaryFile = false;
  bool corruptMealsBody = false;
  bool corruptDiaryBody = false;
  int manifestRequests = 0;
  int csvRequests = 0;
  Future<void> Function()? onManifestRequest;
  int diaryRequests = 0;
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
    diarySyncBox = await Hive.openBox<String>('library_sync_diary_state_$tag');
    activityBox = await Hive.openBox<UserActivityDBO>(
      'library_sync_activity_$tag',
    );
    userBox = await Hive.openBox<UserDBO>('library_sync_user_$tag');
    waterBox = await Hive.openBox<WaterIntakeDBO>('library_sync_water_$tag');
    fastingBox = await Hive.openBox<FastingSessionDBO>(
      'library_sync_fasting_$tag',
    );
    trackedDayBox = await Hive.openBox<TrackedDayDBO>(
      'library_sync_tracked_$tag',
    );
    weightLogBox = await Hive.openBox<WeightLogDBO>('library_sync_weight_$tag');
    configBox = await Hive.openBox<ConfigDBO>('library_sync_config_$tag');
    provider = FakeHiveDBProvider(
      customMealBox: mealBox,
      recipeBox: recipeBox,
      favouriteMealBox: favouriteBox,
      customActivityTemplateBox: templateBox,
      intakeBox: intakeBox,
      diarySyncBox: diarySyncBox,
      userActivityBox: activityBox,
      userBox: userBox,
      waterIntakeBox: waterBox,
      fastingBox: fastingBox,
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
    intakeRepository = IntakeRepository(IntakeDataSource(provider));
    addTrackedDayUsecase = AddTrackedDayUsecase(
      TrackedDayRepository(TrackedDayDataSource(provider)),
    );
    kcalGoalUsecase = _FakeKcalGoalUsecase(2000);
    macroGoalUsecase = _FakeMacroGoalUsecase();
    diaryState = DiarySyncStore(provider);
    applyDiaryUsecase = ApplyDiaryUsecase(
      intakeRepository,
      mealDataSource,
      recipeRepository,
      addTrackedDayUsecase,
      kcalGoalUsecase,
      macroGoalUsecase,
      diaryState,
    );
    secureStorage = _MemoryStorage();
    credentials = LibrarySyncCredentials(secureStorage);
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('token-xyz');

    client = LibrarySyncClient(
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/v1/library/manifest')) {
          manifestRequests++;
          await onManifestRequest?.call();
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
        if (path.endsWith('/v1/library/diary.json')) {
          diaryRequests++;
          return http.Response.bytes(
            utf8.encode(corruptDiaryBody ? '{"entries":[]}' : diaryContent),
            200,
          );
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
    usecase = buildUsecase();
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

  SyncLibraryUsecase buildUsecase({
    ApplyDiaryUsecase? applyDiary,
    DiarySyncStore? diaryState,
  }) => SyncLibraryUsecase(
    client,
    credentials,
    mealDataSource,
    recipeRepository,
    saveRecipeUseCase,
    templateRepository,
    favouriteRepository,
    applyDiary ?? applyDiaryUsecase,
    diaryState ?? this.diaryState,
    photoWriter: (kind, relativePath, bytes) async {
      writtenPhotos[relativePath] = bytes;
    },
  );

  ApplyDiaryUsecase applyWithIntake(IntakeRepository intake) =>
      applyWith(intake: intake);

  ApplyDiaryUsecase applyWith({
    IntakeRepository? intake,
    AddTrackedDayUsecase? trackedDay,
    DiarySyncStore? diaryState,
  }) => ApplyDiaryUsecase(
    intake ?? intakeRepository,
    mealDataSource,
    recipeRepository,
    trackedDay ?? addTrackedDayUsecase,
    kcalGoalUsecase,
    macroGoalUsecase,
    diaryState ?? this.diaryState,
  );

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
        if (includeDiaryFile)
          'diary': file('/v1/library/diary.json', diaryContent),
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
    await diarySyncBox.deleteFromDisk();
    await userBox.deleteFromDisk();
    await waterBox.deleteFromDisk();
    await fastingBox.deleteFromDisk();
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
      expect(harness.diaryState.readVersion(), '111111111111');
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

  test(
    'concurrent run calls are serialized; the second sees upToDate',
    () async {
      final firstManifestEntered = Completer<void>();
      final releaseFirstManifest = Completer<void>();
      var manifestCalls = 0;
      harness.onManifestRequest = () async {
        manifestCalls++;
        if (manifestCalls == 1) {
          firstManifestEntered.complete();
          await releaseFirstManifest.future;
        }
      };

      final firstFuture = harness.usecase.run();
      await firstManifestEntered.future;
      final secondFuture = harness.usecase.run();
      // Give a non-serialized second call enough turns to reach the
      // manifest endpoint; serialized, it must still be waiting on the
      // lock and have sent nothing.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(harness.manifestRequests, 1);
      expect(manifestCalls, 1);

      releaseFirstManifest.complete();
      final first = await firstFuture;
      final second = await secondFuture;

      expect(first.upToDate, isFalse);
      expect(second.upToDate, isTrue);
      expect(second.createdMeals, 0);
      expect(second.updatedMeals, 0);
      expect(second.createdRecipes, 0);
      expect(second.updatedRecipes, 0);
      expect(second.skippedRows, 0);
      expect(second.diaryApplied, 0);
      expect(second.diarySkipped, 0);
      expect(harness.manifestRequests, 2);
      expect(harness.csvRequests, 2);
      expect(harness.diaryRequests, 0);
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

  group('diary', () {
    String diaryJson(List<Object?> entries) => jsonEncode({'entries': entries});

    test('a manifest without files.diary skips the diary phase', () async {
      final result = await harness.usecase.run();

      expect(result.diaryApplied, 0);
      expect(result.diarySkipped, 0);
      expect(harness.diaryRequests, 0);
      expect(harness.intakeBox.isEmpty, isTrue);
    });

    test(
      'applies a custom entry, creates the tracked day and adds totals',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([
          _entryJson(
            id: 'diary-1',
            unit: 'g',
            amount: 50,
            type: 'lunch',
            dateTime: '2026-05-13T12:30:00',
            meal: _mealJson(
              name: 'Server Bowl',
              source: 'custom',
              kcal100: 200,
              carbs100: 20,
              fat100: 10,
              proteins100: 12,
            ),
          ),
        ]);

        final result = await harness.usecase.run();

        expect(result.diaryApplied, 1);
        expect(result.diarySkipped, 0);
        expect(harness.diaryRequests, 1);
        final dbo = harness.intakeBox.values.single;
        expect(dbo.id, 'diary-1');
        expect(dbo.unit, 'g');
        expect(dbo.amount, 50);
        expect(dbo.type.name, 'lunch');
        expect(dbo.dateTime, DateTime(2026, 5, 13, 12, 30));
        expect(dbo.dateTime.isUtc, isFalse);
        expect(dbo.meal.name, 'Server Bowl');
        expect(dbo.meal.source, MealSourceDBO.custom);
        expect(dbo.meal.nutriments.energyKcal100, 200);
        expect(dbo.meal.nutriments.carbohydrates100, 20);
        expect(dbo.meal.nutriments.fat100, 10);
        expect(dbo.meal.nutriments.proteins100, 12);

        final day = harness.trackedDayBox.values.single;
        expect(day.day, DateTime(2026, 5, 13));
        expect(day.calorieGoal, 2000);
        expect(day.carbsGoal, 250);
        expect(day.fatGoal, 65);
        expect(day.proteinGoal, 110);
        expect(day.caloriesTracked, closeTo(100, 0.001));
        expect(day.carbsTracked, closeTo(10, 0.001));
        expect(day.fatTracked, closeTo(5, 0.001));
        expect(day.proteinTracked, closeTo(6, 0.001));
        expect(await harness.credentials.readVersion(), harness.version);
      },
    );

    test('resolves a custom entry to the local library meal', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([
        _entryJson(
          id: 'custom-local',
          meal: _mealJson(
            name: 'Ekmek (beyaz)',
            source: 'custom',
            kcal100: 999,
          ),
        ),
      ]);

      final result = await harness.usecase.run();

      expect(result.diaryApplied, 1);
      final local = harness.mealDataSource.getAllCustomMeals().singleWhere(
        (m) => m.name == 'Ekmek (beyaz)',
      );
      final meal = harness.intakeBox.values.single.meal;
      expect(meal.name, local.name);
      expect(meal.code, local.code);
      expect(meal.nutriments.energyKcal100, local.nutriments.energyKcal100);
      expect(meal.nutriments.energyKcal100, isNot(999));
    });

    test('resolves a recipe entry to the local recipe meal', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([
        _entryJson(
          id: 'recipe-local',
          meal: _mealJson(
            name: 'Pirinç Pilavı',
            source: 'recipe',
            kcal100: 999,
          ),
        ),
      ]);

      final result = await harness.usecase.run();

      expect(result.diaryApplied, 1);
      final recipe = harness.recipeRepository.getAllRecipes().singleWhere(
        (r) => r.name == 'Pirinç Pilavı',
      );
      final meal = harness.intakeBox.values.single.meal;
      expect(meal.code, recipe.id);
      expect(meal.name, recipe.name);
      expect(meal.source, MealSourceDBO.recipe);
      expect(meal.mealQuantity, recipe.totalWeightG.toString());
      expect(
        meal.nutriments.energyKcal100,
        recipe.aggregatedNutrimentsPer100.energyKcal100,
      );
      expect(meal.nutriments.energyKcal100, isNot(999));
    });

    test(
      'unresolved custom and recipe entries keep the embedded meal',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([
          _entryJson(
            id: 'missing-custom',
            meal: _mealJson(
              code: 'embedded-custom',
              name: 'Hayali Yemek',
              source: 'custom',
              kcal100: 123,
            ),
          ),
          _entryJson(
            id: 'missing-recipe',
            meal: _mealJson(
              code: 'embedded-recipe',
              name: 'Hayali Tarif',
              source: 'recipe',
              kcal100: 456,
            ),
          ),
        ]);

        final result = await harness.usecase.run();

        expect(result.diaryApplied, 2);
        final custom = harness.intakeBox.values.singleWhere(
          (d) => d.id == 'missing-custom',
        );
        expect(custom.meal.code, 'embedded-custom');
        expect(custom.meal.name, 'Hayali Yemek');
        expect(custom.meal.source, MealSourceDBO.custom);
        expect(custom.meal.nutriments.energyKcal100, 123);
        final recipe = harness.intakeBox.values.singleWhere(
          (d) => d.id == 'missing-recipe',
        );
        expect(recipe.meal.code, 'embedded-recipe');
        expect(recipe.meal.name, 'Hayali Tarif');
        expect(recipe.meal.source, MealSourceDBO.recipe);
        expect(recipe.meal.nutriments.energyKcal100, 456);
      },
    );

    test('re-fetching the same diary entries skips existing intakes', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);

      final first = await harness.usecase.run();
      expect(first.diaryApplied, 1);
      expect(first.diarySkipped, 0);
      final firstTotals = (
        harness.trackedDayBox.values.single.caloriesTracked,
        harness.trackedDayBox.values.single.carbsTracked,
      );

      harness.version = '222222222222';
      final second = await harness.usecase.run();

      expect(second.upToDate, isFalse);
      expect(second.diaryApplied, 0);
      expect(second.diarySkipped, 1);
      expect(harness.diaryRequests, 2);
      expect(harness.intakeBox.length, 1);
      expect(
        harness.trackedDayBox.values.single.caloriesTracked,
        firstTotals.$1,
      );
      expect(harness.trackedDayBox.values.single.carbsTracked, firstTotals.$2);
    });

    test('diary change under a new version downloads and applies it', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
      final first = await harness.usecase.run();
      expect(first.diaryApplied, 1);

      harness.version = '333333333333';
      harness.diaryContent = diaryJson([
        _entryJson(id: 'diary-1'),
        _entryJson(id: 'diary-2'),
      ]);
      final second = await harness.usecase.run();

      expect(second.diaryApplied, 1);
      expect(second.diarySkipped, 1);
      expect(harness.diaryRequests, 2);
      expect(harness.intakeBox.length, 2);
      expect(
        harness.trackedDayBox.values.single.caloriesTracked,
        closeTo(400, 0.001),
      );
      expect(await harness.credentials.readVersion(), '333333333333');
    });

    test(
      'a locally deleted synced entry is not resurrected by a diary change',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
        final first = await harness.usecase.run();
        expect(first.diaryApplied, 1);

        // Delete the synced intake locally, as the Diary screen does
        // (including reconciling its tracked-day totals).
        await harness.intakeBox.delete(harness.intakeBox.keys.single);
        final day = harness.trackedDayBox.values.single.day;
        await harness.addTrackedDayUsecase.reconcileDayTracked(day, 0, 0, 0, 0);
        expect(harness.intakeBox.isEmpty, isTrue);

        harness.version = '222222222222';
        harness.diaryContent = diaryJson([
          _entryJson(id: 'diary-1'),
          _entryJson(id: 'diary-2'),
        ]);
        final second = await harness.usecase.run();

        expect(second.diaryApplied, 1);
        expect(second.diarySkipped, 1);
        expect(harness.intakeBox.values.map((d) => d.id), ['diary-2']);
        expect(
          harness.trackedDayBox.values.single.caloriesTracked,
          closeTo(200, 0.001),
        );
        expect(harness.diaryState.isApplied('diary-1'), isTrue);
        expect(harness.diaryState.isApplied('diary-2'), isTrue);
      },
    );

    test(
      'diary marker and applied ids are per profile; B still gets the diary',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
        final first = await harness.usecase.run();
        expect(first.diaryApplied, 1);
        expect(harness.diaryState.readVersion(), harness.version);

        final tag = DateTime.now().microsecondsSinceEpoch;
        final intakeB = await Hive.openBox<IntakeDBO>(
          'library_sync_intake_b_$tag',
        );
        final trackedB = await Hive.openBox<TrackedDayDBO>(
          'library_sync_tracked_b_$tag',
        );
        final configB = await Hive.openBox<ConfigDBO>(
          'library_sync_config_b_$tag',
        );
        final diaryB = await Hive.openBox<String>(
          'library_sync_diary_state_b_$tag',
        );
        final providerB = FakeHiveDBProvider(
          intakeBox: intakeB,
          trackedDayBox: trackedB,
          configBox: configB,
          diarySyncBox: diaryB,
        );
        final diaryStateB = DiarySyncStore(providerB);
        final applyDiaryB = harness.applyWith(
          intake: IntakeRepository(IntakeDataSource(providerB)),
          trackedDay: AddTrackedDayUsecase(
            TrackedDayRepository(TrackedDayDataSource(providerB)),
          ),
          diaryState: diaryStateB,
        );
        final usecaseB = harness.buildUsecase(
          applyDiary: applyDiaryB,
          diaryState: diaryStateB,
        );

        final second = await usecaseB.run();

        expect(second.upToDate, isFalse);
        expect(second.diaryApplied, 1);
        expect(second.diarySkipped, 0);
        expect(intakeB.values.single.id, 'diary-1');
        expect(diaryStateB.readVersion(), harness.version);
        expect(harness.diarySyncBox.get('version'), harness.version);

        // Profile A keeps its own marker and is already up to date.
        final third = await harness.usecase.run();
        expect(third.upToDate, isTrue);
        expect(harness.intakeBox.values.single.id, 'diary-1');
      },
    );

    test(
      'reset during an in-flight sync discards diary and marker writes',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
        final entered = Completer<void>();
        final gate = Completer<void>();
        harness.onManifestRequest = () async {
          if (!entered.isCompleted) entered.complete();
          await gate.future;
        };

        final syncFuture = harness.usecase.run();
        await entered.future;

        final reset = DeleteAllUserDataUsecase(
          harness.provider,
          DailyReminderScheduler(
            ConfigRepository(ConfigDataSource(harness.provider)),
            _SilentNotificationService(),
          ),
          AiCredentialStorage(_MemoryStorage()),
          harness.credentials,
          calorieWidgetStore: _NoopCalorieWidgetStore(),
        );
        await reset.deleteAll();
        gate.complete();
        final result = await syncFuture;

        expect(result.diaryApplied, 0);
        expect(harness.intakeBox.isEmpty, isTrue);
        expect(harness.trackedDayBox.isEmpty, isTrue);
        expect(harness.diarySyncBox.isEmpty, isTrue);
        expect(harness.diaryState.readVersion(), isNull);
        expect(await harness.credentials.readEndpoint(), '');
        expect(await harness.credentials.readToken(), isNull);
        expect(await harness.credentials.readVersion(), isNull);
        expect(await harness.credentials.readSyncedAt(), isNull);
      },
    );

    test(
      'reset clears sync credentials inside the lock: no new-sync window',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
        final manifestReached = Completer<void>();
        harness.onManifestRequest = () async {
          if (!manifestReached.isCompleted) manifestReached.complete();
        };
        final deleteGate = Completer<void>();
        harness.secureStorage.deleteGate = deleteGate;

        final reset = DeleteAllUserDataUsecase(
          harness.provider,
          DailyReminderScheduler(
            ConfigRepository(ConfigDataSource(harness.provider)),
            _SilentNotificationService(),
          ),
          AiCredentialStorage(_MemoryStorage()),
          harness.credentials,
          calorieWidgetStore: _NoopCalorieWidgetStore(),
        );
        final resetFuture = reset.deleteAll();
        await harness.secureStorage.deleteEntered.future;

        // Reset is blocked clearing credentials while still holding the
        // invalidation lock; a sync started now reads the pre-reset
        // credentials but must not repopulate the cleared profile.
        final syncFuture = harness.usecase.run();
        await manifestReached.future;
        deleteGate.complete();
        await resetFuture;
        final result = await syncFuture;

        expect(result.diaryApplied, 0);
        expect(harness.intakeBox.isEmpty, isTrue);
        expect(harness.trackedDayBox.isEmpty, isTrue);
        expect(harness.diarySyncBox.isEmpty, isTrue);
        expect(harness.diaryState.readVersion(), isNull);
        expect(await harness.credentials.readEndpoint(), '');
        expect(await harness.credentials.readToken(), isNull);
        expect(await harness.credentials.readVersion(), isNull);
        expect(await harness.credentials.readSyncedAt(), isNull);
      },
    );

    test('invalid entries are skipped while valid ones still land', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([
        _entryJson(id: 'valid-entry'),
        _entryJson(id: 'bad-amount', amount: 0),
        _entryJson(id: '   '),
        _entryJson(id: 'bad-unit', unit: ' '),
        _entryJson(id: 'bad-type', type: 'brunch'),
        _entryJson(id: 'bad-date', dateTime: 'not-a-date'),
        'not-an-object',
      ]);

      final result = await harness.usecase.run();

      expect(result.diaryApplied, 1);
      expect(result.diarySkipped, 6);
      expect(harness.intakeBox.values.single.id, 'valid-entry');
      expect(await harness.credentials.readVersion(), harness.version);
    });

    test('malformed diary root aborts before any writes', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = '{"entries":"not-a-list"}';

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
      expect(harness.mealBox.isEmpty, isTrue);
      expect(harness.recipeBox.isEmpty, isTrue);
      expect(harness.intakeBox.isEmpty, isTrue);
      expect(harness.trackedDayBox.isEmpty, isTrue);
      expect(await harness.credentials.readVersion(), isNull);
    });

    test('diary checksum mismatch aborts before any writes', () async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
      harness.corruptDiaryBody = true;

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
      expect(harness.mealBox.isEmpty, isTrue);
      expect(harness.recipeBox.isEmpty, isTrue);
      expect(harness.intakeBox.isEmpty, isTrue);
      expect(harness.trackedDayBox.isEmpty, isTrue);
      expect(await harness.credentials.readVersion(), isNull);
    });

    test(
      'diary failure leaves the version unstored and retry applies the rest',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([
          _entryJson(id: 'diary-1'),
          _entryJson(id: 'diary-2'),
        ]);
        final failing = _FailingIntakeRepository(harness.intakeRepository, {
          'diary-2',
        });
        final failingUsecase = harness.buildUsecase(
          applyDiary: harness.applyWithIntake(failing),
        );

        await expectLater(
          failingUsecase.run(),
          throwsA(
            isA<LibrarySyncFailure>().having(
              (f) => f.type,
              'type',
              LibrarySyncFailureType.serverError,
            ),
          ),
        );
        expect(harness.mealBox.length, greaterThan(0));
        expect(harness.recipeBox.length, greaterThan(0));
        expect(harness.intakeBox.values.map((d) => d.id), ['diary-1']);
        expect(
          harness.trackedDayBox.values.single.caloriesTracked,
          closeTo(200, 0.001),
        );
        expect(await harness.credentials.readVersion(), isNull);

        failing.failingIds.clear();
        final retry = await failingUsecase.run();

        expect(retry.diaryApplied, 1);
        expect(retry.diarySkipped, 1);
        expect(harness.intakeBox.values.map((d) => d.id).toSet(), {
          'diary-1',
          'diary-2',
        });
        expect(
          harness.trackedDayBox.values.single.caloriesTracked,
          closeTo(400, 0.001),
        );
        expect(await harness.credentials.readVersion(), harness.version);
      },
    );
    test(
      'UTC and offset timestamps file entries under the local day and time',
      () async {
        harness.includeDiaryFile = true;
        const zRaw = '2026-05-13T23:30:00Z';
        const offsetRaw = '2026-05-13T01:30:00+03:00';
        harness.diaryContent = diaryJson([
          _entryJson(
            id: 'utc-entry',
            dateTime: zRaw,
            meal: _mealJson(name: 'Utc Meal', source: 'custom'),
          ),
          _entryJson(
            id: 'offset-entry',
            dateTime: offsetRaw,
            meal: _mealJson(name: 'Offset Meal', source: 'custom'),
          ),
        ]);

        final result = await harness.usecase.run();

        expect(result.diaryApplied, 2);
        final zExpected = DateTime.parse(zRaw).toLocal();
        final offsetExpected = DateTime.parse(offsetRaw).toLocal();
        final zDbo = harness.intakeBox.values.singleWhere(
          (d) => d.id == 'utc-entry',
        );
        final offsetDbo = harness.intakeBox.values.singleWhere(
          (d) => d.id == 'offset-entry',
        );
        expect(zDbo.dateTime.isUtc, isFalse);
        expect(zDbo.dateTime, zExpected);
        expect(offsetDbo.dateTime.isUtc, isFalse);
        expect(offsetDbo.dateTime, offsetExpected);

        final zDay = DateTime(zExpected.year, zExpected.month, zExpected.day);
        final offsetDay = DateTime(
          offsetExpected.year,
          offsetExpected.month,
          offsetExpected.day,
        );
        final expectedByDay = <DateTime, double>{};
        expectedByDay.update(zDay, (v) => v + 200, ifAbsent: () => 200);
        expectedByDay.update(offsetDay, (v) => v + 200, ifAbsent: () => 200);
        final days = harness.trackedDayBox.values.toList();
        expect(days, hasLength(expectedByDay.length));
        for (final day in days) {
          expect(day.caloriesTracked, closeTo(expectedByDay[day.day]!, 0.001));
        }
      },
    );

    test(
      'old-build upgrade: stored library version alone still runs the diary',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([_entryJson(id: 'diary-1')]);
        // Simulate a previous build that stored only the library version.
        await harness.credentials.writeVersion(harness.version);

        final first = await harness.usecase.run();

        expect(first.upToDate, isFalse);
        expect(first.diaryApplied, 1);
        expect(harness.diaryRequests, 1);
        expect(harness.intakeBox.length, 1);
        expect(harness.intakeBox.values.single.id, 'diary-1');
        expect(await harness.credentials.readVersion(), harness.version);
        expect(harness.diaryState.readVersion(), harness.version);

        final diaryRequestsAfterFirst = harness.diaryRequests;
        final second = await harness.usecase.run();
        expect(second.upToDate, isTrue);
        expect(harness.diaryRequests, diaryRequestsAfterFirst);
        expect(harness.intakeBox.length, 1);
      },
    );

    test(
      'profile switch between fetch and apply writes no diary and retries once',
      () async {
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([
          _entryJson(
            id: 'diary-1',
            amount: 50,
            meal: _mealJson(
              name: 'Bowl',
              source: 'custom',
              kcal100: 200,
              carbs100: 20,
              fat100: 10,
              proteins100: 12,
            ),
          ),
        ]);
        var switched = false;
        harness.onManifestRequest = () async {
          if (switched) return;
          switched = true;
          await withProfileSwitchLock(() async {});
        };

        final first = await harness.usecase.run();

        expect(first.diaryApplied, 0);
        expect(first.diarySkipped, 0);
        expect(harness.intakeBox.isEmpty, isTrue);
        expect(harness.trackedDayBox.isEmpty, isTrue);
        expect(await harness.credentials.readVersion(), isNull);
        expect(harness.diaryState.readVersion(), isNull);
        expect(await harness.credentials.readSyncedAt(), isNull);

        final retry = await harness.usecase.run();
        expect(retry.upToDate, isFalse);
        expect(retry.diaryApplied, 1);
        expect(harness.intakeBox.length, 1);
        expect(harness.intakeBox.values.single.id, 'diary-1');
        expect(
          harness.trackedDayBox.values.single.caloriesTracked,
          closeTo(100, 0.001),
        );
        expect(await harness.credentials.readVersion(), harness.version);
        expect(harness.diaryState.readVersion(), harness.version);

        final third = await harness.usecase.run();
        expect(third.upToDate, isTrue);
        expect(harness.intakeBox.length, 1);
      },
    );

    Future<void> verifyDiaryFailureRecovers({
      bool ensure = false,
      bool calories = false,
      bool macros = false,
    }) async {
      harness.includeDiaryFile = true;
      harness.diaryContent = diaryJson([
        _entryJson(
          id: 'diary-1',
          amount: 50,
          meal: _mealJson(
            name: 'Bowl',
            source: 'custom',
            kcal100: 200,
            carbs100: 20,
            fat100: 10,
            proteins100: 12,
          ),
        ),
      ]);
      final failingDay =
          _FailingAddTrackedDayUsecase(harness.addTrackedDayUsecase)
            ..failEnsure = ensure
            ..failCalories = calories
            ..failMacros = macros;
      final usecase = harness.buildUsecase(
        applyDiary: harness.applyWith(trackedDay: failingDay),
      );

      await expectLater(
        usecase.run(),
        throwsA(
          isA<LibrarySyncFailure>().having(
            (f) => f.type,
            'type',
            LibrarySyncFailureType.serverError,
          ),
        ),
      );

      expect(harness.intakeBox.isEmpty, isTrue, reason: 'no orphan intake');
      if (ensure) {
        expect(harness.trackedDayBox.isEmpty, isTrue);
      } else {
        final day = harness.trackedDayBox.values.single;
        expect(day.caloriesTracked, 0);
        expect(day.carbsTracked ?? 0, 0);
        expect(day.fatTracked ?? 0, 0);
        expect(day.proteinTracked ?? 0, 0);
      }
      expect(await harness.credentials.readVersion(), isNull);
      expect(harness.diaryState.readVersion(), isNull);
      expect(await harness.credentials.readSyncedAt(), isNull);

      failingDay
        ..failEnsure = false
        ..failCalories = false
        ..failMacros = false;
      final retry = await usecase.run();

      expect(retry.diaryApplied, 1);
      expect(retry.diarySkipped, 0);
      expect(harness.intakeBox.length, 1);
      expect(harness.intakeBox.values.single.id, 'diary-1');
      final day = harness.trackedDayBox.values.single;
      expect(day.caloriesTracked, closeTo(100, 0.001));
      expect(day.carbsTracked, closeTo(10, 0.001));
      expect(day.fatTracked, closeTo(5, 0.001));
      expect(day.proteinTracked, closeTo(6, 0.001));
      expect(await harness.credentials.readVersion(), harness.version);
      expect(harness.diaryState.readVersion(), harness.version);
    }

    test(
      'failure creating the tracked day leaves no intake and retries cleanly',
      () => verifyDiaryFailureRecovers(ensure: true),
    );

    test(
      'failure adding calories rolls back the intake and retries cleanly',
      () => verifyDiaryFailureRecovers(calories: true),
    );

    test(
      'failure adding macros restores pre-entry totals and retries cleanly',
      () => verifyDiaryFailureRecovers(macros: true),
    );

    test(
      'duplicate custom names resolve by code; ambiguous name falls back',
      () async {
        await harness.mealDataSource.saveCustomMeal(
          MealDBO.fromMealEntity(
            _mealEntity(code: 'dup-c1', name: 'Çift Yemek', kcal100: 111),
          ),
        );
        await harness.mealDataSource.saveCustomMeal(
          MealDBO.fromMealEntity(
            _mealEntity(code: 'dup-c2', name: 'Çift Yemek', kcal100: 222),
          ),
        );
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([
          _entryJson(
            id: 'custom-by-code',
            meal: _mealJson(
              code: 'dup-c2',
              name: 'Çift Yemek',
              source: 'custom',
              kcal100: 999,
            ),
          ),
          _entryJson(
            id: 'custom-ambiguous',
            meal: _mealJson(name: 'Çift Yemek', source: 'custom', kcal100: 456),
          ),
        ]);

        final result = await harness.usecase.run();

        expect(result.diaryApplied, 2);
        final byCode = harness.intakeBox.values
            .singleWhere((d) => d.id == 'custom-by-code')
            .meal;
        expect(byCode.code, 'dup-c2');
        expect(byCode.nutriments.energyKcal100, 222);
        final ambiguous = harness.intakeBox.values
            .singleWhere((d) => d.id == 'custom-ambiguous')
            .meal;
        expect(ambiguous.code, isNull);
        expect(ambiguous.nutriments.energyKcal100, 456);
      },
    );

    test(
      'duplicate recipe names resolve by id; ambiguous name falls back',
      () async {
        RecipeEntity recipe(String id, double kcal) => RecipeEntity(
          id: id,
          name: 'Aynı Tarif',
          description: null,
          ingredients: const [],
          totalWeightG: 100,
          aggregatedNutrimentsPer100: _nutriments(kcal),
          createdAt: DateTime(2024, 1, 1),
          updatedAt: DateTime(2024, 1, 1),
          servingsCount: 1,
        );
        await harness.recipeRepository.saveRecipe(recipe('recipe-1', 111));
        await harness.recipeRepository.saveRecipe(recipe('recipe-2', 222));
        harness.includeDiaryFile = true;
        harness.diaryContent = diaryJson([
          _entryJson(
            id: 'recipe-by-id',
            meal: _mealJson(
              code: 'recipe-2',
              name: 'Aynı Tarif',
              source: 'recipe',
              kcal100: 999,
            ),
          ),
          _entryJson(
            id: 'recipe-ambiguous',
            meal: _mealJson(name: 'Aynı Tarif', source: 'recipe', kcal100: 456),
          ),
        ]);

        final result = await harness.usecase.run();

        expect(result.diaryApplied, 2);
        final byId = harness.intakeBox.values
            .singleWhere((d) => d.id == 'recipe-by-id')
            .meal;
        expect(byId.code, 'recipe-2');
        expect(byId.nutriments.energyKcal100, 222);
        final ambiguous = harness.intakeBox.values
            .singleWhere((d) => d.id == 'recipe-ambiguous')
            .meal;
        expect(ambiguous.code, isNull);
        expect(ambiguous.nutriments.energyKcal100, 456);
      },
    );
  });

  test(
    'secure-storage failures map to storageError for sync and backup',
    () async {
      harness.secureStorage.failReads = true;
      await expectLater(
        harness.usecase.run(),
        throwsA(
          isA<LibrarySyncFailure>().having(
            (f) => f.type,
            'type',
            LibrarySyncFailureType.storageError,
          ),
        ),
      );
      await expectLater(
        harness.backupUsecase.run(),
        throwsA(
          isA<LibrarySyncFailure>().having(
            (f) => f.type,
            'type',
            LibrarySyncFailureType.storageError,
          ),
        ),
      );

      harness.secureStorage.failReads = false;
      harness.secureStorage.failWrites = true;
      await expectLater(
        harness.usecase.run(),
        throwsA(
          isA<LibrarySyncFailure>().having(
            (f) => f.type,
            'type',
            LibrarySyncFailureType.storageError,
          ),
        ),
      );
      expect(await harness.credentials.readVersion(), isNull);
      expect(await harness.credentials.readSyncedAt(), isNull);
    },
  );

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
        {'name': 'Koşu', 'typical_kcal': 612.5, 'notes': 'akşam koşusu'},
      ];
      final second = await harness.usecase.run();
      expect(second.templatesApplied, 1);
      templates = await harness.templateRepository.allTemplates();
      expect(templates, hasLength(1), reason: 'no duplicate may appear');
      expect(templates.single.typicalKcal, 612.5);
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
