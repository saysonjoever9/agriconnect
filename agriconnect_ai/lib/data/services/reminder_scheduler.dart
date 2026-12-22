import 'dart:async';

import '../../core/notifications/local_notifier.dart';
import '../../core/utils/time_utils.dart';
import '../repositories/reminder_repository.dart';
import '../repositories/settings_repository.dart';

/// Coordinates local reminder records with on-device notification scheduling.
///
/// Reminder records are offline-first (SQLite + sync queue). Notifications are
/// scheduled with Android's inexact alarm mode, so delivery may be a few
/// minutes after the chosen time and can be delayed by battery optimizations.
class ReminderScheduler {
  ReminderScheduler({
    required this.repository,
    required this.notifier,
    required this.settings,
    this.onReminderCompletedElsewhere,
  });

  final ReminderRepository repository;
  final LocalNotifier notifier;
  final SettingsRepository settings;

  /// Invoked when a synced server reminder is already completed/deleted, so the
  /// caller can cancel its local alarm.
  final Future<void> Function(int notificationId)? onReminderCompletedElsewhere;

  Future<bool> requestPermissionOnce() async {
    final already = await settings.getBool(SettingKeys.remindersPermissionAsked);
    if (already) return true;
    await settings.setBool(SettingKeys.remindersPermissionAsked, true);
    return notifier.requestPermission();
  }

  Future<String> create({
    String? farmId,
    required String title,
    String? notes,
    required DateTime dueAt,
  }) async {
    final id = await repository.createReminder(farmId: farmId, title: title, notes: notes, dueAt: dueAt);
    await _scheduleFor(id);
    return id;
  }

  Future<void> update(
    String id, {
    String? farmId,
    required String title,
    String? notes,
    required DateTime dueAt,
  }) async {
    await repository.updateReminder(id, farmId: farmId, title: title, notes: notes, dueAt: dueAt);
    await _scheduleFor(id);
  }

  Future<void> setCompleted(String id, bool completed) async {
    await repository.setCompleted(id, completed);
    if (completed) {
      await _cancelFor(id);
    } else {
      await _scheduleFor(id);
    }
  }

  Future<void> delete(String id) async {
    await _cancelFor(id);
    await repository.deleteReminder(id);
  }

  /// Aligns local alarms after records were changed by sync: cancels alarms for
  /// completed/deleted reminders and schedules active future ones.
  Future<void> reconcileAll() async {
    final rows = await repository.db.select(repository.db.reminders).get();
    for (final row in rows) {
      final shouldCancel = row.deleted || row.completed || !row.dueAt.isAfter(nowUtc());
      if (shouldCancel) {
        if (row.notificationId != null) {
          await notifier.cancel(row.notificationId!);
          await repository.setNotificationId(row.id, null);
        }
      } else {
        await _scheduleFor(row.id);
      }
    }
  }

  Future<void> _scheduleFor(String id) async {
    final row = await repository.getReminder(id);
    if (row == null || row.completed || row.deleted) {
      await _cancelFor(id);
      return;
    }
    if (!row.dueAt.isAfter(nowUtc())) {
      await _cancelFor(id);
      return;
    }
    var notificationId = row.notificationId;
    if (notificationId == null) {
      notificationId = newNotificationId();
      await repository.setNotificationId(id, notificationId);
    }
    await notifier.schedule(
      id: notificationId,
      title: 'Farm reminder',
      body: row.title,
      scheduledAt: row.dueAt,
      payload: 'reminder:${row.id}',
    );
  }

  Future<void> _cancelFor(String id) async {
    final row = await repository.getReminder(id);
    final notificationId = row?.notificationId;
    if (notificationId != null) {
      await notifier.cancel(notificationId);
      await repository.setNotificationId(id, null);
    }
  }
}
