import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/reminder_repository.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/services/reminder_scheduler.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';

import 'support/test_support.dart';

void main() {
  late AppDatabase db;
  late ReminderRepository repo;
  late SettingsRepository settings;
  late RecordingNotifier notifier;
  late ReminderScheduler scheduler;

  DateTime future([Duration offset = const Duration(days: 1)]) => DateTime.now().toUtc().add(offset);

  setUp(() async {
    db = AppDatabase.memory();
    repo = ReminderRepository(db);
    settings = SettingsRepository(db);
    await settings.ensureDefaults();
    notifier = RecordingNotifier();
    scheduler = ReminderScheduler(repository: repo, notifier: notifier, settings: settings);
  });

  tearDown(() async {
    await db.close();
  });

  test('requestPermissionOnce asks the platform exactly once and remembers it', () async {
    notifier.permissionResult = false;
    expect(await scheduler.requestPermissionOnce(), isFalse);
    expect(notifier.permissionRequests, 1);
    expect(await settings.getBool(SettingKeys.remindersPermissionAsked), isTrue);

    // Subsequent calls do not prompt again.
    expect(await scheduler.requestPermissionOnce(), isTrue);
    expect(notifier.permissionRequests, 1);
  });

  test('create for a future time saves the reminder and schedules one local alarm', () async {
    final due = future(const Duration(hours: 5));
    final id = await scheduler.create(title: '  Check irrigation pump ', notes: 'North field', dueAt: due);

    final row = (await repo.getReminder(id))!;
    expect(row.title, 'Check irrigation pump');
    expect(row.notes, 'North field');
    expect(row.completed, isFalse);
    expect(row.notificationId, isNotNull);
    expect(row.syncState, SyncStates.pending);
    expect(notifier.scheduled, hasLength(1));
    final alarm = notifier.scheduled.single;
    expect(alarm.id, row.notificationId);
    expect(alarm.title, 'Farm reminder');
    expect(alarm.body, 'Check irrigation pump');
    expect(alarm.scheduledAt, due);
    expect(alarm.payload, 'reminder:$id');
    expect(await db.select(db.syncQueue).get(), hasLength(1));
  });

  test('create for a past time saves the record but schedules nothing', () async {
    final id = await scheduler.create(title: 'Already due', dueAt: future(const Duration(hours: -2)));
    final row = (await repo.getReminder(id))!;
    expect(row.notificationId, isNull);
    expect(notifier.scheduled, isEmpty);
  });

  test('update reschedules with the same notification id and new details', () async {
    final id = await scheduler.create(title: 'Old title', dueAt: future(const Duration(hours: 2)));
    final originalId = (await repo.getReminder(id))!.notificationId!;
    final newDue = future(const Duration(days: 3));

    await scheduler.update(id, title: 'New title', notes: 'Bring gloves', dueAt: newDue);

    final row = (await repo.getReminder(id))!;
    expect(row.title, 'New title');
    expect(row.notes, 'Bring gloves');
    expect(row.dueAt, newDue);
    expect(row.notificationId, originalId);
    expect(notifier.scheduled, hasLength(2));
    expect(notifier.scheduled.last.id, originalId);
    expect(notifier.scheduled.last.body, 'New title');
    expect(notifier.scheduled.last.scheduledAt, newDue);
    expect(notifier.cancelled, isEmpty);
  });

  test('moving a reminder into the past cancels its alarm and clears the local id', () async {
    final id = await scheduler.create(title: 'Future', dueAt: future(const Duration(hours: 2)));
    final alarmId = (await repo.getReminder(id))!.notificationId!;

    await scheduler.update(id, title: 'Past now', dueAt: future(const Duration(minutes: -5)));

    expect(notifier.cancelled, [alarmId]);
    expect(notifier.scheduled, hasLength(1));
    expect((await repo.getReminder(id))!.notificationId, isNull);
  });

  test('completing a reminder cancels the alarm; reopening schedules a fresh one', () async {
    final id = await scheduler.create(title: 'Fertilize', dueAt: future(const Duration(hours: 4)));
    final firstAlarm = (await repo.getReminder(id))!.notificationId!;

    await scheduler.setCompleted(id, true);
    var row = (await repo.getReminder(id))!;
    expect(row.completed, isTrue);
    expect(row.completedAt, isNotNull);
    expect(row.notificationId, isNull);
    expect(notifier.cancelled, [firstAlarm]);

    await scheduler.setCompleted(id, false);
    row = (await repo.getReminder(id))!;
    expect(row.completed, isFalse);
    expect(row.completedAt, isNull);
    expect(row.notificationId, isNotNull);
    expect(row.notificationId, isNot(firstAlarm), reason: 'a fresh alarm id is generated');
    expect(notifier.scheduled, hasLength(2));
    expect(notifier.scheduled.last.id, row.notificationId);
  });

  test('delete cancels the alarm and soft-deletes the reminder', () async {
    final id = await scheduler.create(title: 'Remove me', dueAt: future(const Duration(hours: 1)));
    final alarmId = (await repo.getReminder(id))!.notificationId!;

    await scheduler.delete(id);
    expect(notifier.cancelled, [alarmId]);
    expect(await repo.getReminder(id), isNull);
    final raw = await (db.select(db.reminders)..where((t) => t.id.equals(id))).getSingle();
    expect(raw.deleted, isTrue);
    expect(raw.notificationId, isNull);
    final queue = await db.select(db.syncQueue).get();
    expect(queue.single.operation, 'delete');
    expect(queue.single.entityType, 'reminder');
  });

  test('reconcileAll aligns alarms after sync: schedules active future ones and cancels completed/deleted/past', () async {
    final active = await repo.createReminder(title: 'Active unscheduled', dueAt: future(const Duration(hours: 3)));
    final completedId = await repo.createReminder(title: 'Completed', dueAt: future(const Duration(hours: 3)));
    final deletedId = await repo.createReminder(title: 'Deleted', dueAt: future(const Duration(hours: 3)));
    final pastId = await repo.createReminder(title: 'Past', dueAt: future(const Duration(hours: -1)));
    final alreadyScheduled = await repo.createReminder(title: 'Active scheduled', dueAt: future(const Duration(hours: 6)));

    await (db.update(db.reminders)..where((t) => t.id.equals(completedId)))
        .write(const RemindersCompanion(completed: Value(true)));
    await (db.update(db.reminders)..where((t) => t.id.equals(deletedId)))
        .write(const RemindersCompanion(deleted: Value(true)));

    await repo.setNotificationId(completedId, 101);
    await repo.setNotificationId(deletedId, 102);
    await repo.setNotificationId(pastId, 103);
    await repo.setNotificationId(alreadyScheduled, 104);

    await scheduler.reconcileAll();

    expect(notifier.cancelled.toSet(), {101, 102, 103});
    expect(notifier.cancelled, isNot(contains(104)));
    final activeRow = (await repo.getReminder(active))!;
    expect(activeRow.notificationId, isNotNull);
    final scheduledIds = notifier.scheduledIds.toSet();
    expect(scheduledIds, containsAll([activeRow.notificationId!, 104]));
    expect(scheduledIds.length, 2, reason: 'completed, deleted and past reminders are not scheduled');
    final scheduledActive = notifier.scheduled.firstWhere((s) => s.id == activeRow.notificationId);
    expect(scheduledActive.body, 'Active unscheduled');
    final scheduledExisting = notifier.scheduled.firstWhere((s) => s.id == 104);
    expect(scheduledExisting.body, 'Active scheduled');

    for (final id in [completedId, deletedId, pastId]) {
      final raw = await (db.select(db.reminders)..where((t) => t.id.equals(id))).getSingle();
      expect(raw.notificationId, isNull);
    }
    // Running reconcile again is stable: active rows keep their ids and are rescheduled.
    notifier.cancelled.clear();
    await scheduler.reconcileAll();
    expect(notifier.cancelled, isEmpty);
    expect((await repo.getReminder(active))!.notificationId, activeRow.notificationId);
  });

  test('updating a missing reminder throws and create works without a farm', () async {
    expect(
      () => scheduler.update('missing', title: 'x', dueAt: future()),
      throwsStateError,
    );
    final id = await scheduler.create(title: 'General reminder', dueAt: future());
    final row = (await repo.getReminder(id))!;
    expect(row.farmId, isNull);
    expect(row.notes, isNull);
  });
}
