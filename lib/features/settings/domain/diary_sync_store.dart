import 'dart:convert';

import 'package:opennutritracker/core/utils/hive_db_provider.dart';
import 'package:opennutritracker/core/utils/id_generator.dart';
import 'package:uuid/uuid.dart';

/// Per-profile bookkeeping for the server diary feed, stored in the
/// encrypted DiarySyncBox.
///
/// The version marker is separate from the device-wide library version:
/// every profile needs its own diary pass even after another profile
/// applied the same manifest. Applied ids are remembered (not inferred
/// from the entry still being present) so a synced diary meal the user
/// later deletes is not resurrected by the next diary change.
class DiarySyncStore {
  static const _versionKey = 'version';
  static const _appliedPrefix = 'applied:';

  /// Hive stores a string key's length in one byte, so the raw key must fit
  /// in 255 UTF-8 bytes. Longer server-valid ids are hashed deterministically
  /// instead of corrupting the encrypted box.
  static const maxKeyBytes = 255;

  final HiveDBProvider _db;

  DiarySyncStore(this._db);

  String _appliedKey(String entryId) {
    final raw = '$_appliedPrefix$entryId';
    if (utf8.encode(raw).length <= maxKeyBytes) return raw;
    final hash = IdGenerator.uuid.v5(
      Namespace.url.value,
      'opennutritracker-diary-applied:$entryId',
    );
    return 'applied#$hash';
  }

  /// The manifest version whose diary phase was applied to this profile,
  /// or null before the first completed diary pass.
  String? readVersion() => _db.diarySyncBox.get(_versionKey);

  /// Whether [entryId] was already applied to this profile (or found here
  /// from an older build/run and remembered as seen).
  bool isApplied(String entryId) =>
      _db.diarySyncBox.get(_appliedKey(entryId)) != null;

  Future<void> markApplied(String entryId) =>
      _db.diarySyncBox.put(_appliedKey(entryId), '1');

  Future<void> writeVersion(String version) =>
      _db.diarySyncBox.put(_versionKey, version);

  Future<void> clear() => _db.diarySyncBox.clear();
}
