import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import '../repositories/sync_queue_writer.dart';

enum ApplyOutcome { applied, unchanged, skippedOlderServer, conflictBackedUp }

/// Applies records coming from the server (pull or conflict resolution) to the
/// local Drift database.
///
/// Rules:
///  * Never overwrite a local, queued edit that is newer than the server copy.
///  * If the server copy is newer than a queued local edit, keep the local
///    payload in `sync_conflicts` and apply the server record.
///  * Never overwrite local-only detection fields (file path, analysis state,
///    upload state).
class LocalChangeApplier {
  LocalChangeApplier(this.db) : _queue = SyncQueueWriter(db);

  final AppDatabase db;
  final SyncQueueWriter _queue;

  static const _entityTypes = ['farm', 'crop', 'activity', 'reminder', 'detection'];

  // ------------------------------------------------------------------ Queries

  Future<SyncQueueRow?> queueRowFor(String entityType, String entityId) {
    return (db.select(db.syncQueue)
          ..where((t) => t.entityType.equals(entityType) & t.entityId.equals(entityId)))
        .getSingleOrNull();
  }

  Future<DateTime?> localUpdatedAt(String entityType, String entityId) async {
    switch (entityType) {
      case 'farm':
        final row = await (db.select(db.farms)..where((t) => t.id.equals(entityId))).getSingleOrNull();
        return row?.updatedAt;
      case 'crop':
        final row = await (db.select(db.crops)..where((t) => t.id.equals(entityId))).getSingleOrNull();
        return row?.updatedAt;
      case 'activity':
        final row = await (db.select(db.activities)..where((t) => t.id.equals(entityId))).getSingleOrNull();
        return row?.updatedAt;
      case 'reminder':
        final row = await (db.select(db.reminders)..where((t) => t.id.equals(entityId))).getSingleOrNull();
        return row?.updatedAt;
      case 'detection':
        final row = await (db.select(db.detections)..where((t) => t.id.equals(entityId))).getSingleOrNull();
        return row?.updatedAt;
      default:
        return null;
    }
  }

  Future<bool> _localExists(String entityType, String entityId) async {
    return await localUpdatedAt(entityType, entityId) != null;
  }

  // -------------------------------------------------------- Server -> local

  Future<ApplyOutcome> applyServerRecord(String entityType, Map<String, dynamic> record) async {
    if (!_entityTypes.contains(entityType)) return ApplyOutcome.unchanged;
    final entityId = record['id'] as String?;
    if (entityId == null) return ApplyOutcome.unchanged;
    final serverUpdated = parseUtc(record['updated_at']) ?? nowUtc();
    final localUpdated = await localUpdatedAt(entityType, entityId);
    final pending = await queueRowFor(entityType, entityId);

    if (pending != null) {
      if (localUpdated != null && localUpdated.isAfter(serverUpdated)) {
        // The local queued revision is newer; it will be pushed later. Do not
        // let an older server copy overwrite it.
        return ApplyOutcome.skippedOlderServer;
      }
      // The server has a newer revision than our queued edit. Preserve the
      // local edit as a conflict copy, then accept the server record.
      await _saveConflict(
        entityType: entityType,
        entityId: entityId,
        localPayload: pending.payload,
        serverRecord: record,
      );
      await (db.delete(db.syncQueue)..where((t) => t.id.equals(pending.id))).go();
      await _writeEntity(entityType, record, syncState: SyncStates.synced);
      return ApplyOutcome.conflictBackedUp;
    }

    if (localUpdated != null) {
      if (localUpdated.isAfter(serverUpdated)) return ApplyOutcome.skippedOlderServer;
      if (localUpdated.isAtSameMomentAs(serverUpdated)) return ApplyOutcome.unchanged;
    }
    await _writeEntity(entityType, record, syncState: SyncStates.synced);
    return ApplyOutcome.applied;
  }

