import 'package:logging/logging.dart';
import 'package:opennutritracker/core/data/data_source/custom_meal_data_source.dart';
import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/meal_dbo.dart';
import 'package:opennutritracker/core/data/repository/intake_repository.dart';
import 'package:opennutritracker/core/data/repository/recipe_repository.dart';
import 'package:opennutritracker/core/domain/entity/intake_entity.dart';
import 'package:opennutritracker/core/domain/entity/tracked_day_entity.dart';
import 'package:opennutritracker/core/domain/usecase/add_tracked_day_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_kcal_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_macro_goal_usecase.dart';
import 'package:opennutritracker/core/utils/tracked_day_lock.dart';
import 'package:opennutritracker/features/settings/domain/diary_sync_store.dart';

/// Outcome of applying server diary entries to the active profile.
class ApplyDiaryResult {
  final int applied;
  final int skipped;

  const ApplyDiaryResult({required this.applied, required this.skipped});
}

/// Writes synced diary entries into the active profile.
///
/// Entries are applied under the tracked-day lock so each intake and its
/// day totals land as one unit, the same way a logged meal does. An entry
/// whose id was already applied to this profile (or was already present
/// locally) is skipped and stays skipped if the user later deletes it —
/// the applied-id record lives per profile in DiarySyncStore, so a
/// retry after a partial failure is idempotent and local deletions are
/// not undone by the next diary change.
///
/// The write is guarded by the [ProfileStamp] captured before the sync's
/// network reads: a profile switch that lands while the sync is fetching
/// makes the stamp stale, so nothing is applied. A failure after an intake
/// was inserted rolls the intake and the day's totals back before
/// rethrowing, so the next sync retries from a clean state.
class ApplyDiaryUsecase {
  static final _log = Logger('ApplyDiaryUsecase');

  final IntakeRepository _intakeRepository;
  final CustomMealDataSource _customMealDataSource;
  final RecipeRepository _recipeRepository;
  final AddTrackedDayUsecase _addTrackedDayUsecase;
  final GetKcalGoalUsecase _getKcalGoalUsecase;
  final GetMacroGoalUsecase _getMacroGoalUsecase;
  final DiarySyncStore _diaryState;

  ApplyDiaryUsecase(
    this._intakeRepository,
    this._customMealDataSource,
    this._recipeRepository,
    this._addTrackedDayUsecase,
    this._getKcalGoalUsecase,
    this._getMacroGoalUsecase,
    this._diaryState,
  );

  /// Applies [entries] to the active profile, or returns null when
  /// [startedOn] is no longer the active profile once the lock is held.
  Future<ApplyDiaryResult?> run(
    List<IntakeDBO> entries, {
    ProfileStamp? startedOn,
  }) {
    return withTrackedDayLockOnProfile(() async {
      var applied = 0;
      var skipped = 0;

      // Snapshot the resolution indexes inside the lock so a concurrent
      // library write cannot change them while entries are resolving.
      final customMealsByCode = <String, MealDBO>{};
      final customMealsByName = <String, MealDBO?>{};
      for (final meal in _customMealDataSource.getAllCustomMeals()) {
        final code = meal.code;
        if (code != null && code.isNotEmpty) {
          customMealsByCode.putIfAbsent(code, () => meal);
        }
        final name = meal.name;
        if (name != null) {
          _indexByName(customMealsByName, name, meal);
        }
      }

      final recipesById = <String, MealDBO>{};
      final recipesByName = <String, MealDBO?>{};
      for (final recipe in _recipeRepository.getAllRecipes()) {
        final meal = MealDBO.fromMealEntity(recipe.toMealEntity());
        if (recipe.id.isNotEmpty) {
          recipesById.putIfAbsent(recipe.id, () => meal);
        }
        _indexByName(recipesByName, recipe.name, meal);
      }

      for (final entry in entries) {
        if (_diaryState.isApplied(entry.id)) {
          skipped++;
          continue;
        }
        if (await _intakeRepository.getIntakeById(entry.id) != null) {
          // Present locally (an older build's import, or a retry after a
          // partial run): remember it so deleting it later is not undone
          // by the next diary sync.
          await _diaryState.markApplied(entry.id);
          skipped++;
          continue;
        }
        final meal = _resolveMeal(
          entry.meal,
          recipesById,
          recipesByName,
          customMealsByCode,
          customMealsByName,
        );
        final dbo = IntakeDBO(
          id: entry.id,
          unit: entry.unit,
          amount: entry.amount,
          type: entry.type,
          meal: meal,
          dateTime: entry.dateTime,
        );
        final intake = IntakeEntity.fromIntakeDBO(dbo);
        if (!intake.totalKcal.isFinite ||
            !intake.totalCarbsGram.isFinite ||
            !intake.totalFatsGram.isFinite ||
            !intake.totalProteinsGram.isFinite) {
          // A resolved local meal with absurd values must not push an
          // infinite total into the tracked day; skip the row instead.
          skipped++;
          continue;
        }
        // Create the day row before inserting the entry: a failure here
        // leaves nothing to undo.
        await _ensureTrackedDay(dbo.dateTime);
        final before = await _addTrackedDayUsecase.getTrackedDay(dbo.dateTime);
        var inserted = false;
        try {
          await _intakeRepository.upsertAllIntakeDBOs([dbo]);
          inserted = true;
          await _addTrackedDayUsecase.addDayCaloriesTracked(
            dbo.dateTime,
            intake.totalKcal,
          );
          await _addTrackedDayUsecase.addDayMacrosTracked(
            dbo.dateTime,
            carbsTracked: intake.totalCarbsGram,
            fatTracked: intake.totalFatsGram,
            proteinTracked: intake.totalProteinsGram,
          );
          await _diaryState.markApplied(dbo.id);
          applied++;
        } catch (_) {
          if (inserted) {
            await _rollbackEntry(dbo, before);
          }
          rethrow;
        }
      }
      return ApplyDiaryResult(applied: applied, skipped: skipped);
    }, startedOn: startedOn);
  }

