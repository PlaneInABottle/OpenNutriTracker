import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hive_ce/hive.dart';
import 'package:opennutritracker/core/data/dbo/config_dbo.dart';
import 'package:opennutritracker/core/data/dbo/fasting_session_dbo.dart';
import 'package:opennutritracker/core/data/dbo/favourite_meal_dbo.dart';
import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/tracked_day_dbo.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_dbo.dart';
import 'package:opennutritracker/core/data/dbo/user_dbo.dart';
import 'package:opennutritracker/core/data/dbo/water_intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/weight_log_dbo.dart';
import 'package:opennutritracker/core/domain/usecase/delete_all_user_data_usecase.dart';
import 'package:opennutritracker/core/utils/ai_credential_storage.dart';
import 'package:opennutritracker/core/utils/daily_reminder_scheduler.dart';
import 'package:opennutritracker/core/utils/notification_service.dart';
import 'package:opennutritracker/core/utils/tracked_day_lock.dart';
import 'package:opennutritracker/core/utils/widget/calorie_widget_labels.dart';
import 'package:opennutritracker/core/utils/widget/calorie_widget_snapshot.dart';
import 'package:opennutritracker/core/utils/widget/calorie_widget_writer.dart';
import 'package:opennutritracker/generated/l10n.dart';
import 'package:opennutritracker/core/data/data_source/config_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_activity_template_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/favourite_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/intake_data_source.dart';
import 'package:opennutritracker/core/data/data_source/tracked_day_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_data_source.dart';
import 'package:opennutritracker/core/data/data_source/weight_log_data_source.dart';
import 'package:opennutritracker/core/data/data_source/recipe_data_source.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/custom_activity_template_repository.dart';
import 'package:opennutritracker/core/data/repository/favourite_meal_repository.dart';
import 'package:opennutritracker/core/data/repository/intake_repository.dart';
import 'package:opennutritracker/core/data/repository/recipe_repository.dart';
import 'package:opennutritracker/core/data/repository/tracked_day_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/user_repository.dart';
import 'package:opennutritracker/core/data/repository/weight_log_repository.dart';
import 'package:opennutritracker/core/domain/usecase/add_tracked_day_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/compute_recipe_nutrition_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_kcal_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_macro_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/save_recipe_usecase.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/features/settings/domain/diary_sync_store.dart';
import 'package:opennutritracker/features/settings/domain/library_sync_result.dart';
import 'package:opennutritracker/features/settings/domain/usecase/apply_diary_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/backup_library_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/sync_library_usecase.dart';
import 'package:opennutritracker/features/settings/presentation/bloc/server_sync_bloc.dart';

import '../helpers/fake_hive_db_provider.dart';
import '../helpers/hive_test_setup.dart';

/// In-memory stand-in for the platform keystore, following the pattern
/// in `ai_credential_storage_test.dart`.
class _MemoryStorage implements FlutterSecureStorage {
  final store = <String, String>{};
  Completer<void>? writeGate;
  Completer<void>? writeEntered;
  Completer<void>? deleteGate;
  Completer<void>? deleteEntered;
  bool failWrites = false;
  bool failReads = false;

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
    final entered = writeEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final gate = writeGate;
    if (gate != null) await gate.future;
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
    final gate = deleteGate;
    if (gate != null) {
      final entered = deleteEntered;
      if (entered != null && !entered.isCompleted) entered.complete();
      await gate.future;
    }
    store.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A sync use case that records which token was stored at the moment
/// [run] executed — the observable difference between "save, then
/// sync" and "sync with whatever was there before". The Hive-backed
/// collaborators are inert constructions: [run] is overridden and
/// never touches them.
class _FakeSyncUsecase extends SyncLibraryUsecase {
  final LibrarySyncCredentials creds;
  final tokensAtRun = <String?>[];
  Object? errorToThrow;
  int runCount = 0;
  Completer<void>? gate;
  LibrarySyncResult result = const LibrarySyncResult(
    createdMeals: 1,
    updatedMeals: 0,
    createdRecipes: 2,
    updatedRecipes: 0,
    skippedRows: 0,
    libraryVersion: 'abc123abc123',
  );