  Future<void> _saveConflict({
    required String entityType,
    required String entityId,
    required String localPayload,
    required Map<String, dynamic> serverRecord,
  }) async {
    final id = '${entityType}_$entityId';
    await db.into(db.syncConflicts).insertOnConflictUpdate(
          SyncConflictsCompanion.insert(
            id: id,
            entityType: entityType,
            entityId: entityId,
            localPayload: localPayload,
            serverPayload: jsonEncode(serverRecord),
            detectedAt: nowUtc(),
          ),
        );
  }

  Future<void> _writeEntity(
    String entityType,
    Map<String, dynamic> rec, {
    required String syncState,
    String? syncError,
    bool forceUpsert = false,
  }) async {
    final id = rec['id'] as String;
    final now = nowUtc();
    final updatedAt = parseUtc(rec['updated_at']) ?? now;
    final createdAt = parseUtc(rec['created_at']) ?? updatedAt;
    final deleted = !forceUpsert && (rec['deleted'] as bool? ?? false);

    switch (entityType) {
      case 'farm':
        await db.into(db.farms).insertOnConflictUpdate(
              FarmsCompanion(
                id: Value(id),
                name: Value((rec['name'] as String?) ?? 'Farm'),
                location: Value(rec['location'] as String?),
                latitude: Value((rec['latitude'] as num?)?.toDouble()),
                longitude: Value((rec['longitude'] as num?)?.toDouble()),
                sizeHectares: Value((rec['size_hectares'] as num?)?.toDouble()),
                notes: Value(rec['notes'] as String?),
                createdAt: Value(createdAt),
                updatedAt: Value(updatedAt),
                deleted: Value(deleted),
                syncState: Value(syncState),
                syncError: Value(syncError),
              ),
            );
        if (deleted) {
          await _cascadeFarmDeletedLocal(id, updatedAt);
        }
        break;
      case 'crop':
        await db.into(db.crops).insertOnConflictUpdate(
              CropsCompanion(
                id: Value(id),
                farmId: Value((rec['farm_id'] as String?) ?? ''),
                name: Value((rec['name'] as String?) ?? 'Crop'),
                variety: Value(rec['variety'] as String?),
                areaHectares: Value((rec['area_hectares'] as num?)?.toDouble()),
                plantedOn: Value(parseDateOnly(rec['planted_on'])),
                expectedHarvestOn: Value(parseDateOnly(rec['expected_harvest_on'])),
                status: Value((rec['status'] as String?) ?? 'growing'),
                notes: Value(rec['notes'] as String?),
                createdAt: Value(createdAt),
                updatedAt: Value(updatedAt),
                deleted: Value(deleted),
                syncState: Value(syncState),
                syncError: Value(syncError),
              ),
            );
        break;
      case 'activity':
        await db.into(db.activities).insertOnConflictUpdate(
              ActivitiesCompanion(
                id: Value(id),
                farmId: Value((rec['farm_id'] as String?) ?? ''),
                cropId: Value(rec['crop_id'] as String?),
                type: Value((rec['type'] as String?) ?? 'other'),
                title: Value((rec['title'] as String?) ?? 'Activity'),
                notes: Value(rec['notes'] as String?),
                performedAt: Value(parseUtc(rec['performed_at']) ?? updatedAt),
                createdAt: Value(createdAt),
                updatedAt: Value(updatedAt),
                deleted: Value(deleted),
                syncState: Value(syncState),
                syncError: Value(syncError),
              ),
            );
        break;
      case 'reminder':
        await db.into(db.reminders).insertOnConflictUpdate(
              RemindersCompanion(
                id: Value(id),
                farmId: Value(rec['farm_id'] as String?),
                title: Value((rec['title'] as String?) ?? 'Reminder'),
                notes: Value(rec['notes'] as String?),
                dueAt: Value(parseUtc(rec['due_at']) ?? updatedAt),
                completed: Value(rec['completed'] as bool? ?? false),
                completedAt: Value(parseUtc(rec['completed_at'])),
                createdAt: Value(createdAt),
                updatedAt: Value(updatedAt),
                deleted: Value(deleted),
                syncState: Value(syncState),
                syncError: Value(syncError),
              ),
            );
        if (deleted) await _cancelReminderLocal(id, updatedAt);
        break;
      case 'detection':
        final existing = await (db.select(db.detections)..where((t) => t.id.equals(id))).getSingleOrNull();
        final remoteUrl = rec['image_url'] as String?;
        final uploadState = remoteUrl != null
            ? ImageUploadStates.uploaded
            : (existing?.imageUploadState ?? ImageUploadStates.disabled);
        await db.into(db.detections).insertOnConflictUpdate(
              DetectionsCompanion(
                id: Value(id),
                farmId: Value(rec['farm_id'] as String?),
                cropSelected: Value(rec['crop_selected'] as String?),
                cropPredicted: Value(rec['crop_predicted'] as String?),
                diseaseKey: Value((rec['disease_key'] as String?) ?? 'uncertain'),
                diseaseName: Value((rec['disease_name'] as String?) ?? 'Uncertain result'),
                confidence: Value((rec['confidence'] as num?)?.toDouble() ?? 0),
                uncertain: Value(rec['uncertain'] as bool? ?? false),
                source: Value((rec['source'] as String?) ?? 'cloud'),
                modelVersion: Value(rec['model_version'] as String?),
                // Local-only fields are never replaced by server values.
                imagePath: Value(existing?.imagePath ?? ''),
                remoteImageUrl: Value(remoteUrl),
                notes: Value(rec['notes'] as String?),
                capturedAt: Value(parseUtc(rec['captured_at']) ?? updatedAt),
                createdAt: Value(createdAt),
                updatedAt: Value(updatedAt),
                deleted: Value(deleted),
                syncState: Value(syncState),
                syncError: Value(syncError),
                analysisState: Value(existing?.analysisState ?? AnalysisStates.completed),
                analysisError: Value(existing?.analysisError),
                imageUploadState: Value(uploadState),
              ),
            );
        break;
    }
  }

