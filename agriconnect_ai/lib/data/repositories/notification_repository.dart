import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/notifications/local_notifier.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import 'settings_repository.dart';

/// Inbox for server-published advisories.
///
/// Notifications are cached in SQLite. New items found during a refresh/sync
/// trigger a local device notification; server push (FCM) is optional on the
/// backend and not wired into this build.
class NotificationRepository {
  NotificationRepository(this.db, this.api, this.settings, this.notifier);

  final AppDatabase db;
  final ApiClient api;
  final SettingsRepository settings;
  final LocalNotifier notifier;

  Stream<List<NotificationRow>> watchNotifications() {
    return (db.select(db.appNotifications)
          ..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ]))
        .watch();
  }

  Future<List<NotificationRow>> getNotifications() {
    return (db.select(db.appNotifications)
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
        .get();
  }

  Stream<int> watchUnreadCount() {
    return watchNotifications().map((rows) => rows.where((r) => !r.read).length);
  }

  Future<DateTime?> lastCheckedAt() => settings.getDateTime(SettingKeys.notificationsCheckedAt);

  /// Fetches new inbox items and raises local notifications for them.
  ///
  /// The first successful refresh after sign-in establishes a baseline: older
  /// items are cached silently so a new user is not bombarded with historical
  /// alerts. Later refreshes notify only for genuinely new items.
  Future<int> refreshAndNotify({required bool lowData, bool force = false}) async {
    final now = nowUtc();
    final checkedAt = await settings.getDateTime(SettingKeys.notificationsCheckedAt);
    if (!force &&
        checkedAt != null &&
        now.difference(checkedAt) < LowDataPolicy.notificationsRefreshInterval(lowData)) {
      return 0;
    }

    final lastAt = await settings.getDateTime(SettingKeys.notificationsLastAt);
    final firstRun = lastAt == null;
    final query = <String, dynamic>{};
    if (!firstRun) query['since'] = isoUtc(lastAt);
    final data = await api.getJson('/notifications', query: query.isEmpty ? null : query) as List<dynamic>;
    final items = data.cast<Map<String, dynamic>>();
    DateTime? newest = lastAt;
    var newCount = 0;
    final newlyAdded = <NotificationRow>[];

    await db.transaction(() async {
      for (final item in items) {
        final id = item['id'] as String;
        final createdAt = parseUtcOr(item['created_at'], now);
        if (newest == null || createdAt.isAfter(newest!)) newest = createdAt;
        final existing = await (db.select(db.appNotifications)..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        final row = AppNotificationsCompanion.insert(
          id: id,
          title: item['title'] as String? ?? 'AgriConnect',
          body: item['body'] as String? ?? '',
          category: Value(item['category'] as String? ?? 'general'),
          read: Value(existing?.read ?? (item['read'] as bool? ?? false)),
          dataJson: Value(item['data'] == null ? null : jsonEncode(item['data'])),
          createdAt: createdAt,
          notifiedLocally: Value(existing?.notifiedLocally ?? firstRun),
        );
        if (existing == null) {
          await db.into(db.appNotifications).insert(row);
          if (!firstRun) {
            newCount++;
            newlyAdded.add(
              NotificationRow(
                id: id,
                title: row.title.value,
                body: row.body.value,
                category: row.category.value,
                read: false,
                dataJson: row.dataJson.value,
                createdAt: createdAt,
                notifiedLocally: true,
              ),
            );
          }
        } else {
          // Sync read flag from server, but never un-read something locally read.
          if ((item['read'] as bool? ?? false) && !existing.read) {
            await (db.update(db.appNotifications)..where((t) => t.id.equals(id))).write(
              const AppNotificationsCompanion(read: Value(true)),
            );
          }
        }
      }
      if (newest != null) {
        await settings.setDateTime(SettingKeys.notificationsLastAt, newest);
      }
      await settings.setDateTime(SettingKeys.notificationsCheckedAt, now);
    });

    for (final item in newlyAdded) {
      await notifier.show(
        id: newNotificationId(),
        title: item.title,
        body: item.body,
        payload: 'notification:${item.id}',
      );
      await (db.update(db.appNotifications)..where((t) => t.id.equals(item.id))).write(
        const AppNotificationsCompanion(notifiedLocally: Value(true)),
      );
    }
    return newCount;
  }

  Future<void> markRead(String id, {required bool online}) async {
    await (db.update(db.appNotifications)..where((t) => t.id.equals(id))).write(
      const AppNotificationsCompanion(read: Value(true)),
    );
    if (online) {
      try {
        await api.postJson('/notifications/${Uri.encodeComponent(id)}/read');
        return;
      } on ApiException {
        // Fall through to the pending list; the read will be sent later.
      }
    }
    await _addPendingRead(id);
  }

  Future<void> markAllRead({required bool online}) async {
    final unread = await (db.select(db.appNotifications)..where((t) => t.read.equals(false))).get();
    await (db.update(db.appNotifications)..where((t) => t.read.equals(false))).write(
      const AppNotificationsCompanion(read: Value(true)),
    );
    if (online) {
      try {
        await api.postJson('/notifications/read-all');
        return;
      } on ApiException {
        // Queue each id below.
      }
    }
    for (final row in unread) {
      await _addPendingRead(row.id);
    }
  }

  Future<void> flushPendingReads() async {
    final raw = await settings.get(SettingKeys.pendingNotificationReads);
    if (raw == null || raw.isEmpty) return;
    List<String> ids;
    try {
      ids = (jsonDecode(raw) as List<dynamic>).cast<String>();
    } catch (_) {
      await settings.set(SettingKeys.pendingNotificationReads, null);
      return;
    }
    final remaining = <String>[];
    for (final id in ids) {
      try {
        await api.postJson('/notifications/${Uri.encodeComponent(id)}/read');
      } on ApiException catch (e) {
        if (e.isNetwork || e.retryable || e.isUnauthorized) {
          remaining.add(id);
        }
        // A 404 means the notification no longer exists server-side; drop it.
      }
    }
    await settings.set(
      SettingKeys.pendingNotificationReads,
      remaining.isEmpty ? null : jsonEncode(remaining),
    );
    if (remaining.isNotEmpty) {
      throw ApiException.network('Some notification updates are still pending.');
    }
  }

  Future<void> _addPendingRead(String id) async {
    final raw = await settings.get(SettingKeys.pendingNotificationReads);
    List<String> ids = [];
    if (raw != null && raw.isNotEmpty) {
      try {
        ids = (jsonDecode(raw) as List<dynamic>).cast<String>();
      } catch (_) {
        ids = [];
      }
    }
    if (!ids.contains(id)) ids.add(id);
    await settings.set(SettingKeys.pendingNotificationReads, jsonEncode(ids));
  }
}
