import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opennutritracker/core/data/data_source/config_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_activity_template_data_source.dart';
import 'package:opennutritracker/core/data/data_source/custom_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/favourite_meal_data_source.dart';
import 'package:opennutritracker/core/data/data_source/intake_data_source.dart';
import 'package:opennutritracker/core/data/data_source/recipe_data_source.dart';
import 'package:opennutritracker/core/data/data_source/tracked_day_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_data_source.dart';
import 'package:opennutritracker/core/data/data_source/weight_log_data_source.dart';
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
import 'package:opennutritracker/core/utils/locator.dart';
import 'package:opennutritracker/features/home/presentation/widgets/quick_server_sync_widget.dart';
import 'package:opennutritracker/features/settings/domain/diary_sync_store.dart';
import 'package:opennutritracker/features/settings/domain/library_sync_result.dart';
import 'package:opennutritracker/features/settings/domain/usecase/apply_diary_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/backup_library_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/sync_library_usecase.dart';
import 'package:opennutritracker/features/settings/presentation/bloc/server_sync_bloc.dart';
import 'package:opennutritracker/features/settings/presentation/widgets/server_sync_dialog.dart';
import 'package:opennutritracker/generated/l10n.dart';

import '../../../../helpers/fake_hive_db_provider.dart';
import '../../../../helpers/test_l10n.dart';

/// In-memory stand-in for the platform keystore.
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

class _FakeSyncUsecase extends SyncLibraryUsecase {
  final LibrarySyncCredentials creds;
  Object? errorToThrow;
  int runCount = 0;
  Completer<void>? gate;
  LibrarySyncResult result = const LibrarySyncResult(
    createdMeals: 1,
    updatedMeals: 0,
    createdRecipes: 0,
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
    final gate = this.gate;
    if (gate != null) await gate.future;
    final error = errorToThrow;
    if (error != null) throw error;
    return result;
  }
}

class _FakeBackupUsecase extends BackupLibraryUsecase {
  final LibrarySyncCredentials creds;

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
  Future<String> run() async => 'journal-backup-1.json';
}

Widget _hostApp(Widget content, {TextScaler? textScaler}) => MaterialApp(
  localizationsDelegates: const [S.delegate],
  supportedLocales: S.supportedLocales,
  builder: textScaler == null
      ? null
      : (context, app) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: app!,
        ),
  home: QuickServerSyncHost(child: Scaffold(body: content)),
);