  Future<void> _cascadeFarmDeletedLocal(String farmId, DateTime serverUpdated) async {
    // The server tombstone covers the farm; hide dependents locally as well so
    // nothing dangles if their own tombstones have not arrived yet. The other
    // device's cascade will send those tombstones through pull.
    final crops = await (db.select(db.crops)
          ..where((t) => t.farmId.equals(farmId) & t.deleted.equals(false)))
        .get();
    for (final crop in crops) {
      final ts = crop.updatedAt.isAfter(serverUpdated) ? crop.updatedAt : serverUpdated;
      await (db.update(db.crops)..where((t) => t.id.equals(crop.id))).write(
        CropsCompanion(deleted: const Value(true), updatedAt: Value(ts)),
      );
    }
    final activities = await (db.select(db.activities)
          ..where((t) => t.farmId.equals(farmId) & t.deleted.equals(false)))
        .get();
    for (final activity in activities) {
      final ts = activity.updatedAt.isAfter(serverUpdated) ? activity.updatedAt : serverUpdated;
      await (db.update(db.activities)..where((t) => t.id.equals(activity.id))).write(
        ActivitiesCompanion(deleted: const Value(true), updatedAt: Value(ts)),
      );
    }
    final reminders = await (db.select(db.reminders)
          ..where((t) => t.farmId.equals(farmId) & t.deleted.equals(false)))
        .get();
    for (final reminder in reminders) {
      final ts = reminder.updatedAt.isAfter(serverUpdated) ? reminder.updatedAt : serverUpdated;
      await (db.update(db.reminders)..where((t) => t.id.equals(reminder.id))).write(
        RemindersCompanion(
          deleted: const Value(true),
          completed: const Value(true),
          updatedAt: Value(ts),
        ),
      );
    }
  }

