import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:opennutritracker/core/data/data_source/custom_meal_data_source.dart';
import 'package:opennutritracker/core/data/dbo/meal_dbo.dart';
import 'package:opennutritracker/core/data/repository/custom_activity_template_repository.dart';
import 'package:opennutritracker/core/data/repository/favourite_meal_repository.dart';
import 'package:opennutritracker/core/data/repository/recipe_repository.dart';
import 'package:opennutritracker/core/domain/entity/custom_activity_template_entity.dart';
import 'package:opennutritracker/core/domain/entity/recipe_entity.dart';
import 'package:opennutritracker/core/domain/usecase/save_recipe_usecase.dart';
import 'package:opennutritracker/core/utils/csv_meal_importer.dart';
import 'package:opennutritracker/core/utils/csv_row_parser.dart';
import 'package:opennutritracker/core/utils/csv_recipe_importer.dart';
import 'package:opennutritracker/core/utils/id_generator.dart';
import 'package:opennutritracker/core/utils/library_diary_parser.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/core/utils/tracked_day_lock.dart';
import 'package:opennutritracker/core/utils/user_image_storage.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_nutriments_entity.dart';
import 'package:opennutritracker/features/settings/domain/diary_sync_store.dart';
import 'package:opennutritracker/features/settings/domain/library_sync_result.dart';
import 'package:opennutritracker/features/settings/domain/usecase/apply_diary_usecase.dart';
import 'package:synchronized/synchronized.dart';

/// Writes verified photo bytes to [relativePath] under [kind]'s images
/// directory. Injectable so tests can record writes in memory instead of
/// touching the documents directory.
typedef LibraryPhotoWriter =
    Future<void> Function(
      UserImageKind kind,
      String relativePath,
      Uint8List bytes,
    );

/// How one manifest photo ended: linked, deliberately skipped for a
/// permanent reason (unusable path, no matching record), or skipped
/// because its bytes failed the manifest's integrity check — the last
/// one blocks storing the library version so a later sync retries it.
enum _PhotoOutcome { applied, skipped, integritySkipped }

/// Updates the local meal and recipe library from the user's server.
///
/// The flow is fetch-then-commit, in that order on purpose:
///
/// 1. Fetch the manifest. When its library version already matches the
///    stored one the sync is done — nothing is downloaded. (The server
///    computes that version over the CSVs and the photos alike; this
///    side only ever compares it.)
/// 2. Download both CSVs. [LibrarySyncClient.fetchCsv] verifies each
///    against the manifest's sha256 before returning any content, so a
///    checksum mismatch writes nothing.
/// 3. Parse both files completely. A header error in either aborts the
///    sync before a single row is written; ordinary row errors are
///    counted as skipped and the valid rows still land.
/// 4. Write meals, then recipes, then photos, activity templates and
///    favourites, then any optional server diary entries, and only then
///    the new library version and sync time. The version is written last:
///    a sync interrupted mid-write leaves the old version stored, so the
///    next attempt re-runs the whole (idempotent) merge instead of
///    believing it is current.
///
/// Photos are per-record and fail soft where a CSV cannot: a photo with
/// no matching local record, an unusable path (see [validatedPhotoPath])
/// or a failed integrity check is skipped and counted, and the rest of
/// the sync stands. A photo that cannot be downloaded at all (transport
/// or HTTP failure) or cannot be written/linked aborts the sync before
/// the version is stored and is reported as an error — meals and
/// recipes already written are not rolled back, and the next sync
/// re-applies the same photos to the same paths.
///
/// Phase 1 boundary, deliberate: entries deleted on the server are NOT
/// deleted on this device. The sync only ever adds and updates; a
/// user-curated local entry that shares a name with the library is
/// treated as that library entry's local copy and updated in place.
class SyncLibraryUsecase {
  static final _log = Logger('SyncLibraryUsecase');

  /// Serializes [run] across every caller that shares this instance, so
  /// two concurrent syncs cannot race the version/diary markers or write
  /// the same rows twice.
  final _lock = Lock();

