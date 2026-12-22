import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import 'sync_queue_writer.dart';

class ReminderRepository {
  ReminderRepository(this.db) : _queue = SyncQueueWriter(db);

  final AppDatabase db;
  final SyncQueueWriter _queue;

  Stream<List<ReminderRow>> watchReminders() {
    return (db.select(db.reminders)
          ..where((t) => t.deleted.equals(false))
          ..orderBy([
            (t) => OrderingTerm.asc(t.completed),
            (t) => OrderingTerm.asc(t.dueAt),
          ]))
        .watch();
  }

  Future<List<ReminderRow>> getReminders() {
    return (db.select(db.reminders)
          ..where((t) => t.deleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.dueAt)]))
        .get();
  }

  Future<ReminderRow?> getReminder(String id) async {
    final row = await (db.select(db.reminders)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || row.deleted) return null;
    return row;
  }

  Future<String> createReminder({
    String? farmId,
    required String title,
    String? notes,
    required DateTime dueAt,
  }) async {
    final id = const Uuid().v4();
    final now = nowUtc();
    await db.transaction(() async {
      await db.into(db.reminders).insert(
            RemindersCompanion.insert(
              id: id,
              farmId: Value(farmId),
              title: title.trim(),
              notes: Value(_clean(notes)),
              dueAt: dueAt.toUtc(),
              createdAt: now,
              updatedAt: now,
            ),
          );
      final row = await getReminder(id);
      await _queue.enqueue(
        entityType: 'reminder',
        entityId: id,
        operation: 'upsert',
        data: _queue.reminderPayload(row!),
        updatedAt: now,
      );
    });
    return id;
  }

  Future<void> updateReminder(
    String id, {
    String? farmId,
    required String title,
    String? notes,
    required DateTime dueAt,
  }) async {
    await db.transaction(() async {
      final existing = await getReminder(id);
      if (existing == null) throw StateError('Reminder not found');
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.reminders)..where((t) => t.id.equals(id))).write(
        RemindersCompanion(
          farmId: Value(farmId),
          title: Value(title.trim()),
          notes: Value(_clean(notes)),
          dueAt: Value(dueAt.toUtc()),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getReminder(id);
      await _queue.enqueue(
        entityType: 'reminder',
        entityId: id,
        operation: 'upsert',
        data: _queue.reminderPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  Future<void> setCompleted(String id, bool completed) async {
    await db.transaction(() async {
      final existing = await getReminder(id);
      if (existing == null) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      final completedAt = completed ? nowUtc() : null;
      await (db.update(db.reminders)..where((t) => t.id.equals(id))).write(
        RemindersCompanion(
          completed: Value(completed),
          completedAt: Value(completedAt),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getReminder(id);
      await _queue.enqueue(
        entityType: 'reminder',
        entityId: id,
        operation: 'upsert',
        data: _queue.reminderPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  Future<void> deleteReminder(String id) async {
    await db.transaction(() async {
      final existing = await getReminder(id);
      if (existing == null) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.reminders)..where((t) => t.id.equals(id))).write(
        RemindersCompanion(
          deleted: const Value(true),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
        ),
      );
      await _queue.enqueueDelete(entityType: 'reminder', entityId: id, updatedAt: updatedAt);
    });
  }

  /// Notification ids are device-local and intentionally not part of sync.
  Future<void> setNotificationId(String id, int? notificationId) async {
    await (db.update(db.reminders)..where((t) => t.id.equals(id))).write(
      RemindersCompanion(notificationId: Value(notificationId)),
    );
  }

  static String? _clean(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}