  Future<void> _cancelReminderLocal(String reminderId, DateTime updatedAt) async {
    // Notification ids are device-local; clearing one prevents a stale alarm.
    final row = await (db.select(db.reminders)..where((t) => t.id.equals(reminderId))).getSingleOrNull();
    if (row == null) return;
    if (row.notificationId != null) {
      await (db.update(db.reminders)..where((t) => t.id.equals(reminderId))).write(
        const RemindersCompanion(notificationId: Value(null)),
      );
    }
    // The value timestamp is already stored; parameter kept for symmetry.
    assert(updatedAt.isUtc);
  }

  // -------------------------------------------------------- Conflict replay

  Future<bool> reapplyLocalPayload({required String entityType, required String localPayload}) async {
    if (!_entityTypes.contains(entityType)) return false;
    Map<String, dynamic> data;
    try {
      data = jsonDecode(localPayload) as Map<String, dynamic>;
    } catch (_) {
      return false;
    }
    final id = data['id'] as String?;
    if (id == null) return false;
    final originalUpdated = parseUtc(data['updated_at']) ?? nowUtc();
    final existingUpdated = await localUpdatedAt(entityType, id);
    var base = originalUpdated;
    if (existingUpdated != null && existingUpdated.isAfter(base)) base = existingUpdated;
    final newUpdated = bumpTimestamp(base);

    final isDelete = !_payloadHasFields(entityType, data);
    if (isDelete) {
      await _reapplyDelete(entityType, id, newUpdated);
      return true;
    }

    final record = Map<String, dynamic>.from(data)
      ..['updated_at'] = isoUtc(newUpdated)
      ..['created_at'] = isoUtc(parseUtc(data['created_at']) ?? newUpdated)
      ..['deleted'] = false;
    if (entityType == 'farm' || entityType == 'crop' || entityType == 'activity') {
      // Nothing extra: payload already carries every field.
    }
    await _writeEntity(
      entityType,
      record,
      syncState: SyncStates.pending,
      forceUpsert: true,
    );
    final row = await _rowFor(entityType, id);
    if (row == null) return false;
    await _queue.enqueue(
      entityType: entityType,
      entityId: id,
      operation: 'upsert',
      data: _queue.payloadFor(entityType, row),
      updatedAt: newUpdated,
    );
    return true;
  }

  bool _payloadHasFields(String entityType, Map<String, dynamic> data) {
    switch (entityType) {
      case 'farm':
        return data.containsKey('name');
      case 'crop':
        return data.containsKey('farm_id');
      case 'activity':
        return data.containsKey('farm_id');
      case 'reminder':
        return data.containsKey('title');
      case 'detection':
        return data.containsKey('disease_key');
      default:
        return false;
    }
  }