  final LibrarySyncClient _client;
  final LibrarySyncCredentials _credentials;
  final CustomMealDataSource _customMealDataSource;
  final RecipeRepository _recipeRepository;
  final SaveRecipeUseCase _saveRecipeUseCase;
  final CustomActivityTemplateRepository _templateRepository;
  final FavouriteMealRepository _favouriteRepository;
  final ApplyDiaryUsecase _applyDiaryUsecase;
  final DiarySyncStore _diaryState;
  final LibraryPhotoWriter _photoWriter;

  SyncLibraryUsecase(
    this._client,
    this._credentials,
    this._customMealDataSource,
    this._recipeRepository,
    this._saveRecipeUseCase,
    this._templateRepository,
    this._favouriteRepository,
    this._applyDiaryUsecase,
    this._diaryState, {
    LibraryPhotoWriter? photoWriter,
  }) : _photoWriter = photoWriter ?? _writePhotoBytes;

  /// The default photo write: the bytes the manifest verified, verbatim,
  /// at the slug the manifest named. `UserImageStorage.importFrom` is
  /// deliberately not used — it re-encodes to WebP and derives the
  /// filename from an owner id, and either would break the manifest's
  /// path/sha256 contract. Only the directory creation and the
  /// documents-relative resolution come from the storage helper.
  static Future<void> _writePhotoBytes(
    UserImageKind kind,
    String relativePath,
    Uint8List bytes,
  ) async {
    await UserImageStorage.ensureDirectory(kind);
    final absolute = await UserImageStorage.absolutePath(relativePath);
    await File(absolute).writeAsBytes(bytes, flush: true);
  }

  /// [path] if a manifest may store a photo of [kind] there, else null.
  ///
  /// Defence in depth against a hostile or broken manifest, checked
  /// before the path reaches disk or either data source:
  ///
  /// - the directory must match the kind (`recipe_images/` for a recipe,
  ///   `meal_images/` for a meal) and be one of the storage helper's own
  ///   known directories (`UserImageStorage.sanitizeRelative`);
  /// - exactly one file segment after it — no second `/`, no `..`, no
  ///   backslash, no leading dot, no whitespace or URL metacharacters;
  /// - an image extension from the allowlist (`.webp`, `.jpg`, `.jpeg`,
  ///   `.png`), so a manifest cannot park an arbitrary file type in the
  ///   images directory.
  static String? validatedPhotoPath(String kind, String path) {
    final expectedDir = switch (kind) {
      'recipe' => 'recipe_images',
      'meal' => 'meal_images',
      _ => null,
    };
    if (expectedDir == null) return null;
    if (UserImageStorage.sanitizeRelative(path) != path) return null;
    final parts = path.split('/');
    if (parts.length != 2 || parts[0] != expectedDir) return null;
    final file = parts[1];
    if (file.isEmpty || file.startsWith('.')) return null;
    if (file.contains('..') || file.contains('\\')) return null;
    if (RegExp(r'[\s%?#]').hasMatch(file)) return null;
    final dot = file.lastIndexOf('.');
    if (dot <= 0) return null;
    const allowedExtensions = {'webp', 'jpg', 'jpeg', 'png'};
    if (!allowedExtensions.contains(file.substring(dot + 1).toLowerCase())) {
      return null;
    }
    return path;
  }

  /// Runs one sync against the stored endpoint and token.
  ///
  /// Throws [LibrarySyncFailure] for every expected way this can fail.
  /// On a throw from the manifest/CSV phase nothing has been written; on
  /// a throw from the photo phase the CSV writes stand but the stored
  /// library version has not advanced, so a retry is a no-op merge.
  ///
  /// Concurrent calls are serialized on this instance: a call arriving
  /// while a sync is in flight waits for it to finish, then observes the
  /// stored version/diary marker and short-circuits as up to date.
  Future<LibrarySyncResult> run() => _lock.synchronized(_run);

  Future<LibrarySyncResult> _run() async {
    try {
      return await _runInner();
    } on LibrarySyncStorageException {
      throw const LibrarySyncFailure(LibrarySyncFailureType.storageError);
    }
  }