  _FakeSyncUsecase(this.creds)
    : super(
        LibrarySyncClient(
          client: MockClient((_) async => http.Response('{}', 404)),
        ),
        creds,
        CustomMealDataSource(FakeHiveDBProvider()),
        RecipeRepository(RecipeDataSource(FakeHiveDBProvider())),
        SaveRecipeUseCase(
          RecipeRepository(RecipeDataSource(FakeHiveDBProvider())),
          ComputeRecipeNutritionUseCase(),
        ),
        CustomActivityTemplateRepository(
          CustomActivityTemplateDataSource(FakeHiveDBProvider()),
        ),
        FavouriteMealRepository(
          FavouriteMealDataSource(FakeHiveDBProvider()),
          CustomMealDataSource(FakeHiveDBProvider()),
          RecipeDataSource(FakeHiveDBProvider()),
        ),
        ApplyDiaryUsecase(
          IntakeRepository(IntakeDataSource(FakeHiveDBProvider())),
          CustomMealDataSource(FakeHiveDBProvider()),
          RecipeRepository(RecipeDataSource(FakeHiveDBProvider())),
          AddTrackedDayUsecase(
            TrackedDayRepository(TrackedDayDataSource(FakeHiveDBProvider())),
          ),
          GetKcalGoalUsecase(
            UserRepository(UserDataSource(FakeHiveDBProvider())),
            ConfigRepository(ConfigDataSource(FakeHiveDBProvider())),
            UserActivityRepository(
              UserActivityDataSource(FakeHiveDBProvider()),
            ),
          ),
          GetMacroGoalUsecase(
            ConfigRepository(ConfigDataSource(FakeHiveDBProvider())),
          ),
          DiarySyncStore(FakeHiveDBProvider()),
        ),
        DiarySyncStore(FakeHiveDBProvider()),
      );

  @override
  Future<LibrarySyncResult> run() async {
    runCount++;
    tokensAtRun.add(await creds.readToken());
    final gate = this.gate;
    if (gate != null) await gate.future;
    final error = errorToThrow;
    if (error != null) throw error;
    return result;
  }
}

/// Records the stored token at backup-run time, like the sync fake.
class _FakeBackupUsecase extends BackupLibraryUsecase {
  final LibrarySyncCredentials creds;
  final tokensAtRun = <String?>[];
  Object? errorToThrow;

  _FakeBackupUsecase(this.creds)
    : super(
        LibrarySyncClient(
          client: MockClient((_) async => http.Response('{}', 404)),
        ),
        creds,
        IntakeRepository(IntakeDataSource(FakeHiveDBProvider())),
        UserActivityRepository(UserActivityDataSource(FakeHiveDBProvider())),
        TrackedDayRepository(TrackedDayDataSource(FakeHiveDBProvider())),
        WeightLogRepository(WeightLogDataSource(FakeHiveDBProvider())),
        FavouriteMealRepository(
          FavouriteMealDataSource(FakeHiveDBProvider()),
          CustomMealDataSource(FakeHiveDBProvider()),
          RecipeDataSource(FakeHiveDBProvider()),
        ),
        ConfigRepository(ConfigDataSource(FakeHiveDBProvider())),
      );

  @override
  Future<String> run() async {
    tokensAtRun.add(await creds.readToken());
    final error = errorToThrow;
    if (error != null) throw error;
    return 'journal-backup-1.json';
  }
}

Future<ServerSyncState> _nextState(
  ServerSyncBloc bloc,
  bool Function(ServerSyncState) matches,
) => bloc.stream.firstWhere(matches).timeout(const Duration(seconds: 5));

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ServerSyncBloc', () {
    late _MemoryStorage storage;
    late LibrarySyncCredentials credentials;
    late _FakeSyncUsecase fake;
    late _FakeBackupUsecase fakeBackup;
    late ServerSyncBloc bloc;

    setUp(() {
      storage = _MemoryStorage();
      credentials = LibrarySyncCredentials(storage);
      fake = _FakeSyncUsecase(credentials);
      fakeBackup = _FakeBackupUsecase(credentials);
      bloc = ServerSyncBloc(fake, fakeBackup, credentials);
    });

    tearDown(() async => bloc.close());

