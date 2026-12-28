import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opennutritracker/core/data/dbo/meal_dbo.dart';
import 'package:opennutritracker/core/utils/library_diary_parser.dart';

Map<String, Object?> _nutriments() => {
  'energyKcal100': 100.0,
  'carbohydrates100': 1.0,
  'fat100': 2.0,
  'proteins100': 3.0,
  'sugars100': 4.0,
  'saturatedFat100': 5.0,
  'fiber100': 6.0,
  'monounsaturatedFat100': 7.0,
  'polyunsaturatedFat100': 8.0,
  'transFat100': 9.0,
  'cholesterol100': 10.0,
  'sodium100': 11.0,
  'potassium100': 12.0,
  'magnesium100': 13.0,
  'calcium100': 14.0,
  'iron100': 15.0,
  'zinc100': 16.0,
  'phosphorus100': 17.0,
  'vitaminA100': 18.0,
  'vitaminC100': 19.0,
  'vitaminD100': 20.0,
  'vitaminB6100': 21.0,
  'vitaminB12100': 22.0,
  'niacin100': 23.0,
};

Map<String, Object?> _mealJson({
  String? code,
  String? name = 'Test Meal',
  String source = 'custom',
}) => {
  'code': code,
  'name': name,
  'source': source,
  'nutriments': _nutriments(),
};

Map<String, Object?> _entryJson({
  String id = 'entry-1',
  Object? unit = 'g',
  Object? amount = 100,
  Object? type = 'breakfast',
  Object? meal,
  Object? dateTime = '2026-05-13T12:30:00',
}) => {
  'id': id,
  'unit': unit,
  'amount': amount,
  'type': type,
  'meal': meal ?? _mealJson(),
  'dateTime': dateTime,
};

String _diary(List<Object?> entries) => jsonEncode({'entries': entries});