void main() {
  late LibrarySyncCredentials credentials;
  late _FakeSyncUsecase fake;
  late _FakeBackupUsecase fakeBackup;
  final createdBlocs = <ServerSyncBloc>[];

  // Built inside the test body (not setUp) so the blocs' streams share
  // the widget test's fake-async zone and events are processed by
  // tester.pump(). Register a factory like production: the host creates
  // the chip's bloc and ServerSyncDialog creates its own on setup.
  void install() {
    credentials = LibrarySyncCredentials(_MemoryStorage());
    fake = _FakeSyncUsecase(credentials);
    fakeBackup = _FakeBackupUsecase(credentials);
    createdBlocs.clear();
    locator.registerFactory<ServerSyncBloc>(() {
      final bloc = ServerSyncBloc(fake, fakeBackup, credentials);
      createdBlocs.add(bloc);
      return bloc;
    });
  }

  tearDown(() async {
    locator.reset();
    for (final bloc in createdBlocs) {
      if (!bloc.isClosed) await bloc.close();
    }
  });

  Future<void> pumpChip(WidgetTester tester) async {
    await tester.pumpWidget(
      _hostApp(
        const Center(
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [QuickServerSyncWidget()],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders the label and semantics identifier', (tester) async {
    install();
    await pumpChip(tester);

    expect(find.text(l10nEn.serverSyncLabel), findsOneWidget);
    expect(find.bySemanticsIdentifier('home-server-sync-chip'), findsOneWidget);
  });

  testWidgets('tap shows spinner while syncing then the up-to-date SnackBar', (
    tester,
  ) async {
    install();
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('stored-token');
    fake.result = const LibrarySyncResult(
      createdMeals: 0,
      updatedMeals: 0,
      createdRecipes: 0,
      updatedRecipes: 0,
      skippedRows: 0,
      libraryVersion: 'v1',
      upToDate: true,
    );
    final gate = Completer<void>();
    fake.gate = gate;
    await pumpChip(tester);

    await tester.tap(find.bySemanticsIdentifier('home-server-sync-chip'));
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text(l10nEn.serverSyncUpdatingLabel), findsOneWidget);

    // A second tap while loading is ignored.
    await tester.tap(
      find.bySemanticsIdentifier('home-server-sync-chip'),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(fake.runCount, 1);

    gate.complete();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text(l10nEn.serverSyncUpToDateLabel), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('diary change shows the diary SnackBar', (tester) async {
    install();
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('stored-token');
    fake.result = const LibrarySyncResult(
      createdMeals: 0,
      updatedMeals: 0,
      createdRecipes: 0,
      updatedRecipes: 0,
      skippedRows: 0,
      diaryApplied: 2,
      libraryVersion: 'v1',
    );
    await pumpChip(tester);

    await tester.tap(find.bySemanticsIdentifier('home-server-sync-chip'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text(l10nEn.serverSyncQuickDiaryLabel(2, 0)), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('non-diary change shows the concise updated SnackBar', (
    tester,
  ) async {
    install();
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('stored-token');
    await pumpChip(tester);

    await tester.tap(find.bySemanticsIdentifier('home-server-sync-chip'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text(l10nEn.serverSyncQuickUpdatedLabel), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('unreachable failure shows the localized failure SnackBar', (
    tester,
  ) async {
    install();
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('stored-token');
    fake.errorToThrow = const LibrarySyncFailure(
      LibrarySyncFailureType.unreachable,
      host: 'sync.example.test',
    );
    await pumpChip(tester);

    await tester.tap(find.bySemanticsIdentifier('home-server-sync-chip'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(
      find.text(l10nEn.serverSyncFailureUnreachableLabel('sync.example.test')),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('notConfigured failure opens ServerSyncDialog', (tester) async {
    install();
    await pumpChip(tester);

    await tester.tap(find.bySemanticsIdentifier('home-server-sync-chip'));
    await tester.pumpAndSettle();

    expect(find.byType(ServerSyncDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ServerSyncDialog),
        matching: find.text(l10nEn.serverSyncTitle),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('feedback survives the chip unmounting during a sync', (
    tester,
  ) async {
    install();
    await credentials.writeEndpoint('https://sync.example.test:8449');
    await credentials.writeToken('stored-token');
    final gate = Completer<void>();
    fake.gate = gate;

    var showChip = true;
    late StateSetter setHarnessState;
    await tester.pumpWidget(
      _hostApp(
        StatefulBuilder(
          builder: (context, setState) {
            setHarnessState = setState;
            return showChip
                ? const Center(child: Wrap(children: [QuickServerSyncWidget()]))
                : const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsIdentifier('home-server-sync-chip'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // HomePage swaps its loaded subtree for a spinner on HomeLoadingState
    // (including the reload triggered by this sync's own success), which
    // unmounts the chip while the sync is still running.
    setHarnessState(() => showChip = false);
    await tester.pump();
    expect(find.byType(QuickServerSyncWidget), findsNothing);

    gate.complete();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text(l10nEn.serverSyncQuickUpdatedLabel), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('long label at 320px and text scale 2.0 does not overflow', (
    tester,
  ) async {
    install();
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _hostApp(
        const Padding(
          padding: EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.topLeft,
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [QuickServerSyncWidget()],
            ),
          ),
        ),
        textScaler: const TextScaler.linear(2.0),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(l10nEn.serverSyncLabel), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