    test(
      'save stores endpoint and token; a blank token keeps the saved one',
      () async {
        await credentials.writeToken('old-token');

        bloc.add(
          const ServerSyncSaveRequested(
            endpoint: 'https://sync.example.test:8449/',
            token: 'new-token',
          ),
        );
        final saved = await _nextState(
          bloc,
          (s) => s is ServerSyncLoaded && s.justSaved,
        );
        // The trailing slash is normalized away on store.
        expect(
          (saved as ServerSyncLoaded).info.endpoint,
          'https://sync.example.test:8449',
        );
        expect(await credentials.readToken(), 'new-token');

        bloc.add(
          const ServerSyncSaveRequested(
            endpoint: 'https://other.example.test',
            token: '   ',
          ),
        );
        await _nextState(
          bloc,
          (s) =>
              s is ServerSyncLoaded &&
              s.info.endpoint == 'https://other.example.test',
        );
        expect(
          await credentials.readToken(),
          'new-token',
          reason: 'a blank token field means keep the saved token',
        );
      },
    );

    test(
      'save shows loading while writing and drops a concurrent update now',
      () async {
        await credentials.writeEndpoint('https://old.example.test');
        await credentials.writeToken('old-token');
        final gate = Completer<void>();
        storage.writeGate = gate;
        final states = <ServerSyncState>[];
        final subscription = bloc.stream.listen(states.add);

        bloc.add(
          const ServerSyncSaveRequested(
            endpoint: 'https://sync.example.test',
            token: 'new-token',
          ),
        );
        await _nextState(bloc, (s) => s is ServerSyncLoading);

        // The dialog disables Save/Update now/Backup in Loading; an event
        // still arriving in this window is dropped rather than running
        // with a cleared token field.
        bloc.add(
          const ServerSyncNowRequested(
            endpoint: 'https://sync.example.test',
            token: '',
          ),
        );
        await pumpEventQueue();
        expect(fake.runCount, 0);

        gate.complete();
        await _nextState(bloc, (s) => s is ServerSyncLoaded && s.justSaved);
        await pumpEventQueue();
        expect(fake.runCount, 0);
        expect(await credentials.readToken(), 'new-token');
        expect(states.whereType<ServerSyncLoading>(), hasLength(1));
        await subscription.cancel();
      },
    );

    test('update now saves the typed token before running the sync', () async {
      await credentials.writeToken('old-token');

      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 'typed-token',
        ),
      );
      final state = await _nextState(bloc, (s) => s is ServerSyncSuccess);

