import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import 'sync_queue_writer.dart';

/// Offline-first source of truth for farms, crops, and field activities.
///
/// Every write touches the local database first and adds a coalesced operation
/// to the durable sync queue in the same transaction. Nothing here needs
/// internet access.
class FarmRepository {
  FarmRepository(this.db) : _queue = SyncQueueWriter(db);

  final AppDatabase db;
  final SyncQueueWriter _queue;

  // ------------------------------------------------------------------ Farms

  Stream<List<FarmRow>> watchFarms() {
    return (db.select(db.farms)
          ..where((t) => t.deleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .watch();
  }

  Future<List<FarmRow>> getFarms() {
    return (db.select(db.farms)
          ..where((t) => t.deleted.equals(false))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
  }

  Future<FarmRow?> getFarm(String id) async {
    final row = await (db.select(db.farms)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || row.deleted) return null;
    return row;
  }

  Future<String> createFarm({
    required String name,
    String? location,
    double? latitude,
    double? longitude,
    double? sizeHectares,
    String? notes,
  }) async {
    final id = const Uuid().v4();
    final now = nowUtc();
    await db.transaction(() async {
      await db.into(db.farms).insert(
            FarmsCompanion.insert(
              id: id,
              name: name.trim(),
              location: Value(_clean(location)),
              latitude: Value(latitude),
              longitude: Value(longitude),
              sizeHectares: Value(sizeHectares),
              notes: Value(_clean(notes)),
              createdAt: now,
              updatedAt: now,
            ),
          );
      final row = await getFarm(id);
      await _queue.enqueue(
        entityType: 'farm',
        entityId: id,
        operation: 'upsert',
        data: _queue.farmPayload(row!),
        updatedAt: now,
      );
    });
    return id;
  }

  Future<void> updateFarm(
    String id, {
    required String name,
    String? location,
    double? latitude,
    double? longitude,
    double? sizeHectares,
    String? notes,
  }) async {
    await db.transaction(() async {
      final existing = await getFarm(id);
      if (existing == null) throw StateError('Farm not found');
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.farms)..where((t) => t.id.equals(id))).write(
        FarmsCompanion(
          name: Value(name.trim()),
          location: Value(_clean(location)),
          latitude: Value(latitude),
          longitude: Value(longitude),
          sizeHectares: Value(sizeHectares),
          notes: Value(_clean(notes)),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getFarm(id);
      await _queue.enqueue(
        entityType: 'farm',
        entityId: id,
        operation: 'upsert',
        data: _queue.farmPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  /// Soft-deletes a farm and its dependent records, queueing tombstones so the
  /// deletion is propagated on the next sync without losing offline history.
  Future<void> deleteFarm(String id) async {
    await db.transaction(() async {
      final existing = await getFarm(id);
      if (existing == null) return;
      final now = bumpTimestamp(existing.updatedAt);
      await (db.update(db.farms)..where((t) => t.id.equals(id))).write(
        FarmsCompanion(
          deleted: const Value(true),
          updatedAt: Value(now),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      await _queue.enqueueDelete(entityType: 'farm', entityId: id, updatedAt: now);

      final crops = await (db.select(db.crops)
            ..where((t) => t.farmId.equals(id) & t.deleted.equals(false)))
          .get();
      for (final crop in crops) {
        final ts = bumpTimestamp(crop.updatedAt);
        await (db.update(db.crops)..where((t) => t.id.equals(crop.id))).write(
          CropsCompanion(
            deleted: const Value(true),
            updatedAt: Value(ts),
            syncState: const Value(SyncStates.pending),
          ),
        );
        await _queue.enqueueDelete(entityType: 'crop', entityId: crop.id, updatedAt: ts);
      }

      final activities = await (db.select(db.activities)
            ..where((t) => t.farmId.equals(id) & t.deleted.equals(false)))
          .get();
      for (final activity in activities) {
        final ts = bumpTimestamp(activity.updatedAt);
        await (db.update(db.activities)..where((t) => t.id.equals(activity.id))).write(
          ActivitiesCompanion(
            deleted: const Value(true),
            updatedAt: Value(ts),
            syncState: const Value(SyncStates.pending),
          ),
        );
        await _queue.enqueueDelete(entityType: 'activity', entityId: activity.id, updatedAt: ts);
      }

      final reminders = await (db.select(db.reminders)
            ..where((t) => t.farmId.equals(id) & t.deleted.equals(false)))
          .get();
      for (final reminder in reminders) {
        final ts = bumpTimestamp(reminder.updatedAt);
        await (db.update(db.reminders)..where((t) => t.id.equals(reminder.id))).write(
          RemindersCompanion(
            deleted: const Value(true),
            completed: const Value(true),
            updatedAt: Value(ts),
            syncState: const Value(SyncStates.pending),
          ),
        );
        await _queue.enqueueDelete(entityType: 'reminder', entityId: reminder.id, updatedAt: ts);
      }
    });
  }

  // ------------------------------------------------------------------ Crops

  Stream<List<CropRow>> watchCrops({String? farmId}) {
    final query = db.select(db.crops)
      ..where((t) => t.deleted.equals(false))
      ..orderBy([
        (t) => OrderingTerm.desc(t.createdAt),
      ]);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.watch();
  }

  Future<List<CropRow>> getCrops({String? farmId}) {
    final query = db.select(db.crops)
      ..where((t) => t.deleted.equals(false))
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.get();
  }

  Future<CropRow?> getCrop(String id) async {
    final row = await (db.select(db.crops)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || row.deleted) return null;
    return row;
  }

  Future<String> createCrop({
    required String farmId,
    required String name,
    String? variety,
    double? areaHectares,
    DateTime? plantedOn,
    DateTime? expectedHarvestOn,
    String status = 'growing',
    String? notes,
  }) async {
    final id = const Uuid().v4();
    final now = nowUtc();
    await db.transaction(() async {
      await db.into(db.crops).insert(
            CropsCompanion.insert(
              id: id,
              farmId: farmId,
              name: name.trim(),
              variety: Value(_clean(variety)),
              areaHectares: Value(areaHectares),
              plantedOn: Value(plantedOn?.toUtc()),
              expectedHarvestOn: Value(expectedHarvestOn?.toUtc()),
              status: Value(status),
              notes: Value(_clean(notes)),
              createdAt: now,
              updatedAt: now,
            ),
          );
      final row = await getCrop(id);
      await _queue.enqueue(
        entityType: 'crop',
        entityId: id,
        operation: 'upsert',
        data: _queue.cropPayload(row!),
        updatedAt: now,
      );
    });
    return id;
  }

  Future<void> updateCrop(
    String id, {
    required String name,
    String? variety,
    double? areaHectares,
    DateTime? plantedOn,
    DateTime? expectedHarvestOn,
    String status = 'growing',
    String? notes,
  }) async {
    await db.transaction(() async {
      final existing = await getCrop(id);
      if (existing == null) throw StateError('Crop not found');
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.crops)..where((t) => t.id.equals(id))).write(
        CropsCompanion(
          name: Value(name.trim()),
          variety: Value(_clean(variety)),
          areaHectares: Value(areaHectares),
          plantedOn: Value(plantedOn?.toUtc()),
          expectedHarvestOn: Value(expectedHarvestOn?.toUtc()),
          status: Value(status),
          notes: Value(_clean(notes)),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getCrop(id);
      await _queue.enqueue(
        entityType: 'crop',
        entityId: id,
        operation: 'upsert',
        data: _queue.cropPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  Future<void> deleteCrop(String id) async {
    await db.transaction(() async {
      final existing = await getCrop(id);
      if (existing == null) return;
      final now = bumpTimestamp(existing.updatedAt);
      await (db.update(db.crops)..where((t) => t.id.equals(id))).write(
        CropsCompanion(
          deleted: const Value(true),
          updatedAt: Value(now),
          syncState: const Value(SyncStates.pending),
        ),
      );
      await _queue.enqueueDelete(entityType: 'crop', entityId: id, updatedAt: now);
    });
  }

  // ------------------------------------------------------------- Activities

  Stream<List<ActivityRow>> watchActivities({String? farmId, int limit = 200}) {
    final query = db.select(db.activities)
      ..where((t) => t.deleted.equals(false))
      ..orderBy([
        (t) => OrderingTerm.desc(t.performedAt),
        (t) => OrderingTerm.desc(t.createdAt),
      ])
      ..limit(limit);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.watch();
  }

  Future<List<ActivityRow>> getActivities({String? farmId, int limit = 200}) {
    final query = db.select(db.activities)
      ..where((t) => t.deleted.equals(false))
      ..orderBy([(t) => OrderingTerm.desc(t.performedAt)])
      ..limit(limit);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.get();
  }

  Future<ActivityRow?> getActivity(String id) async {
    final row = await (db.select(db.activities)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || row.deleted) return null;
    return row;
  }

  Future<String> createActivity({
    required String farmId,
    String? cropId,
    required String type,
    required String title,
    String? notes,
    DateTime? performedAt,
  }) async {
    final id = const Uuid().v4();
    final now = nowUtc();
    final performed = (performedAt ?? now).toUtc();
    await db.transaction(() async {
      await db.into(db.activities).insert(
            ActivitiesCompanion.insert(
              id: id,
              farmId: farmId,
              cropId: Value(cropId),
              type: type,
              title: title.trim(),
              notes: Value(_clean(notes)),
              performedAt: performed,
              createdAt: now,
              updatedAt: now,
            ),
          );
      final row = await getActivity(id);
      await _queue.enqueue(
        entityType: 'activity',
        entityId: id,
        operation: 'upsert',
        data: _queue.activityPayload(row!),
        updatedAt: now,
      );
    });
    return id;
  }

  Future<void> updateActivity(
    String id, {
    required String farmId,
    String? cropId,
    required String type,
    required String title,
    String? notes,
    DateTime? performedAt,
  }) async {
    await db.transaction(() async {
      final existing = await getActivity(id);
      if (existing == null) throw StateError('Activity not found');
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.activities)..where((t) => t.id.equals(id))).write(
        ActivitiesCompanion(
          farmId: Value(farmId),
          cropId: Value(cropId),
          type: Value(type),
          title: Value(title.trim()),
          notes: Value(_clean(notes)),
          performedAt: Value((performedAt ?? existing.performedAt).toUtc()),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getActivity(id);
      await _queue.enqueue(
        entityType: 'activity',
        entityId: id,
        operation: 'upsert',
        data: _queue.activityPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  Future<void> deleteActivity(String id) async {
    await db.transaction(() async {
      final existing = await getActivity(id);
      if (existing == null) return;
      final now = bumpTimestamp(existing.updatedAt);
      await (db.update(db.activities)..where((t) => t.id.equals(id))).write(
        ActivitiesCompanion(
          deleted: const Value(true),
          updatedAt: Value(now),
          syncState: const Value(SyncStates.pending),
        ),
      );
      await _queue.enqueueDelete(entityType: 'activity', entityId: id, updatedAt: now);
    });
  }

  static String? _clean(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}
