import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opennutritracker/core/data/data_source/config_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_activity_template_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/favourite_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/intake_data_source.dart';
import 'package:opennutritracker/core/data/data_source/tracked_day_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_data_source.dart';
import 'package:opennutritracker/core/data/data_source/weight_log_data_source.dart';
import 'package:opennutritracker/core/data/data_source/recipe_data_source.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/custom_activity_template_repository.dart';
import 'package:opennutritracker/core/data/repository/favourite_meal_repository.dart';
import 'package:opennutritracker/core/data/repository/intake_repository.dart';
import 'package:opennutritracker/core/data/repository/recipe_repository.dart';
import 'package:opennutritracker/core/data/repository/tracked_day_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/weight_log_repository.dart';
import 'package:opennutritracker/core/domain/usecase/compute_recipe_nutrition_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/save_recipe_usecase.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/features/settings/domain/library_sync_result.dart';
import 'package:opennutritracker/features/settings/domain/usecase/backup_library_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/sync_library_usecase.dart';
import 'package:opennutritracker/features/settings/presentation/bloc/server_sync_bloc.dart';

import '../helpers/fake_hive_db_provider.dart';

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

/// A sync use case that records which token was stored at the moment
/// [run] executed — the observable difference between "save, then
/// sync" and "sync with whatever was there before". The Hive-backed
/// collaborators are inert constructions: [run] is overridden and
/// never touches them.
class _FakeSyncUsecase extends SyncLibraryUsecase {
  final LibrarySyncCredentials creds;
  final tokensAtRun = <String?>[];
  Object? errorToThrow;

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
      );

  @override
  Future<LibrarySyncResult> run() async {
    tokensAtRun.add(await creds.readToken());
    final error = errorToThrow;
    if (error != null) throw error;
    return const LibrarySyncResult(
      createdMeals: 1,
      updatedMeals: 0,
      createdRecipes: 2,
      updatedRecipes: 0,
      skippedRows: 0,
      libraryVersion: 'abc123abc123',
    );
  }
}

/// Records the stored token at backup-run time, like the sync fake.
class _FakeBackupUsecase extends BackupLibraryUsecase {
  final LibrarySyncCredentials creds;
  final tokensAtRun = <String?>[];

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
    return 'journal-backup-1.json';
  }
}

Future<ServerSyncState> _nextState(
  ServerSyncBloc bloc,
  bool Function(ServerSyncState) matches,
) => bloc.stream.firstWhere(matches).timeout(const Duration(seconds: 5));

void main() {
  group('ServerSyncBloc', () {
    late LibrarySyncCredentials credentials;
    late _FakeSyncUsecase fake;
    late _FakeBackupUsecase fakeBackup;
    late ServerSyncBloc bloc;

    setUp(() {
      credentials = LibrarySyncCredentials(_MemoryStorage());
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
  });
}