  /// Indexes [meal] under [name], marking the name ambiguous when a second
  /// distinct local record carries it. Ambiguous names resolve to null so
  /// the entry falls back to its embedded snapshot.
  static void _indexByName(
    Map<String, MealDBO?> index,
    String name,
    MealDBO meal,
  ) {
    if (index.containsKey(name)) {
      index[name] = null;
    } else {
      index[name] = meal;
    }
  }

  MealDBO _resolveMeal(
    MealDBO embedded,
    Map<String, MealDBO> recipesById,
    Map<String, MealDBO?> recipesByName,
    Map<String, MealDBO> customMealsByCode,
    Map<String, MealDBO?> customMealsByName,
  ) {
    final name = embedded.name;
    final code = embedded.code;
    switch (embedded.source) {
      case MealSourceDBO.recipe:
        if (code != null && code.isNotEmpty) {
          final byId = recipesById[code];
          if (byId != null) return byId;
        }
        if (name == null) return embedded;
        return recipesByName[name] ?? embedded;
      case MealSourceDBO.custom:
        if (code != null && code.isNotEmpty) {
          final byCode = customMealsByCode[code];
          if (byCode != null) return byCode;
        }
        if (name == null) return embedded;
        return customMealsByName[name] ?? embedded;
      case MealSourceDBO.unknown:
      case MealSourceDBO.off:
      case MealSourceDBO.fdc:
        return embedded;
    }
  }

  /// Best-effort undo of a failed entry after its intake was inserted:
  /// remove the intake and restore the day row's pre-entry totals. A
  /// rollback failure is logged without hiding the original error.
  Future<void> _rollbackEntry(IntakeDBO dbo, TrackedDayEntity? before) async {
    try {
      await _intakeRepository.deleteIntake(IntakeEntity.fromIntakeDBO(dbo));
    } catch (e, stackTrace) {
      _log.warning('Rolling back a synced diary intake failed', e, stackTrace);
    }
    if (before == null) return;
    try {
      await _addTrackedDayUsecase.reconcileDayTracked(
        dbo.dateTime,
        before.caloriesTracked,
        before.carbsTracked ?? 0,
        before.fatTracked ?? 0,
        before.proteinTracked ?? 0,
      );
    } catch (e, stackTrace) {
      _log.warning(
        'Restoring tracked day after a failed diary write failed',
        e,
        stackTrace,
      );
    }
  }

  Future<void> _ensureTrackedDay(DateTime day) async {
    if (await _addTrackedDayUsecase.hasTrackedDay(day)) return;
    final totalKcalGoal = await _getKcalGoalUsecase.getKcalGoal();
    final totalCarbsGoal = await _getMacroGoalUsecase.getCarbsGoal(
      totalKcalGoal,
    );
    final totalFatGoal = await _getMacroGoalUsecase.getFatsGoal(totalKcalGoal);
    final totalProteinGoal = await _getMacroGoalUsecase.getProteinsGoal(
      totalKcalGoal,
    );
    await _addTrackedDayUsecase.addNewTrackedDayIfAbsent(
      day,
      totalKcalGoal,
      totalCarbsGoal,
      totalFatGoal,
      totalProteinGoal,
    );
  }
}
