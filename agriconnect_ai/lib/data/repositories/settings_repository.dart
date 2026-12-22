import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../core/models/app_user.dart';
import '../local/app_database.dart';

class SettingKeys {
  static const lowDataMode = 'low_data_mode';
  static const syncPolicy = 'sync_policy';
  static const backupImages = 'backup_images';
  static const deviceId = 'device_id';
  static const userJson = 'user_json';

  static const syncCursor = 'sync_cursor';
  static const lastSyncAt = 'last_sync_at';
  static const lastSyncSummary = 'last_sync_summary';
  static const lastSyncError = 'last_sync_error';
  static const lastSyncErrorAt = 'last_sync_error_at';
  static const lastSyncAttemptAt = 'last_sync_attempt_at';
  static const guidesCatalogAt = 'guides_catalog_at';
  static const notificationsLastAt = 'notifications_last_at';
  static const notificationsCheckedAt = 'notifications_checked_at';
  static const marketLastSyncAt = 'market_last_sync_at';
  static const pendingNotificationReads = 'pending_notification_reads';
  static const diseaseSeedVersion = 'disease_seed_version';
  static const remindersPermissionAsked = 'reminders_permission_asked';
}

class SyncPolicies {
  static const wifiAndMobile = 'wifi_and_mobile';
  static const wifiOnly = 'wifi_only';
  static const manual = 'manual';
}

class SettingsRepository {
  SettingsRepository(this.db);

  final AppDatabase db;

  Future<void> ensureDefaults() async {
    final existing = await getAll();
    final defaults = <String, String>{
      SettingKeys.lowDataMode: 'false',
      SettingKeys.syncPolicy: SyncPolicies.wifiAndMobile,
      SettingKeys.backupImages: 'true',
    };
    for (final entry in defaults.entries) {
      if (!existing.containsKey(entry.key)) {
        await db.into(db.appSettings).insertOnConflictUpdate(
              AppSettingsCompanion.insert(key: entry.key, value: entry.value),
            );
      }
    }
    if (!existing.containsKey(SettingKeys.deviceId)) {
      await set(SettingKeys.deviceId, const Uuid().v4());
    }
  }

  Future<Map<String, String>> getAll() async {
    final rows = await db.select(db.appSettings).get();
    return {for (final row in rows) row.key: row.value};
  }

  Stream<Map<String, String>> watchAll() {
    return db.select(db.appSettings).watch().map(
          (rows) => {for (final row in rows) row.key: row.value},
        );
  }

  Future<String?> get(String key) async {
    final row = await (db.select(db.appSettings)..where((t) => t.key.equals(key)))
        .getSingleOrNull();
    return row?.value;
  }

  Future<void> set(String key, String? value) async {
    if (value == null) {
      await (db.delete(db.appSettings)..where((t) => t.key.equals(key))).go();
    } else {
      await db.into(db.appSettings).insertOnConflictUpdate(
            AppSettingsCompanion.insert(key: key, value: value),
          );
    }
  }

  Future<bool> getBool(String key, {bool fallback = false}) async {
    final raw = await get(key);
    if (raw == null) return fallback;
    return raw == 'true' || raw == '1';
  }

  Future<void> setBool(String key, bool value) => set(key, value ? 'true' : 'false');

  Future<bool> get lowDataMode => getBool(SettingKeys.lowDataMode);
  Future<void> setLowDataMode(bool enabled) => setBool(SettingKeys.lowDataMode, enabled);

  Future<String> get syncPolicy async =>
      await get(SettingKeys.syncPolicy) ?? SyncPolicies.wifiAndMobile;

  Future<void> setSyncPolicy(String policy) => set(SettingKeys.syncPolicy, policy);

  Future<bool> get backupImages => getBool(SettingKeys.backupImages, fallback: true);
  Future<void> setBackupImages(bool enabled) => setBool(SettingKeys.backupImages, enabled);

  Future<String> getOrCreateDeviceId() async {
    var id = await get(SettingKeys.deviceId);
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await set(SettingKeys.deviceId, id);
    }
    return id;
  }

  Future<AppUser?> getUser() async {
    final raw = await get(SettingKeys.userJson);
    if (raw == null) return null;
    try {
      return AppUser.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> setUser(AppUser? user) =>
      set(SettingKeys.userJson, user == null ? null : jsonEncode(user.toJson()));

  Future<int> getInt(String key, {int fallback = 0}) async =>
      int.tryParse(await get(key) ?? '') ?? fallback;

  Future<void> setInt(String key, int value) => set(key, value.toString());

  Future<DateTime?> getDateTime(String key) async => parseUtcOrNull(await get(key));

  Future<void> setDateTime(String key, DateTime? value) => set(key, value?.toUtc().toIso8601String());
}

DateTime? parseUtcOrNull(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  return DateTime.tryParse(raw)?.toUtc();
}