void main() {
  group('LibraryDiaryParser', () {
    test('parses valid custom and recipe rows in order', () {
      final result = LibraryDiaryParser.parse(
        _diary([
          _entryJson(
            id: 'custom-1',
            amount: 75,
            type: 'lunch',
            meal: _mealJson(name: 'Bowl', source: 'custom', code: 'c-1'),
          ),
          _entryJson(
            id: 'recipe-1',
            unit: 'serving',
            amount: 2,
            type: 'dinner',
            meal: _mealJson(name: 'Pilav', source: 'recipe', code: 'r-1'),
          ),
        ]),
      );

      expect(result, isNotNull);
      expect(result!.skipped, 0);
      expect(result.entries, hasLength(2));
      final custom = result.entries.first;
      expect(custom.id, 'custom-1');
      expect(custom.unit, 'g');
      expect(custom.amount, 75);
      expect(custom.type.name, 'lunch');
      expect(custom.meal.name, 'Bowl');
      expect(custom.meal.code, 'c-1');
      expect(custom.meal.source, MealSourceDBO.custom);
      expect(custom.dateTime, DateTime(2026, 5, 13, 12, 30));
      expect(custom.dateTime.isUtc, isFalse);

      final recipe = result.entries.last;
      expect(recipe.id, 'recipe-1');
      expect(recipe.unit, 'serving');
      expect(recipe.amount, 2);
      expect(recipe.type.name, 'dinner');
      expect(recipe.meal.name, 'Pilav');
      expect(recipe.meal.code, 'r-1');
      expect(recipe.meal.source, MealSourceDBO.recipe);
      expect(recipe.dateTime, DateTime(2026, 5, 13, 12, 30));
      expect(recipe.dateTime.isUtc, isFalse);
    });

    test('parses all 24 nutriment keys', () {
      final result = LibraryDiaryParser.parse(_diary([_entryJson()]))!;
      final n = result.entries.single.meal.nutriments;
      expect(n.energyKcal100, 100.0);
      expect(n.carbohydrates100, 1.0);
      expect(n.fat100, 2.0);
      expect(n.proteins100, 3.0);
      expect(n.sugars100, 4.0);
      expect(n.saturatedFat100, 5.0);
      expect(n.fiber100, 6.0);
      expect(n.monounsaturatedFat100, 7.0);
      expect(n.polyunsaturatedFat100, 8.0);
      expect(n.transFat100, 9.0);
      expect(n.cholesterol100, 10.0);
      expect(n.sodium100, 11.0);
      expect(n.potassium100, 12.0);
      expect(n.magnesium100, 13.0);
      expect(n.calcium100, 14.0);
      expect(n.iron100, 15.0);
      expect(n.zinc100, 16.0);
      expect(n.phosphorus100, 17.0);
      expect(n.vitaminA100, 18.0);
      expect(n.vitaminC100, 19.0);
      expect(n.vitaminD100, 20.0);
      expect(n.vitaminB6100, 21.0);
      expect(n.vitaminB12100, 22.0);
      expect(n.niacin100, 23.0);
    });

    test('malformed whole documents return null', () {
      expect(LibraryDiaryParser.parse('not json'), isNull);
      expect(LibraryDiaryParser.parse('[]'), isNull);
      expect(LibraryDiaryParser.parse('"text"'), isNull);
      expect(LibraryDiaryParser.parse('{}'), isNull);
      expect(LibraryDiaryParser.parse('{"entries":null}'), isNull);
      expect(LibraryDiaryParser.parse('{"entries":{}}'), isNull);
      expect(LibraryDiaryParser.parse(''), isNull);
    });

    test('accepts an empty entries list', () {
      final result = LibraryDiaryParser.parse('{"entries":[]}');
      expect(result, isNotNull);
      expect(result!.entries, isEmpty);
      expect(result.skipped, 0);
    });

    test('skips invalid rows and keeps the valid ones', () {
      final result = LibraryDiaryParser.parse(
        _diary([
          _entryJson(id: 'valid'),
          'not-a-map',
          _entryJson(id: ''),
          _entryJson(id: '   '),
          _entryJson(id: 'blank-unit', unit: ' '),
          _entryJson(id: 'unit-not-string', unit: 4),
          _entryJson(id: 'zero-amount', amount: 0),
          _entryJson(id: 'negative-amount', amount: -5),
          _entryJson(id: 'amount-not-number', amount: '100'),
          _entryJson(id: 'bad-type', type: 'brunch'),
          _entryJson(id: 'bad-date', dateTime: 'yesterday'),
          {..._entryJson(id: 'missing-meal'), 'meal': null},
          {..._entryJson(id: 'bad-meal-shape'), 'meal': 'not-a-map'},
          {
            ..._entryJson(id: 'missing-nutriments'),
            'meal': {'name': 'No nutriments', 'source': 'custom'},
          },
        ]),
      );

      expect(result, isNotNull);
      expect(result!.entries.map((e) => e.id), ['valid']);
      expect(result.skipped, 13);
    });

    test('rejects a non-finite amount', () {
      final content =
          '{"entries":[{"id":"inf","unit":"g","amount":1e999,'
          '"type":"snack","meal":{"name":"X","source":"custom",'
          '"nutriments":{"energyKcal100":1}},"dateTime":"2026-05-13T12:30:00"}]}';
      final result = LibraryDiaryParser.parse(content);
      expect(result, isNotNull);
      expect(result!.entries, isEmpty);
      expect(result.skipped, 1);
    });
    test('normalizes UTC and offset timestamps to local; keeps naive', () {
      final result = LibraryDiaryParser.parse(
        _diary([
          _entryJson(id: 'z', dateTime: '2026-05-13T23:30:00Z'),
          _entryJson(id: 'offset', dateTime: '2026-05-13T01:30:00+03:00'),
          _entryJson(id: 'naive', dateTime: '2026-05-13T12:30:00'),
        ]),
      )!;

      expect(result.skipped, 0);
      final z = result.entries[0];
      final offset = result.entries[1];
      final naive = result.entries[2];
      final expectedZ = DateTime.parse('2026-05-13T23:30:00Z').toLocal();
      final expectedOffset = DateTime.parse(
        '2026-05-13T01:30:00+03:00',
      ).toLocal();
      expect(z.dateTime.isUtc, isFalse);
      expect(z.dateTime, expectedZ);
      expect(offset.dateTime.isUtc, isFalse);
      expect(offset.dateTime, expectedOffset);
      expect(naive.dateTime, DateTime(2026, 5, 13, 12, 30));
      expect(naive.dateTime.isUtc, isFalse);
    });

    test('forces an untrusted localImagePath to null', () {
      for (final path in ['../../evil', 'meal_images/x.webp']) {
        final meal = {
          ..._mealJson(name: 'Photo', source: 'custom'),
          'localImagePath': path,
        };
        final result = LibraryDiaryParser.parse(
          _diary([_entryJson(id: 'photo', meal: meal)]),
        )!;
        expect(result.skipped, 0, reason: path);
        expect(result.entries.single.meal.localImagePath, isNull, reason: path);
      }
    });

    test('rejects missing, blank or non-string meal names', () {
      final rows = [
        {
          ..._entryJson(id: 'missing-name'),
          'meal': {'source': 'custom', 'nutriments': _nutriments()},
        },
        {
          ..._entryJson(id: 'null-name'),
          'meal': {
            'name': null,
            'source': 'custom',
            'nutriments': _nutriments(),
          },
        },
        {
          ..._entryJson(id: 'blank-name'),
          'meal': {
            'name': '   ',
            'source': 'custom',
            'nutriments': _nutriments(),
          },
        },
        {
          ..._entryJson(id: 'numeric-name'),
          'meal': {'name': 42, 'source': 'custom', 'nutriments': _nutriments()},
        },
      ];
      final result = LibraryDiaryParser.parse(_diary(rows))!;
      expect(result.entries, isEmpty);
      expect(result.skipped, 4);
    });

    test('rejects non-finite values in every nutriment field', () {
      const keys = [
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
      for (final key in keys) {
        final content =
            '{"entries":[{"id":"inf","unit":"g","amount":100,'
            '"type":"snack","meal":{"name":"X","source":"custom",'
            '"nutriments":{"$key":1e999}},'
            '"dateTime":"2026-05-13T12:30:00"}]}';
        final result = LibraryDiaryParser.parse(content)!;
        expect(result.entries, isEmpty, reason: key);
        expect(result.skipped, 1, reason: key);
      }
    });

    test('rejects a non-finite servingQuantity', () {
      final content =
          '{"entries":[{"id":"inf","unit":"g","amount":100,'
          '"type":"snack","meal":{"name":"X","source":"custom",'
          '"servingQuantity":1e999,'
          '"nutriments":{"energyKcal100":1}},'
          '"dateTime":"2026-05-13T12:30:00"}]}';
      final result = LibraryDiaryParser.parse(content)!;
      expect(result.entries, isEmpty);
      expect(result.skipped, 1);
    });

    test('rejects out-of-range values and overflowing computed totals', () {
      Map<String, Object?> withMeal(
        String id, {
        Object? amount = 100,
        Map<String, Object?>? mealOverrides,
        Map<String, Object?>? nutrimentOverrides,
      }) => {
        ..._entryJson(id: id, amount: amount),
        'meal': {
          ..._mealJson(),
          ...?mealOverrides,
          'nutriments': {..._nutriments(), ...?nutrimentOverrides},
        },
      };
      final result = LibraryDiaryParser.parse(
        _diary([
          withMeal('amount-too-big', amount: 100000.1),
          withMeal(
            'energy-too-big',
            nutrimentOverrides: {'energyKcal100': 10000.1},
          ),
          withMeal(
            'nutriment-too-big',
            nutrimentOverrides: {'sodium100': 1000000.1},
          ),
          withMeal('serving-negative', mealOverrides: {'servingQuantity': -1}),
          withMeal(
            'serving-too-big',
            mealOverrides: {'servingQuantity': 100000.1},
          ),
          withMeal('dataversion-negative', mealOverrides: {'dataVersion': -1}),
          withMeal(
            'dataversion-too-big',
            mealOverrides: {'dataVersion': 2147483648},
          ),
        ]),
      )!;
      expect(result.entries, isEmpty);
      expect(result.skipped, 7);

      final boundary = LibraryDiaryParser.parse(
        _diary([
          withMeal(
            'boundary',
            amount: 100000,
            mealOverrides: {'servingQuantity': 100000},
            nutrimentOverrides: {'energyKcal100': 10000},
          ),
        ]),
      )!;
      expect(boundary.skipped, 0);
      expect(boundary.entries.single.amount, 100000);
    });

    test('dataVersion must be null or an integer', () {
      Map<String, Object?> withDataVersion(String id, Object? value) => {
        ..._entryJson(id: id),
        'meal': {..._mealJson(), 'dataVersion': value},
      };
      final valid = LibraryDiaryParser.parse(
        _diary([withDataVersion('v-null', null), withDataVersion('v-int', 1)]),
      )!;
      expect(valid.skipped, 0);
      expect(valid.entries.map((e) => e.meal.dataVersion), [null, 1]);

      final invalid = LibraryDiaryParser.parse(
        _diary([
          withDataVersion('fractional', 1.5),
          withDataVersion('whole-double', 1.0),
          withDataVersion('bool', true),
          withDataVersion('string', '1'),
        ]),
      )!;
      expect(invalid.entries, isEmpty);
      expect(invalid.skipped, 4);
    });

    test('duplicate ids keep the first entry and count the rest skipped', () {
      final result = LibraryDiaryParser.parse(
        _diary([
          _entryJson(id: 'dup', amount: 50),
          _entryJson(id: 'dup', amount: 99),
        ]),
      )!;
      expect(result.entries, hasLength(1));
      expect(result.entries.single.amount, 50);
      expect(result.skipped, 1);
    });

    test('unknown extra keys in entry, meal and nutriments do not crash', () {
      final result = LibraryDiaryParser.parse(
        _diary([
          {
            ..._entryJson(id: 'extra'),
            'unknownEntryKey': {
              'nested': [1, 2, 3],
            },
            'meal': {
              ..._mealJson(),
              'unknownMealKey': 'ignored',
              'nutriments': {..._nutriments(), 'unknownNutrimentKey': 12.5},
            },
          },
        ]),
      )!;
      expect(result.skipped, 0);
      expect(result.entries.single.id, 'extra');
    });
  });
}
