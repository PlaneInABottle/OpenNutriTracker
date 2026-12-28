import 'dart:convert';

import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/favourite_meal_repository.dart';
import 'package:opennutritracker/core/data/repository/intake_repository.dart';
import 'package:opennutritracker/core/data/repository/tracked_day_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/weight_log_repository.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/features/settings/domain/goal_settings_backup.dart';

/// Uploads a JSON backup of the journal to the library server.
///
/// The collection mirrors the JSON export (`ExportDataUsecase`): the
/// repository DBO lists serialized with their own `toJson`, favourites
/// resolved to their current library versions, and the goal settings
/// through [GoalSettingsBackup]. Nothing about the payload or the
/// token is logged — failures are [LibrarySyncFailure]s carrying only
/// host and status, like every other sync request.
class BackupLibraryUsecase {
  final LibrarySyncClient _client;
  final LibrarySyncCredentials _credentials;
  final IntakeRepository _intakeRepository;
  final UserActivityRepository _userActivityRepository;
  final TrackedDayRepository _trackedDayRepository;
  final WeightLogRepository _weightLogRepository;
  final FavouriteMealRepository _favouriteRepository;
  final ConfigRepository _configRepository;

  BackupLibraryUsecase(
    this._client,
    this._credentials,
    this._intakeRepository,
    this._userActivityRepository,
    this._trackedDayRepository,
    this._weightLogRepository,
    this._favouriteRepository,
    this._configRepository,
  );

  /// Builds the backup body, uploads it and returns the name the server

  /// stored it under. Throws [LibrarySyncFailure] on every expected

  /// failure (not configured, unauthorized, oversized, ...).

  Future<String> run() async {
    try {
      return await _run();
    } on LibrarySyncStorageException {
      throw const LibrarySyncFailure(LibrarySyncFailureType.storageError);
    }
  }

  Future<String> _run() async {
    final endpoint = await _credentials.readEndpoint();

    final token = await _credentials.readToken();

    if (token == null) {
      throw LibrarySyncFailure(
        LibrarySyncFailureType.notConfigured,

        host: LibrarySyncCredentials.hostOf(endpoint),
      );
    }

    final payload = <String, Object?>{
      'exported_at': DateTime.now().toUtc().toIso8601String(),

      'intake': [
        for (final dbo in await _intakeRepository.getAllIntakesDBO())
          dbo.toJson(),
      ],

      'activity': [
        for (final dbo in await _userActivityRepository.getAllUserActivityDBO())
          dbo.toJson(),
      ],

      'tracked_days': [
        for (final dbo in await _trackedDayRepository.getAllTrackedDaysDBO())
          dbo.toJson(),
      ],

      'weight_log': [
        for (final dbo in await _weightLogRepository.getAllEntriesDBO())
          dbo.toJson(),
      ],

      'favourites': [
        for (final dbo in await _favouriteRepository.getAllFavouritesDBO())
          dbo.toJson(),
      ],

      'goal_settings': GoalSettingsBackup.fromConfigDBO(
        await _configRepository.getConfigDBO(),
      ).toJson(),
    };

    return _client.postBackup(
      endpoint: endpoint,

      token: token,

      body: jsonEncode(payload),
    );
  }
}
