import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:opennutritracker/features/settings/domain/diary_sync_store.dart';

import '../helpers/fake_hive_db_provider.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('diary_sync_store_test_');
    Hive.init(tempDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'long and multibyte entry ids use bounded keys and persist after reopen',
    () async {
      final tag = DateTime.now().microsecondsSinceEpoch;
      final boxName = 'DiarySyncBox_long_ids_$tag';
      final box = await Hive.openBox<String>(boxName);
      final store = DiarySyncStore(FakeHiveDBProvider(diarySyncBox: box));

      final asciiLongId = 'x' * 248; // 'applied:' + id = 256 bytes
      final multibyteLongId = 'ğ' * 130; // >255 UTF-8 bytes, 138 code units
      const plainId = 'diary-1';

      await store.markApplied(asciiLongId);
      await store.markApplied(multibyteLongId);
      await store.markApplied(plainId);
      await store.writeVersion('abcdef123456');

      expect(store.isApplied(asciiLongId), isTrue);
      expect(store.isApplied(multibyteLongId), isTrue);
      expect(store.isApplied(plainId), isTrue);
      expect(store.readVersion(), 'abcdef123456');
      expect(box.containsKey('applied:$plainId'), isTrue);
      for (final key in box.keys) {
        expect(
          utf8.encode(key as String).length,
          lessThanOrEqualTo(DiarySyncStore.maxKeyBytes),
        );
      }

      await box.close();
      final reopened = await Hive.openBox<String>(
        boxName,
        crashRecovery: false,
      );
      final reopenedStore = DiarySyncStore(
        FakeHiveDBProvider(diarySyncBox: reopened),
      );
      expect(reopenedStore.isApplied(asciiLongId), isTrue);
      expect(reopenedStore.isApplied(multibyteLongId), isTrue);
      expect(reopenedStore.isApplied(plainId), isTrue);
      expect(reopenedStore.readVersion(), 'abcdef123456');
      await reopened.deleteFromDisk();
    },
  );
}
