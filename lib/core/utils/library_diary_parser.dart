import 'dart:convert';

import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';

/// The parsed contents of the server's `diary.json`.
///
/// [entries] are the valid rows in their original order; [skipped] is the
/// number of individual rows that were rejected without aborting the file.
class LibraryDiaryParseResult {
  final List<IntakeDBO> entries;
  final int skipped;

  const LibraryDiaryParseResult({required this.entries, required this.skipped});
}

/// Parses the optional diary document the library manifest advertises.
///
/// A malformed whole file — invalid JSON, a root that is not an object, or
/// a missing/non-list `entries` field — returns null so the caller can
/// abort before writing anything. Bad individual entries are skipped and
/// counted instead: one unusable row must not discard the rest.
class LibraryDiaryParser {
  /// The nutriment keys `MealNutrimentsDBO` accepts, matching the server's
  /// allowlist. Any of them may be present and null, but a present value
  /// must be a finite number.
  static const _nutrimentKeys = <String>[
    'energyKcal100',
    'carbohydrates100',
    'fat100',
    'proteins100',
    'sugars100',
    'saturatedFat100',
    'fiber100',
    'monounsaturatedFat100',
    'polyunsaturatedFat100',
    'transFat100',
    'cholesterol100',
    'sodium100',
    'potassium100',
    'magnesium100',
    'calcium100',
    'iron100',
    'zinc100',
    'phosphorus100',
    'vitaminA100',
    'vitaminC100',
    'vitaminD100',
    'vitaminB6100',
    'vitaminB12100',
    'niacin100',
  ];

  static const _maxAmount = 100000.0;
  static const _maxServingQuantity = 100000.0;
  static const _maxEnergyKcalPer100 = 10000.0;
  static const _maxNutriment = 1000000.0;
  static const _maxDataVersion = 2147483647;

  static LibraryDiaryParseResult? parse(String content) {
    final Object? decoded;
    try {
      decoded = jsonDecode(content);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final rawEntries = decoded['entries'];
    if (rawEntries is! List) return null;

    final entries = <IntakeDBO>[];
    final seenIds = <String>{};
    var skipped = 0;
    for (final raw in rawEntries) {
      final entry = _parseEntry(raw);
      if (entry == null) {
        skipped++;
      } else if (!seenIds.add(entry.id)) {
        // The server dedupes entries by id keeping the first; mirror that
        // so a duplicate row in a crafted file is counted, not applied.
        skipped++;
      } else {
        entries.add(entry);
      }
    }
    return LibraryDiaryParseResult(entries: entries, skipped: skipped);
  }

  static IntakeDBO? _parseEntry(Object? raw) {
    if (raw is! Map) return null;
    final rawMeal = raw['meal'];
    if (rawMeal is! Map) return null;

    // Mirror the server's validation before `fromJson` so values the
    // generated cast would silently coerce (a fractional `dataVersion`
    // to an int, `Infinity` from `1e999`) are rejected as the server
    // rejects them.
    final rawName = rawMeal['name'];
    if (rawName is! String || rawName.trim().isEmpty) return null;
    final rawNutriments = rawMeal['nutriments'];
    if (rawNutriments is! Map) return null;
    for (final key in _nutrimentKeys) {
      if (!rawNutriments.containsKey(key)) continue;
      final value = rawNutriments[key];
      if (value != null && !_isFiniteNumber(value)) return null;
    }
    if (rawMeal.containsKey('servingQuantity')) {
      final value = rawMeal['servingQuantity'];
      if (value != null &&
          (!_isFiniteNumber(value) ||
              value < 0 ||
              value > _maxServingQuantity)) {
        return null;
      }
    }
    if (rawMeal.containsKey('dataVersion')) {
      final value = rawMeal['dataVersion'];
      if (value != null &&
          (value is! int || value < 0 || value > _maxDataVersion)) {
        return null;
      }
    }

    final Map<String, dynamic> json;
    final Map<String, dynamic> mealJson;
    try {
      json = Map<String, dynamic>.from(raw);
      mealJson = Map<String, dynamic>.from(rawMeal);
    } catch (_) {
      return null;
    }
    // `localImagePath` is a device-local photo slug, never server data: a
    // hostile diary must not point FileImage at an arbitrary file.
    mealJson.remove('localImagePath');
    json['meal'] = mealJson;

    final IntakeDBO entry;
    try {
      entry = IntakeDBO.fromJson(json);
    } catch (_) {
      return null;
    }
    if (entry.id.trim().isEmpty) return null;
    if (entry.unit.trim().isEmpty) return null;
    if (!entry.amount.isFinite ||
        entry.amount <= 0 ||
        entry.amount > _maxAmount) {
      return null;
    }
    final name = entry.meal.name;
    if (name == null || name.trim().isEmpty) return null;
    final n = entry.meal.nutriments;
    if (!_nutrimentsValid(entry.amount, n)) return null;
    final servingQuantity = entry.meal.servingQuantity;
    if (servingQuantity != null &&
        (!servingQuantity.isFinite ||
            servingQuantity < 0 ||
            servingQuantity > _maxServingQuantity)) {
      return null;
    }
    // UTC or offset-qualified timestamps arrive as UTC instants; the diary
    // files entries under local days and times. Naive timestamps are
    // already local and stay untouched.
    if (entry.dateTime.isUtc) {
      entry.dateTime = entry.dateTime.toLocal();
    }
    return entry;
  }

  static bool _isFiniteNumber(Object? value) => value is num && value.isFinite;

  /// Mirrors the server bounds and rejects values whose computed entry total
  /// could overflow to infinity even when each input looks finite.
  static bool _nutrimentsValid(double amount, dynamic n) {
    final values = <double?>[
      n.energyKcal100,
      n.carbohydrates100,
      n.fat100,
      n.proteins100,
      n.sugars100,
      n.saturatedFat100,
      n.fiber100,
      n.monounsaturatedFat100,
      n.polyunsaturatedFat100,
      n.transFat100,
      n.cholesterol100,
      n.sodium100,
      n.potassium100,
      n.magnesium100,
      n.calcium100,
      n.iron100,
      n.zinc100,
      n.phosphorus100,
      n.vitaminA100,
      n.vitaminC100,
      n.vitaminD100,
      n.vitaminB6100,
      n.vitaminB12100,
      n.niacin100,
    ];
    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value == null) continue;
      final limit = i == 0 ? _maxEnergyKcalPer100 : _maxNutriment;
      if (!value.isFinite || value.abs() > limit) return false;
      final total = amount * (value / 100.0);
      if (!total.isFinite) return false;
    }
    return true;
  }
}
