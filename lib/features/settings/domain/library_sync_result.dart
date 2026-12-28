/// What one library sync did.
///
/// [upToDate] is the short-circuit: the server's library version already
/// matched the stored one, so nothing was downloaded and every counter
/// is zero. Otherwise the counters split what was written into entries
/// the device already had ([updatedMeals]/[updatedRecipes]) and entries
/// it did not ([createdMeals]/[createdRecipes]); [skippedRows] counts
/// CSV rows the parsers rejected without aborting the sync.
///
/// [photosApplied] counts manifest photos written to disk and linked
/// to their record; [photosSkipped] counts photos deliberately not
/// applied (no matching record, an unusable path, or a failed
/// integrity check) while the rest of the sync completed.
///
/// [microsApplied] counts saved meals that carried at least one
/// extended micronutrient from the CSV overlay; [templatesApplied]
/// counts activity templates upserted by name; [favouritesApplied]
/// counts records newly starred and [favouritesSkipped] the entries
/// left alone (already starred, or no matching record).
///
/// [diaryApplied] counts server diary entries written to this profile;
/// [diarySkipped] counts entries rejected while parsing, already present
/// locally, or otherwise not applied.
class LibrarySyncResult {
  final int createdMeals;
  final int updatedMeals;
  final int createdRecipes;
  final int updatedRecipes;
  final int skippedRows;
  final int photosApplied;
  final int photosSkipped;
  final int microsApplied;
  final int templatesApplied;
  final int favouritesApplied;
  final int favouritesSkipped;
  final int diaryApplied;
  final int diarySkipped;
  final String libraryVersion;
  final bool upToDate;

  const LibrarySyncResult({
    required this.createdMeals,
    required this.updatedMeals,
    required this.createdRecipes,
    required this.updatedRecipes,
    required this.skippedRows,
    this.photosApplied = 0,
    this.photosSkipped = 0,
    this.microsApplied = 0,
    this.templatesApplied = 0,
    this.favouritesApplied = 0,
    this.favouritesSkipped = 0,
    this.diaryApplied = 0,
    this.diarySkipped = 0,
    required this.libraryVersion,
    this.upToDate = false,
  });

  /// Whether this sync wrote something the UI should reload for: library
  /// records/photos, templates, favourites, or diary entries. Skipped rows
  /// and an up-to-date short-circuit do not count.
  bool get hasDataChanges =>
      !upToDate &&
      (createdMeals > 0 ||
          updatedMeals > 0 ||
          createdRecipes > 0 ||
          updatedRecipes > 0 ||
          photosApplied > 0 ||
          templatesApplied > 0 ||
          favouritesApplied > 0 ||
          diaryApplied > 0);
}