  Future<LibrarySyncResult> _runInner() async {
    // Captured inside the serialized body, before any await, so a profile
    // switch that lands while the manifest/CSVs are downloading makes the
    // guarded writes stale, and a queued call captures its own current
    // stamp instead of the one from when it was waiting.
    final startedOn = ProfileStamp.now();
    final endpoint = await _credentials.readEndpoint();
    final token = await _credentials.readToken();
    final host = LibrarySyncCredentials.hostOf(endpoint);
    if (token == null) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.notConfigured,
        host: host,
      );
    }

    final manifest = await _client.fetchManifest(
      endpoint: endpoint,
      token: token,
    );

    final storedVersion = await _credentials.readVersion();
    // The diary marker is per profile and lives in the active profile's
    // encrypted box; read it under the tracked-day lock so a profile
    // switch cannot hand us a half-open box or another profile's marker.
    // A switch that already happened makes startedOn stale and leaves
    // the marker unstored, so the next sync retries.
    final diaryMarker = await withTrackedDayLockOnProfile<({String? version})>(
      () async => (version: _diaryState.readVersion()),
      startedOn: startedOn,
    );
    final storedDiaryVersion = diaryMarker?.version;
    if (storedVersion != null &&
        storedVersion == manifest.libraryVersion &&
        storedDiaryVersion == manifest.libraryVersion) {
      return LibrarySyncResult(
        createdMeals: 0,
        updatedMeals: 0,
        createdRecipes: 0,
        updatedRecipes: 0,
        skippedRows: 0,
        libraryVersion: manifest.libraryVersion,
        upToDate: true,
      );
    }

    // Download (and checksum-verify) both files before parsing, and
    // parse both before writing anything, so a failure anywhere above
    // the write loop leaves the device exactly as it was.
    final mealsCsv = await _client.fetchCsv(
      endpoint: endpoint,
      token: token,
      file: manifest.mealsFile!,
    );
    final recipesCsv = await _client.fetchCsv(
      endpoint: endpoint,
      token: token,
      file: manifest.recipesFile!,
    );
    final diaryFile = manifest.diaryFile;
    final diaryJson = diaryFile == null
        ? null
        : await _client.fetchJsonFile(
            endpoint: endpoint,
            token: token,
            file: diaryFile,
          );

    final mealParse = CsvMealImporter.parse(mealsCsv);
    final recipeParse = CsvRecipeImporter.parse(recipesCsv);
    if (_isUnusableFile(mealParse.errors) ||
        _isUnusableFile(recipeParse.errors)) {
      throw LibrarySyncFailure(LibrarySyncFailureType.badPayload, host: host);
    }
    final diaryParse = diaryJson == null
        ? null
        : LibraryDiaryParser.parse(diaryJson);
    if (diaryJson != null && diaryParse == null) {
      throw LibrarySyncFailure(LibrarySyncFailureType.badPayload, host: host);
    }

    var createdMeals = 0;
    var updatedMeals = 0;
    var microsApplied = 0;
    // The importer's own columns are parsed above; the extended
    // micronutrient columns ride along as an overlay keyed the same way
    // (barcode if present, else name), merged in per meal below.
    final microOverlay = _parseMicroOverlay(mealsCsv);
    // saveCustomMeal's identity, mirrored for the counters and for photo
    // preservation: a meal with a barcode is known by it, one without by
    // its name — which is every meal this sync writes, since the library
    // CSVs carry no barcodes. A local photo on the existing record
    // survives the CSV overwrite; the photo phase below replaces it
    // when the server has one.
    final existingMeals = _customMealDataSource.getAllCustomMeals();
    final knownCodes = <String>{};
    final knownNames = <String>{};
    final existingMealByCode = <String, MealDBO>{};
    final existingMealByName = <String, MealDBO>{};
    for (final existing in existingMeals) {
      if (existing.code != null) {
        knownCodes.add(existing.code!);
        existingMealByCode.putIfAbsent(existing.code!, () => existing);
      }
      if (existing.name != null) {
        knownNames.add(existing.name!);
        existingMealByName.putIfAbsent(existing.name!, () => existing);
      }
    }
    for (final meal in mealParse.meals) {
      final code = meal.code;
      final name = meal.name;
      final known = code != null
          ? knownCodes.contains(code)
          : name != null && knownNames.contains(name);
      if (known) {
        updatedMeals++;
      } else {
        createdMeals++;
      }
      final existingDb = code != null
          ? existingMealByCode[code]
          : name == null
          ? null
          : existingMealByName[name];
      final microKey = code != null
          ? 'code:$code'
          : name == null
          ? null
          : 'name:$name';
      final microValues = microKey == null ? null : microOverlay[microKey];
      final effectiveMeal = microValues == null
          ? meal
          : _withMicros(meal, microValues);
      var toSave = MealDBO.fromMealEntity(effectiveMeal);
      final preservedPhoto = existingDb?.localImagePath;
      if (preservedPhoto != null) {
        toSave = _withLocalImagePath(toSave, preservedPhoto);
      }
      await _customMealDataSource.saveCustomMeal(toSave);
      if (microValues != null && microValues.values.any((v) => v != null)) {
        microsApplied++;
      }
      if (code != null) knownCodes.add(code);
      if (name != null) knownNames.add(name);
    }

    var createdRecipes = 0;
    var updatedRecipes = 0;
    final existingByName = <String, RecipeEntity>{};
    for (final existing in _recipeRepository.getAllRecipes()) {
      existingByName.putIfAbsent(existing.name, () => existing);
    }
    for (final imported in recipeParse.recipes) {
      final parsed = imported.recipe;
      final existing = existingByName[parsed.name];
      final RecipeEntity toSave;
      if (existing != null) {
        // Same recipe by name: keep the local identity, its creation
        // time and its photo, and take everything else from the server.
        // The photo phase replaces the photo when the server has one.
        toSave = parsed.copyWith(
          id: existing.id,
          createdAt: existing.createdAt,
          imagePath: existing.imagePath,
        );
        updatedRecipes++;
      } else {
        // A content-derived id, so re-running the same sync lands on the
        // same record instead of minting a fresh uuid per run.
        toSave = parsed.copyWith(
          id: IdGenerator.getContentID('ont-sync:recipe:${parsed.name}'),
        );
        createdRecipes++;
      }
      await _saveRecipeUseCase.save(
        toSave,
        totalWeightOverridden: imported.totalWeightOverridden,
      );
    }

    var photosApplied = 0;
    var photosSkipped = 0;
    var photoIntegritySkips = 0;
    for (final photo in manifest.photos) {
      final outcome = await _applyPhoto(photo, endpoint, token, host);
      switch (outcome) {
        case _PhotoOutcome.applied:
          photosApplied++;
        case _PhotoOutcome.skipped:
          photosSkipped++;
        case _PhotoOutcome.integritySkipped:
          photosSkipped++;
          photoIntegritySkips++;
      }
    }

    var templatesApplied = 0;
    var favouritesApplied = 0;
    var favouritesSkipped = 0;
    var profileStale = false;
    try {
      for (final template in manifest.activityTemplates) {
        await _templateRepository.addTemplate(
          CustomActivityTemplateEntity(
            name: template.name,
            typicalKcal: template.typicalKcal.toDouble(),
            notes: template.notes.isEmpty ? null : template.notes,
          ),
        );
        templatesApplied++;
      }
      // Additive favourites, under the same lock the favourite toggle
      // holds: star what the server lists and this device has not
      // starred yet. A favourite the server does not list is never
      // removed here, and an already-starred record is left exactly
      // as it is — this sync never toggles a star off.
      final skipped = await withTrackedDayLockOnProfile(() async {
        var skipped = 0;
        for (final favourite in manifest.favourites) {
          final MealEntity? mealEntity;
          if (favourite.kind == 'recipe') {
            mealEntity = _recipeByName(favourite.name)?.toMealEntity();
          } else {
            final dbo = _mealByName(favourite.name);
            mealEntity = dbo == null ? null : MealEntity.fromMealDBO(dbo);
          }
          if (mealEntity == null) {
            skipped++;
            continue;
          }
          if (await _favouriteRepository.isFavourite(mealEntity)) {
            skipped++;
            continue;
          }
          await _favouriteRepository.addFavourite(mealEntity);
          favouritesApplied++;
        }
        return skipped;
      }, startedOn: startedOn);
      if (skipped == null) {
        profileStale = true;
      } else {
        favouritesSkipped = skipped;
      }
    } catch (_) {
      // Deliberately unbound, as in _applyPhoto: the caller only gets
      // the host and the failure type. The version below stays
      // unstored, so the next sync retries this phase; meals, recipes
      // and photos already written stand and re-merge idempotently.
      _log.severe('Applying activity templates or favourites failed');
      throw LibrarySyncFailure(LibrarySyncFailureType.serverError, host: host);
    }

    var diaryApplied = 0;
    var diarySkipped = diaryParse?.skipped ?? 0;
    if (diaryParse != null) {
      try {
        final applied = await _applyDiaryUsecase.run(
          diaryParse.entries,
          startedOn: startedOn,
        );
        if (applied == null) {
          // A profile switch overtook the fetch/apply gap: nothing was
          // written, and not storing the version makes the next sync
          // retry the diary phase. Report no diary entries counted.
          profileStale = true;
          diarySkipped = 0;
        } else {
          diaryApplied = applied.applied;
          diarySkipped += applied.skipped;
        }
      } catch (_) {
        // Deliberately unbound and without entry content: the caller gets
        // only the host and the failure type. Earlier writes stand and the
        // stored version does not advance, so a retry skips entries that
        // already landed and applies the rest.
        _log.severe('Applying synced diary entries failed');
        throw LibrarySyncFailure(
          LibrarySyncFailureType.serverError,
          host: host,
        );
      }
    }
    // A photo that failed its integrity check is skipped for now but
    // must not be forgotten: storing the version would make the next
    // sync read upToDate and never retry it. The CSV writes above
    // stand; the next sync re-runs the idempotent merge and tries the
    // photo again. (A permanent skip — no record, unusable path —
    // does not block the version: retrying cannot change it.)
    if (photoIntegritySkips == 0 && !profileStale) {
      // Write both markers under the tracked-day lock and only while
      // startedOn is still the active profile: a profile switch between
      // the diary apply and this write must not stamp the new profile
      // with a diary version it never received.
      await withTrackedDayLockOnProfile<bool>(() async {
        await _credentials.writeVersion(manifest.libraryVersion);
        await _diaryState.writeVersion(manifest.libraryVersion);
        await _credentials.writeSyncedAt(DateTime.now());
        return true;
      }, startedOn: startedOn);
    }

    return LibrarySyncResult(
      createdMeals: createdMeals,
      updatedMeals: updatedMeals,
      createdRecipes: createdRecipes,
      updatedRecipes: updatedRecipes,
      skippedRows: mealParse.errors.length + recipeParse.errors.length,
      photosApplied: photosApplied,
      photosSkipped: photosSkipped,
      microsApplied: microsApplied,
      templatesApplied: templatesApplied,
      favouritesApplied: favouritesApplied,
      favouritesSkipped: favouritesSkipped,
      diaryApplied: diaryApplied,
      diarySkipped: diarySkipped,
      libraryVersion: manifest.libraryVersion,
    );
  }

  /// Applies one manifest photo.
  ///
  /// [_PhotoOutcome.integritySkipped] is kept apart from a plain skip:
  /// the caller counts both in photosSkipped but only the integrity
  /// verdict blocks storing the library version (see the loop in
  /// [run]).
  ///
  /// A download that fails outright (anything but the integrity verdict)
  /// or a write/link failure throws [LibrarySyncFailure] instead: the
  /// caller aborts before storing the new library version, so the next
  /// sync retries this photo against the same path. Nothing about the
  /// photo — its name aside, which is a record name, not a credential —
  /// is logged on the failure path.
  Future<_PhotoOutcome> _applyPhoto(
    LibrarySyncPhotoRef photo,
    String endpoint,
    String token,
    String? host,
  ) async {
    final validPath = validatedPhotoPath(photo.kind, photo.path);
    if (validPath == null) return _PhotoOutcome.skipped;

    // The record first: a photo for a name this device does not have is
    // skipped without spending a download on it.
    final RecipeEntity? existingRecipe;
    final MealDBO? existingMeal;
    if (photo.kind == 'recipe') {
      existingRecipe = _recipeByName(photo.name);
      existingMeal = null;
      if (existingRecipe == null) return _PhotoOutcome.skipped;
    } else {
      existingMeal = _mealByName(photo.name);
      existingRecipe = null;
      if (existingMeal == null) return _PhotoOutcome.skipped;
    }

    final Uint8List bytes;
    try {
      bytes = await _client.fetchPhoto(
        endpoint: endpoint,
        token: token,
        photo: photo,
      );
    } on LibrarySyncFailure catch (failure) {
      if (failure.type == LibrarySyncFailureType.checksumMismatch) {
        return _PhotoOutcome.integritySkipped;
      }
      rethrow;
    }

    try {
      if (existingRecipe != null) {
        await _photoWriter(UserImageKind.recipe, validPath, bytes);
        // totalWeightOverridden: the stored totalWeightG already
        // carries any recipe_total_weight_g override from the CSV
        // phase, and this save only links the photo. Without the flag
        // the recompute collapses the total back to the ingredient sum
        // (the pilav fixture's overridden 190g became 70g).
        await _saveRecipeUseCase.save(
          existingRecipe.copyWith(imagePath: validPath),
          totalWeightOverridden: true,
        );
      } else {
        await _photoWriter(UserImageKind.meal, validPath, bytes);
        await _customMealDataSource.saveCustomMeal(
          _withLocalImagePath(existingMeal!, validPath),
        );
      }
    } catch (_) {
      // Deliberately unbound: a storage or database error can carry
      // device paths, and the caller only needs "this photo could not
      // be applied" plus the host. The version stays unstored, so the
      // retry re-downloads to the same slug.
      _log.severe('Applying a library photo failed');
      throw LibrarySyncFailure(LibrarySyncFailureType.serverError, host: host);
    }
    return _PhotoOutcome.applied;
  }

  RecipeEntity? _recipeByName(String name) {
    for (final recipe in _recipeRepository.getAllRecipes()) {
      if (recipe.name == name) return recipe;
    }
    return null;
  }

  MealDBO? _mealByName(String name) {
    for (final meal in _customMealDataSource.getAllCustomMeals()) {
      if (meal.name == name) return meal;
    }
    return null;
  }

  /// [meal] with its photo slug replaced by [path]; every other field
  /// is the record's own. `MealDBO` has no copyWith, so the copy is
  /// spelled out field by field.
  static MealDBO _withLocalImagePath(MealDBO meal, String? path) => MealDBO(
    code: meal.code,
    name: meal.name,
    brands: meal.brands,
    thumbnailImageUrl: meal.thumbnailImageUrl,
    mainImageUrl: meal.mainImageUrl,
    url: meal.url,
    mealQuantity: meal.mealQuantity,
    mealUnit: meal.mealUnit,
    servingQuantity: meal.servingQuantity,
    servingUnit: meal.servingUnit,
    servingSize: meal.servingSize,
    nutriments: meal.nutriments,
    source: meal.source,
    localImagePath: path,
    detailed: meal.detailed,
    backendSource: meal.backendSource,
    machineTranslatedName: meal.machineTranslatedName,
    dataVersion: meal.dataVersion,
  );

  /// The extended micronutrient columns the library meals CSV carries
  /// beyond the importer's own set, by CSV header name. The importer
  /// itself is left alone (upstream owns it); the sync overlays these
  /// onto the parsed meals instead. Empty cell means null.
  static const _microColumns = <String>[
    'monounsaturated_fat_per_100g',
    'polyunsaturated_fat_per_100g',
    'trans_fat_per_100g',
    'cholesterol_per_100g',
    'sodium_per_100g',
    'potassium_per_100g',
    'magnesium_per_100g',
    'calcium_per_100g',
    'iron_per_100g',
    'zinc_per_100g',
    'phosphorus_per_100g',
    'vitamin_a_per_100g',
    'vitamin_c_per_100g',
    'vitamin_d_per_100g',
    'vitamin_b6_per_100g',
    'vitamin_b12_per_100g',
    'niacin_per_100g',
  ];

  /// The micros of every meals-CSV row, keyed the way [run] keys meals:
  /// by barcode where the row has one, else by name. Rows the importer
  /// rejected (wrong cell count) are skipped here too; a cell that is
  /// not a number reads as null rather than failing the row.
  static Map<String, Map<String, double?>> _parseMicroOverlay(
    String csvContent,
  ) {
    final result = <String, Map<String, double?>>{};
    final lines = csvContent
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) return result;
    final header = CsvRowParser.splitRow(
      lines.first,
    ).map((c) => c.trim().toLowerCase()).toList();
    final microIndex = <String, int>{};
    for (final column in _microColumns) {
      final index = header.indexOf(column);
      if (index >= 0) microIndex[column] = index;
    }
    if (microIndex.isEmpty) return result;
    final nameIndex = header.indexOf('name');
    final barcodeIndex = header.indexOf('barcode');
    String cell(List<String> cells, int index) =>
        index < 0 || index >= cells.length ? '' : cells[index].trim();
    for (var i = 1; i < lines.length; i++) {
      final cells = CsvRowParser.splitRow(lines[i]);
      if (cells.length != header.length) continue;
      final barcode = cell(cells, barcodeIndex);
      final name = cell(cells, nameIndex);
      final key = barcode.isNotEmpty ? 'code:$barcode' : 'name:$name';
      result[key] = {
        for (final entry in microIndex.entries)
          entry.key: cell(cells, entry.value).isEmpty
              ? null
              : CsvRowParser.parseDoubleOrNull(cell(cells, entry.value)),
      };
    }
    return result;
  }

  /// [meal] with its extended micronutrients replaced by [micros]
  /// (by CSV column name); every other field is the parsed meal's own.
  /// Returns [meal] unchanged when no micro value is present.
  static MealEntity _withMicros(MealEntity meal, Map<String, double?> micros) {
    if (!micros.values.any((v) => v != null)) return meal;
    final n = meal.nutriments;
    return MealEntity(
      code: meal.code,
      name: meal.name,
      brands: meal.brands,
      thumbnailImageUrl: meal.thumbnailImageUrl,
      mainImageUrl: meal.mainImageUrl,
      url: meal.url,
      mealQuantity: meal.mealQuantity,
      mealUnit: meal.mealUnit,
      servingQuantity: meal.servingQuantity,
      servingUnit: meal.servingUnit,
      servingSize: meal.servingSize,
      nutriments: MealNutrimentsEntity(
        energyKcal100: n.energyKcal100,
        carbohydrates100: n.carbohydrates100,
        fat100: n.fat100,
        proteins100: n.proteins100,
        sugars100: n.sugars100,
        saturatedFat100: n.saturatedFat100,
        fiber100: n.fiber100,
        monounsaturatedFat100: micros['monounsaturated_fat_per_100g'],
        polyunsaturatedFat100: micros['polyunsaturated_fat_per_100g'],
        transFat100: micros['trans_fat_per_100g'],
        cholesterol100: micros['cholesterol_per_100g'],
        sodium100: micros['sodium_per_100g'],
        potassium100: micros['potassium_per_100g'],
        magnesium100: micros['magnesium_per_100g'],
        calcium100: micros['calcium_per_100g'],
        iron100: micros['iron_per_100g'],
        zinc100: micros['zinc_per_100g'],
        phosphorus100: micros['phosphorus_per_100g'],
        vitaminA100: micros['vitamin_a_per_100g'],
        vitaminC100: micros['vitamin_c_per_100g'],
        vitaminD100: micros['vitamin_d_per_100g'],
        vitaminB6100: micros['vitamin_b6_per_100g'],
        vitaminB12100: micros['vitamin_b12_per_100g'],
        niacin100: micros['niacin_per_100g'],
      ),
      source: meal.source,
      backendSource: meal.backendSource,
      machineTranslatedName: meal.machineTranslatedName,
      servingSizeIsLocalized: meal.servingSizeIsLocalized,
      portions: meal.portions,
      portionsUnavailable: meal.portionsUnavailable,
      localImagePath: meal.localImagePath,
      detailed: meal.detailed,
    );
  }

  /// Whether [errors] say the whole file is unusable — empty, or its
  /// header is missing a required column — as opposed to one bad row.
  ///
  /// The parsers report both the same way (a list of strings), so the
  /// header case is recognised by its wording. Row errors always start
  /// with `Row ` and never match.
  static bool _isUnusableFile(List<String> errors) => errors.any(
    (e) => e.startsWith('Header is missing') || e == 'CSV file is empty',
  );
}