      expect(fake.tokensAtRun, ['typed-token']);
      expect((state as ServerSyncSuccess).result.createdMeals, 1);
      expect(await credentials.readToken(), 'typed-token');
    });

    test('update now with a blank token runs with the stored token', () async {
      await credentials.writeToken('old-token');

      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: '',
        ),
      );
      await _nextState(bloc, (s) => s is ServerSyncSuccess);

      expect(fake.tokensAtRun, ['old-token']);
    });

    test(
      'backup uploads with the stored token and surfaces the stored name',
      () async {
        await credentials.writeToken('backup-token');

        bloc.add(const ServerSyncBackupRequested());
        final state = await _nextState(
          bloc,
          (s) => s is ServerSyncBackupSuccess,
        );

        expect(
          (state as ServerSyncBackupSuccess).storedName,
          'journal-backup-1.json',
        );
        expect(fakeBackup.tokensAtRun, ['backup-token']);
        expect(state.toString(), isNot(contains('backup-token')));
      },
    );

    test(
      'a failure surfaces type, host and status — never the token',
      () async {
        fake.errorToThrow = const LibrarySyncFailure(
          LibrarySyncFailureType.unauthorized,
          host: 'sync.example.test',
          statusCode: 401,
        );

        bloc.add(
          const ServerSyncNowRequested(
            endpoint: 'https://sync.example.test:8449',
            token: 'typed-token',
          ),
        );
        final state = await _nextState(
          bloc,
          (s) => s is ServerSyncFailureState,
        );
        final failure = state as ServerSyncFailureState;

        expect(failure.type, LibrarySyncFailureType.unauthorized);
        expect(failure.host, 'sync.example.test');
        expect(failure.statusCode, 401);
        expect(state.toString(), isNot(contains('typed-token')));
        expect(fake.tokensAtRun, ['typed-token']);
      },
    );
    test('two rapid Now events run only one sync', () async {
      final gate = Completer<void>();
      fake.gate = gate;
      final states = <ServerSyncState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 'first-token',
        ),
      );
      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 'second-token',
        ),
      );
      await pumpEventQueue();
      expect(fake.runCount, 1);
      expect(states.whereType<ServerSyncSuccess>(), isEmpty);

      final successFuture = _nextState(bloc, (s) => s is ServerSyncSuccess);
      gate.complete();
      await successFuture;
      await pumpEventQueue();

      expect(fake.runCount, 1);
      expect(states.whereType<ServerSyncSuccess>(), hasLength(1));
      expect(await credentials.readToken(), 'first-token');
      await sub.cancel();
    });

    test('a Save arriving while a sync is loading is dropped', () async {
      await credentials.writeToken('old-token');
      final gate = Completer<void>();
      fake.gate = gate;
      final loading = _nextState(bloc, (s) => s is ServerSyncLoading);

      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 'sync-token',
        ),
      );
      await loading;
      bloc.add(
        const ServerSyncSaveRequested(
          endpoint: 'https://other.example.test',
          token: 'saved-token',
        ),
      );
      await pumpEventQueue();
      expect(await credentials.readToken(), 'sync-token');

      final successFuture = _nextState(bloc, (s) => s is ServerSyncSuccess);
      gate.complete();
      await successFuture;
      expect(await credentials.readToken(), 'sync-token');
      expect(
        await credentials.readEndpoint(),
        'https://sync.example.test:8449',
      );
    });

    test('refresh callback fires on a diary-only change', () async {
      var calls = 0;
      final cbBloc = ServerSyncBloc(
        fake,
        fakeBackup,
        credentials,
        onDataChanged: () => calls++,
      );
      fake.result = const LibrarySyncResult(
        createdMeals: 0,
        updatedMeals: 0,
        createdRecipes: 0,
        updatedRecipes: 0,
        skippedRows: 0,
        diaryApplied: 1,
        libraryVersion: 'v1',
      );

      cbBloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 't',
        ),
      );
      await _nextState(cbBloc, (s) => s is ServerSyncSuccess);
      expect(calls, 1);
      await cbBloc.close();
    });

    test('refresh callback fires on a library-only change', () async {
      var calls = 0;
      final cbBloc = ServerSyncBloc(
        fake,
        fakeBackup,
        credentials,
        onDataChanged: () => calls++,
      );
      fake.result = const LibrarySyncResult(
        createdMeals: 1,
        updatedMeals: 0,
        createdRecipes: 0,
        updatedRecipes: 0,
        skippedRows: 0,
        libraryVersion: 'v1',
      );

      cbBloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 't',
        ),
      );
      await _nextState(cbBloc, (s) => s is ServerSyncSuccess);
      expect(calls, 1);
      await cbBloc.close();
    });

    test(
      'refresh callback does not fire when up to date or all zero',
      () async {
        var calls = 0;
        final cbBloc = ServerSyncBloc(
          fake,
          fakeBackup,
          credentials,
          onDataChanged: () => calls++,
        );
        fake.result = const LibrarySyncResult(
          createdMeals: 1,
          updatedMeals: 1,
          createdRecipes: 1,
          updatedRecipes: 1,
          skippedRows: 3,
          libraryVersion: 'v1',
          upToDate: true,
        );
        cbBloc.add(
          const ServerSyncNowRequested(
            endpoint: 'https://sync.example.test:8449',
            token: 't',
          ),
        );
        await _nextState(cbBloc, (s) => s is ServerSyncSuccess);
        expect(calls, 0);

        fake.result = const LibrarySyncResult(
          createdMeals: 0,
          updatedMeals: 0,
          createdRecipes: 0,
          updatedRecipes: 0,
          skippedRows: 0,
          libraryVersion: 'v2',
        );
        cbBloc.add(
          const ServerSyncNowRequested(
            endpoint: 'https://sync.example.test:8449',
            token: 't',
          ),
        );
        await _nextState(
          cbBloc,
          (s) => s is ServerSyncSuccess && s.result.libraryVersion == 'v2',
        );
        expect(calls, 0);
        await cbBloc.close();
      },
    );

    test('a throwing refresh callback does not fail the sync', () async {
      final cbBloc = ServerSyncBloc(
        fake,
        fakeBackup,
        credentials,
        onDataChanged: () => throw StateError('refresh exploded'),
      );
      cbBloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 't',
        ),
      );
      final state = await _nextState(cbBloc, (s) => s is ServerSyncSuccess);
      expect(state, isA<ServerSyncSuccess>());
      await cbBloc.close();
    });

    test(
      'quick update runs with the stored credentials and notifies on changes',
      () async {
        await credentials.writeEndpoint('https://sync.example.test:8449');
        await credentials.writeToken('stored-token');
        var calls = 0;
        final cbBloc = ServerSyncBloc(
          fake,
          fakeBackup,
          credentials,
          onDataChanged: () => calls++,
        );

        cbBloc.add(const ServerSyncQuickUpdateRequested());
        final state = await _nextState(cbBloc, (s) => s is ServerSyncSuccess);

        expect(fake.runCount, 1);
        expect(fake.tokensAtRun, ['stored-token']);
        expect(calls, 1);
        expect(state.toString(), isNot(contains('stored-token')));
        await cbBloc.close();
      },
    );

    test('quick update up to date does not notify data changed', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      fake.result = const LibrarySyncResult(
        createdMeals: 1,
        updatedMeals: 1,
        createdRecipes: 0,
        updatedRecipes: 0,
        skippedRows: 0,
        libraryVersion: 'v1',
        upToDate: true,
      );
      var calls = 0;
      final cbBloc = ServerSyncBloc(
        fake,
        fakeBackup,
        credentials,
        onDataChanged: () => calls++,
      );

      cbBloc.add(const ServerSyncQuickUpdateRequested());
      final state = await _nextState(cbBloc, (s) => s is ServerSyncSuccess);

      expect((state as ServerSyncSuccess).result.upToDate, isTrue);
      expect(fake.runCount, 1);
      expect(calls, 0);
      await cbBloc.close();
    });

    test(
      'quick update without endpoint or token fails notConfigured without running',
      () async {
        final noEndpoint = _nextState(bloc, (s) => s is ServerSyncFailureState);
        bloc.add(const ServerSyncQuickUpdateRequested());
        final first = (await noEndpoint) as ServerSyncFailureState;
        expect(first.type, LibrarySyncFailureType.notConfigured);
        expect(first.host, isNull);
        expect(fake.runCount, 0);

        await credentials.writeEndpoint('https://sync.example.test:8449');
        final noToken = _nextState(
          bloc,
          (s) =>
              s is ServerSyncFailureState &&
              s.info.endpoint == 'https://sync.example.test:8449',
        );
        bloc.add(const ServerSyncQuickUpdateRequested());
        final second = (await noToken) as ServerSyncFailureState;
        expect(second.type, LibrarySyncFailureType.notConfigured);
        expect(second.host, 'sync.example.test');
        expect(fake.runCount, 0);

        // A repeat tap with the same incomplete configuration still
        // produces a Failure state (via Loading), so the chip can reopen
        // the setup dialog after the user dismisses it.
        final repeat = _nextState(bloc, (s) => s is ServerSyncFailureState);
        bloc.add(const ServerSyncQuickUpdateRequested());
        final third = (await repeat) as ServerSyncFailureState;
        expect(third.type, LibrarySyncFailureType.notConfigured);
        expect(third.host, 'sync.example.test');
        expect(fake.runCount, 0);
      },
    );

    test('quick update maps a LibrarySyncFailure failure', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      fake.errorToThrow = const LibrarySyncFailure(
        LibrarySyncFailureType.unreachable,
        host: 'sync.example.test',
      );

      bloc.add(const ServerSyncQuickUpdateRequested());
      final state =
          await _nextState(bloc, (s) => s is ServerSyncFailureState)
              as ServerSyncFailureState;

      expect(state.type, LibrarySyncFailureType.unreachable);
      expect(state.host, 'sync.example.test');
      expect(state.statusCode, isNull);
      expect(fake.runCount, 1);
      expect(state.toString(), isNot(contains('stored-token')));
    });

    test('quick update maps an unexpected error to serverError', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      fake.errorToThrow = StateError('unexpected');

      bloc.add(const ServerSyncQuickUpdateRequested());
      final state =
          await _nextState(bloc, (s) => s is ServerSyncFailureState)
              as ServerSyncFailureState;

      expect(state.type, LibrarySyncFailureType.serverError);
      expect(state.host, isNull);
      expect(state.statusCode, isNull);
      expect(fake.runCount, 1);
    });

    test('a quick update arriving while Now is in flight is dropped', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      final gate = Completer<void>();
      fake.gate = gate;
      final loading = _nextState(bloc, (s) => s is ServerSyncLoading);

      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 'now-token',
        ),
      );
      await loading;

      bloc.add(const ServerSyncQuickUpdateRequested());
      await pumpEventQueue();
      expect(fake.runCount, 1);

      final successFuture = _nextState(bloc, (s) => s is ServerSyncSuccess);
      gate.complete();
      await successFuture;
      await pumpEventQueue();

      expect(fake.runCount, 1);
      expect(fake.tokensAtRun, ['now-token']);
    });

    test(
      'a quick update storage read failure surfaces storageError, not setup',
      () async {
        storage.failReads = true;
        bloc.add(const ServerSyncQuickUpdateRequested());
        final state =
            await _nextState(bloc, (s) => s is ServerSyncFailureState)
                as ServerSyncFailureState;
        expect(state.type, LibrarySyncFailureType.storageError);
        expect(state.type, isNot(LibrarySyncFailureType.notConfigured));
        expect(fake.runCount, 0);
      },
    );

    test('a sync-phase storage exception surfaces storageError', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      fake.errorToThrow = const LibrarySyncStorageException();

      bloc.add(const ServerSyncQuickUpdateRequested());
      final state =
          await _nextState(bloc, (s) => s is ServerSyncFailureState)
              as ServerSyncFailureState;
      expect(state.type, LibrarySyncFailureType.storageError);
    });

    test('a backup storage exception surfaces storageError', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      fakeBackup.errorToThrow = const LibrarySyncStorageException();

      bloc.add(const ServerSyncBackupRequested());
      final state =
          await _nextState(bloc, (s) => s is ServerSyncFailureState)
              as ServerSyncFailureState;
      expect(state.type, LibrarySyncFailureType.storageError);
    });

    test(
      'a storage write failure surfaces storageError and stays usable',
      () async {
        storage.failWrites = true;
        bloc.add(
          const ServerSyncSaveRequested(
            endpoint: 'https://sync.example.test:8449',
            token: 'new-token',
          ),
        );
        final failed =
            await _nextState(bloc, (s) => s is ServerSyncFailureState)
                as ServerSyncFailureState;
        expect(failed.type, LibrarySyncFailureType.storageError);
        expect(bloc.state, isA<ServerSyncFailureState>());

        storage.failWrites = false;
        bloc.add(
          const ServerSyncSaveRequested(
            endpoint: 'https://sync.example.test:8449',
            token: 'new-token',
          ),
        );
        final saved =
            await _nextState(bloc, (s) => s is ServerSyncLoaded && s.justSaved)
                as ServerSyncLoaded;
        expect(saved.info.endpoint, 'https://sync.example.test:8449');
        expect(await credentials.readToken(), 'new-token');
      },
    );

    test('a load arriving while a sync is loading is ignored', () async {
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('stored-token');
      final gate = Completer<void>();
      fake.gate = gate;
      final loading = _nextState(bloc, (s) => s is ServerSyncLoading);

      bloc.add(
        const ServerSyncNowRequested(
          endpoint: 'https://sync.example.test:8449',
          token: 'now-token',
        ),
      );
      await loading;
      bloc.add(const ServerSyncLoadRequested());
      await pumpEventQueue();
      expect(bloc.state, isA<ServerSyncLoading>());

      final successFuture = _nextState(bloc, (s) => s is ServerSyncSuccess);
      gate.complete();
      await successFuture;
      await pumpEventQueue();
      expect(fake.runCount, 1);
      expect(bloc.state, isA<ServerSyncSuccess>());
    });

    test(
      'a save started before a profile reset lands before the clear, not after',
      () async {
        final gate = Completer<void>();
        storage.writeGate = gate;
        final entered = Completer<void>();
        storage.writeEntered = entered;
        final loaded = _nextState(bloc, (s) => s is ServerSyncLoaded);

        bloc.add(
          const ServerSyncSaveRequested(
            endpoint: 'https://pre-reset.example.test:8449',
            token: 'pre-reset-token',
          ),
        );
        await entered.future;

        // The save is blocked inside the secure-storage write while
        // holding the tracked-day lock. A reset waits for that lock and
        // then clears whatever the save wrote.
        final reset = withProfileSwitchLock(() async {
          await credentials.clearAll();
        });
        await pumpEventQueue();
        gate.complete();
        await reset;
        final state = await loaded as ServerSyncLoaded;

        expect(state.justSaved, isTrue);
        expect(await credentials.readEndpoint(), '');
        expect(await credentials.readToken(), isNull);
        expect(storage.store, isEmpty);
      },
    );

    test(
      'a reset in progress skips a queued Now save and does not start a sync',
      () async {
        Hive.init('.');
        registerHiveAdaptersOnce();
        final tag = DateTime.now().microsecondsSinceEpoch;
        final provider = FakeHiveDBProvider(
          configBox: await Hive.openBox<ConfigDBO>(
            'sync_bloc_reset_config_$tag',
          ),
          intakeBox: await Hive.openBox<IntakeDBO>(
            'sync_bloc_reset_intake_$tag',
          ),
          userActivityBox: await Hive.openBox<UserActivityDBO>(
            'sync_bloc_reset_activity_$tag',
          ),
          userBox: await Hive.openBox<UserDBO>('sync_bloc_reset_user_$tag'),
          trackedDayBox: await Hive.openBox<TrackedDayDBO>(
            'sync_bloc_reset_tracked_$tag',
          ),
          weightLogBox: await Hive.openBox<WeightLogDBO>(
            'sync_bloc_reset_weight_$tag',
          ),
          waterIntakeBox: await Hive.openBox<WaterIntakeDBO>(
            'sync_bloc_reset_water_$tag',
          ),
          fastingBox: await Hive.openBox<FastingSessionDBO>(
            'sync_bloc_reset_fasting_$tag',
          ),
          favouriteMealBox: await Hive.openBox<FavouriteMealDBO>(
            'sync_bloc_reset_favourite_$tag',
          ),
          diarySyncBox: await Hive.openBox<String>(
            'sync_bloc_reset_diary_$tag',
          ),
        );
        try {
          await credentials.writeEndpoint('https://old.example.test:8449');
          await credentials.writeToken('old-token');
          final deleteGate = Completer<void>();
          final deleteEntered = Completer<void>();
          storage.deleteGate = deleteGate;
          storage.deleteEntered = deleteEntered;
          final reset = DeleteAllUserDataUsecase(
            provider,
            DailyReminderScheduler(
              ConfigRepository(ConfigDataSource(provider)),
              _SilentNotificationService(),
            ),
            AiCredentialStorage(_MemoryStorage()),
            credentials,
            calorieWidgetStore: _NoopCalorieWidgetStore(),
          );

          final resetFuture = reset.deleteAll();
          await deleteEntered.future;
          final terminal = _nextState(
            bloc,
            (s) =>
                s is ServerSyncLoaded ||
                s is ServerSyncSuccess ||
                s is ServerSyncFailureState,
          );
          bloc.add(
            const ServerSyncNowRequested(
              endpoint: 'https://pre-reset.example.test:8449',
              token: 'pre-reset-token',
            ),
          );
          await pumpEventQueue();
          deleteGate.complete();
          await resetFuture;
          final state = await terminal;
          await pumpEventQueue();

          expect(state, isA<ServerSyncLoaded>());
          expect((state as ServerSyncLoaded).justSaved, isFalse);
          expect(state.info.endpoint, '');
          expect(state.info.hasToken, isFalse);
          expect(fake.runCount, 0);
          expect(storage.store, isEmpty);
          expect(await credentials.readToken(), isNull);
        } finally {
          await Hive.deleteFromDisk();
        }
      },
    );
  });

  group('LibrarySyncCredentials endpoint', () {
    test('empty until entered; plaintext remote addresses refused', () async {
      final credentials = LibrarySyncCredentials(_MemoryStorage());

      expect(await credentials.readEndpoint(), '');

      await credentials.writeEndpoint('http://100.64.0.5:8449');
      expect(
        await credentials.readEndpoint(),
        '',
        reason: 'a refused address is not stored',
      );

      await credentials.writeEndpoint('https://sync.example.test:8449/');
      expect(
        await credentials.readEndpoint(),
        'https://sync.example.test:8449',
      );

      await credentials.writeEndpoint('http://127.0.0.1:8080');
      expect(await credentials.readEndpoint(), 'http://127.0.0.1:8080');
    });

    test('clearAll removes every stored server-sync value', () async {
      final storage = _MemoryStorage();
      final credentials = LibrarySyncCredentials(storage);
      await credentials.writeEndpoint('https://sync.example.test:8449');
      await credentials.writeToken('secret-token');
      await credentials.writeVersion('v1');
      await credentials.writeSyncedAt(DateTime(2026, 1, 1));
      storage.store['LibrarySyncDiaryVersionTag'] = 'legacy-version';

      await credentials.clearAll();

      expect(await credentials.readEndpoint(), '');
      expect(await credentials.readToken(), isNull);
      expect(await credentials.readVersion(), isNull);
      expect(await credentials.readSyncedAt(), isNull);
      expect(storage.store, isEmpty);
    });
  });
}