  Future<void> _reapplyDelete(String entityType, String id, DateTime newUpdated) async {
    final exists = await _localExists(entityType, id);
    if (entityType == 'farm' && exists) {
      // Re-applying a farm deletion cascades fresh tombstones for children so
      // they do not resurrect as orphans on the server.
      await (db.update(db.farms)..where((t) => t.id.equals(id))).write(
        FarmsCompanion(
          deleted: const Value(true),
          updatedAt: Value(newUpdated),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      await _queue.enqueueDelete(entityType: 'farm', entityId: id, updatedAt: newUpdated);
      await _enqueueChildTombstones(id, newUpdated);
      return;
    }
    switch (entityType) {
      case 'farm':
        await db.into(db.farms).insertOnConflictUpdate(FarmsCompanion(
          id: Value(id),
          name: const Value('Farm'),
          createdAt: Value(newUpdated),
          updatedAt: Value(newUpdated),
          deleted: const Value(true),
          syncState: const Value(SyncStates.pending),
        ));
        break;
      case 'crop':
        if (exists) {
          await (db.update(db.crops)..where((t) => t.id.equals(id))).write(
            CropsCompanion(
              deleted: const Value(true),
              updatedAt: Value(newUpdated),
              syncState: const Value(SyncStates.pending),
              syncError: const Value(null),
            ),
          );
        }
        break;
      case 'activity':
        if (exists) {
          await (db.update(db.activities)..where((t) => t.id.equals(id))).write(
            ActivitiesCompanion(
              deleted: const Value(true),
              updatedAt: Value(newUpdated),
              syncState: const Value(SyncStates.pending),
              syncError: const Value(null),
            ),
          );
        }
        break;
      case 'reminder':
        if (exists) {
          await (db.update(db.reminders)..where((t) => t.id.equals(id))).write(
            RemindersCompanion(
              deleted: const Value(true),
              completed: const Value(true),
              updatedAt: Value(newUpdated),
              syncState: const Value(SyncStates.pending),
              syncError: const Value(null),
            ),
          );
        }
        break;
      case 'detection':
        if (exists) {
          await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
            DetectionsCompanion(
              deleted: const Value(true),
              updatedAt: Value(newUpdated),
              syncState: const Value(SyncStates.pending),
              syncError: const Value(null),
            ),
          );
        }
        break;
    }
    await _queue.enqueueDelete(entityType: entityType, entityId: id, updatedAt: newUpdated);
  }

  Future<void> _enqueueChildTombstones(String farmId, DateTime base) async {
    final crops = await (db.select(db.crops)
          ..where((t) => t.farmId.equals(farmId) & t.deleted.equals(false)))
        .get();
    for (final crop in crops) {
      final ts = bumpTimestamp(crop.updatedAt.isAfter(base) ? crop.updatedAt : base);
      await (db.update(db.crops)..where((t) => t.id.equals(crop.id))).write(
        CropsCompanion(
          deleted: const Value(true),
          updatedAt: Value(ts),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      await _queue.enqueueDelete(entityType: 'crop', entityId: crop.id, updatedAt: ts);
    }
    final activities = await (db.select(db.activities)
          ..where((t) => t.farmId.equals(farmId) & t.deleted.equals(false)))
        .get();
    for (final activity in activities) {
      final ts = bumpTimestamp(activity.updatedAt.isAfter(base) ? activity.updatedAt : base);
      await (db.update(db.activities)..where((t) => t.id.equals(activity.id))).write(
        ActivitiesCompanion(
          deleted: const Value(true),
          updatedAt: Value(ts),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      await _queue.enqueueDelete(entityType: 'activity', entityId: activity.id, updatedAt: ts);
    }
    final reminders = await (db.select(db.reminders)
          ..where((t) => t.farmId.equals(farmId) & t.deleted.equals(false)))
        .get();
    for (final reminder in reminders) {
      final ts = bumpTimestamp(reminder.updatedAt.isAfter(base) ? reminder.updatedAt : base);
      await (db.update(db.reminders)..where((t) => t.id.equals(reminder.id))).write(
        RemindersCompanion(
          deleted: const Value(true),
          completed: const Value(true),
          updatedAt: Value(ts),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      await _queue.enqueueDelete(entityType: 'reminder', entityId: reminder.id, updatedAt: ts);
    }
  }

  Future<Object?> _rowFor(String entityType, String id) async {
    switch (entityType) {
      case 'farm':
        return (db.select(db.farms)..where((t) => t.id.equals(id))).getSingleOrNull();
      case 'crop':
        return (db.select(db.crops)..where((t) => t.id.equals(id))).getSingleOrNull();
      case 'activity':
        return (db.select(db.activities)..where((t) => t.id.equals(id))).getSingleOrNull();
      case 'reminder':
        return (db.select(db.reminders)..where((t) => t.id.equals(id))).getSingleOrNull();
      case 'detection':
        return (db.select(db.detections)..where((t) => t.id.equals(id))).getSingleOrNull();
      default:
        return null;
    }
  }
}
