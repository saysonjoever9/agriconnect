import 'dart:convert';

import 'package:agriconnect_ai/core/utils/time_utils.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/conflict_repository.dart';
import 'package:agriconnect_ai/data/repositories/farm_repository.dart';
import 'package:agriconnect_ai/data/repositories/reminder_repository.dart';
import 'package:agriconnect_ai/data/sync/local_change_applier.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> farmRecord({
  required String id,
  required String name,
  required DateTime updatedAt,
  DateTime? createdAt,
  String? location,
  bool deleted = false,
}) =>
    {
      'id': id,
      'name': name,
      'location': location ?? 'Server Location',
      'latitude': 14.5,
      'longitude': 121.0,
      'size_hectares': 3.0,
      'notes': null,
      'deleted': deleted,
      'created_at': isoUtc(createdAt ?? updatedAt),
      'updated_at': isoUtc(updatedAt),
    };

void main() {
  late AppDatabase db;
  late FarmRepository farms;
  late ReminderRepository reminders;
  late LocalChangeApplier applier;
  late ConflictRepository conflicts;

  setUp(() {
    db = AppDatabase.memory();
    farms = FarmRepository(db);
    reminders = ReminderRepository(db);
    applier = LocalChangeApplier(db);
    conflicts = ConflictRepository(db, applier);
  });

  tearDown(() async {
    await db.close();
  });

  test('newer server record is applied and stored as synced', () async {
    final t = DateTime.utc(2026, 6, 1, 8);
    final outcome = await applier.applyServerRecord(
      'farm',
      farmRecord(id: 'srv-farm', name: 'Server Farm', updatedAt: t),
    );
    expect(outcome, ApplyOutcome.applied);
    final row = (await farms.getFarm('srv-farm'))!;
    expect(row.name, 'Server Farm');
    expect(row.location, 'Server Location');
    expect(row.sizeHectares, 3.0);
    expect(row.syncState, SyncStates.synced);
    expect(row.updatedAt, t);
    expect(await db.select(db.syncQueue).get(), isEmpty);
    expect(await db.select(db.syncConflicts).get(), isEmpty);
  });

  test('unknown entity types and records without ids are ignored', () async {
    expect(await applier.applyServerRecord('weather', {'id': 'x'}), ApplyOutcome.unchanged);
    expect(await applier.applyServerRecord('farm', {'name': 'no id'}), ApplyOutcome.unchanged);
  });

  test('never lets an older server copy overwrite a newer local record', () async {
    final id = await farms.createFarm(name: 'Local Newer');
    final local = (await farms.getFarm(id))!;

    final outcome = await applier.applyServerRecord(
      'farm',
      farmRecord(id: id, name: 'Stale Server', updatedAt: local.updatedAt.subtract(const Duration(minutes: 5))),
    );
    expect(outcome, ApplyOutcome.skippedOlderServer);
    expect((await farms.getFarm(id))!.name, 'Local Newer');
    expect((await farms.getFarm(id))!.syncState, SyncStates.pending);
    expect(await db.select(db.syncConflicts).get(), isEmpty);
  });

  test('equal timestamps are treated as already up to date', () async {
    final t = DateTime.utc(2026, 6, 1, 8);
    await applier.applyServerRecord('farm', farmRecord(id: 'f1', name: 'First', updatedAt: t));
    final outcome = await applier.applyServerRecord(
      'farm',
      farmRecord(id: 'f1', name: 'Second name same time', updatedAt: t),
    );
    expect(outcome, ApplyOutcome.unchanged);
    expect((await farms.getFarm('f1'))!.name, 'First');
  });

  test('a pending local edit newer than the server copy is preserved (no conflict)', () async {
    final id = await farms.createFarm(name: 'Pending Local');
    final local = (await farms.getFarm(id))!;

    final outcome = await applier.applyServerRecord(
      'farm',
      farmRecord(id: id, name: 'Older Server', updatedAt: local.updatedAt.subtract(const Duration(seconds: 30))),
    );
    expect(outcome, ApplyOutcome.skippedOlderServer);
    expect((await farms.getFarm(id))!.name, 'Pending Local');
    expect((await db.select(db.syncQueue).get()).single.entityId, id);
    expect(await db.select(db.syncConflicts).get(), isEmpty);
  });

  test('a newer server copy wins over a pending local edit and preserves the local payload as a conflict', () async {
    final id = await farms.createFarm(name: 'Pending Local', notes: 'local note');
    final serverTime = (await farms.getFarm(id))!.updatedAt.add(const Duration(hours: 1));

    final outcome = await applier.applyServerRecord(
      'farm',
      farmRecord(id: id, name: 'Newer Server', updatedAt: serverTime),
    );
    expect(outcome, ApplyOutcome.conflictBackedUp);
    final row = (await farms.getFarm(id))!;
    expect(row.name, 'Newer Server');
    expect(row.syncState, SyncStates.synced);
    expect(await db.select(db.syncQueue).get(), isEmpty, reason: 'queue row replaced by conflict record');

    final saved = (await conflicts.getConflicts()).single;
    expect(saved.id, 'farm_$id');
    expect(saved.entityType, 'farm');
    expect(saved.entityId, id);
    final localPayload = jsonDecode(saved.localPayload) as Map<String, dynamic>;
    expect(localPayload['name'], 'Pending Local');
    expect(localPayload['notes'], 'local note');
    final serverPayload = jsonDecode(saved.serverPayload) as Map<String, dynamic>;
    expect(serverPayload['name'], 'Newer Server');
  });

  test('Keep server simply discards the saved conflict; Re-apply mine restores and re-queues the local edit', () async {
    final id = await farms.createFarm(name: 'My Offline Edit');
    final localTime = (await farms.getFarm(id))!.updatedAt;
    final serverTime = localTime.add(const Duration(hours: 2));
    await applier.applyServerRecord('farm', farmRecord(id: id, name: 'Server Edit', updatedAt: serverTime));
    final saved = (await conflicts.getConflicts()).single;

    // Keep server
    final otherId = await farms.createFarm(name: 'Second Local');
    final serverTime2 = (await farms.getFarm(otherId))!.updatedAt.add(const Duration(hours: 2));
    await applier.applyServerRecord('farm', farmRecord(id: otherId, name: 'Second Server', updatedAt: serverTime2));
    await conflicts.keepServer('farm_$otherId');
    expect(await conflicts.getConflict('farm_$otherId'), isNull);
    expect((await farms.getFarm(otherId))!.name, 'Second Server');
    expect(await db.select(db.syncQueue).get(), isEmpty);

    // Re-apply mine
    expect(await conflicts.reapplyMine(saved.id), isTrue);
    expect(await conflicts.getConflict(saved.id), isNull);
    final restored = (await farms.getFarm(id))!;
    expect(restored.name, 'My Offline Edit');
    expect(restored.syncState, SyncStates.pending);
    expect(restored.updatedAt.isAfter(serverTime), isTrue, reason: 're-applied edit gets a strictly newer timestamp');

    final queue = await db.select(db.syncQueue).get();
    expect(queue, hasLength(1));
    expect(queue.single.entityType, 'farm');
    expect(queue.single.entityId, id);
    expect(queue.single.operation, 'upsert');
    expect(queue.single.payloadUpdatedAt, restored.updatedAt);
    final payload = jsonDecode(queue.single.payload) as Map<String, dynamic>;
    expect(payload['name'], 'My Offline Edit');
  });

  test('reapplyMine returns false for missing conflict or malformed payload', () async {
    expect(await conflicts.reapplyMine('missing'), isFalse);
    expect(await applier.reapplyLocalPayload(entityType: 'farm', localPayload: 'not json'), isFalse);
    expect(await applier.reapplyLocalPayload(entityType: 'farm', localPayload: '{"name":"no id"}'), isFalse);
    expect(await applier.reapplyLocalPayload(entityType: 'unknown', localPayload: '{"id":"x"}'), isFalse);
  });

  test('re-applying a locally deleted farm recreates the farm tombstone and child tombstones', () async {
    final farmId = await farms.createFarm(name: 'Doomed Farm');
    final cropId = await farms.createCrop(farmId: farmId, name: 'Rice');
    // Simulate the conflict copy being a deletion payload.
    final now = (await farms.getFarm(farmId))!.updatedAt.add(const Duration(hours: 1));
    await applier.applyServerRecord('farm', farmRecord(id: farmId, name: 'Restored By Server', updatedAt: now));
    final deletePayload = jsonEncode({'id': farmId, 'updated_at': isoUtc(now)});

    final ok = await applier.reapplyLocalPayload(entityType: 'farm', localPayload: deletePayload);
    expect(ok, isTrue);
    final farmRow = await (db.select(db.farms)..where((t) => t.id.equals(farmId))).getSingle();
    expect(farmRow.deleted, isTrue);
    final cropRow = await (db.select(db.crops)..where((t) => t.id.equals(cropId))).getSingle();
    expect(cropRow.deleted, isTrue);

    final queue = await db.select(db.syncQueue).get();
    final farmOp = queue.firstWhere((r) => r.entityType == 'farm');
    final cropOp = queue.firstWhere((r) => r.entityType == 'crop');
    expect(farmOp.operation, 'delete');
    expect(cropOp.operation, 'delete');
    expect(farmOp.payloadUpdatedAt.isAfter(now), isTrue);
    expect(cropOp.payloadUpdatedAt.isAfter(farmOp.payloadUpdatedAt) || cropOp.payloadUpdatedAt.isAtSameMomentAs(farmOp.payloadUpdatedAt), isTrue);
  });

  test('detection pulls never overwrite local-only fields (photo path, analysis state)', () async {
    final captured = DateTime.utc(2026, 6, 1, 7);
    await db.into(db.detections).insert(
          DetectionsCompanion.insert(
            id: 'det-1',
            farmId: const Value('farm-1'),
            cropSelected: const Value('Tomato'),
            diseaseKey: 'tomato_blight',
            diseaseName: 'Tomato late blight',
            confidence: const Value(0.88),
            imagePath: '/local/images/leaf.jpg',
            capturedAt: captured,
            createdAt: captured,
            updatedAt: captured,
            syncState: const Value(SyncStates.synced),
            analysisState: const Value(AnalysisStates.completed),
            imageUploadState: const Value(ImageUploadStates.pending),
          ),
        );
    final serverTime = captured.add(const Duration(minutes: 5));
    final outcome = await applier.applyServerRecord('detection', {
      'id': 'det-1',
      'farm_id': 'farm-1',
      'crop_selected': 'Tomato',
      'crop_predicted': 'Tomato',
      'disease_key': 'tomato_early_blight',
      'disease_name': 'Tomato early blight',
      'confidence': 0.77,
      'uncertain': false,
      'source': 'cloud',
      'model_version': 'server-v1',
      'image_url': '/uploads/detections/server.jpg',
      'notes': 'from server',
      'captured_at': isoUtc(captured),
      'created_at': isoUtc(captured),
      'updated_at': isoUtc(serverTime),
      'deleted': false,
    });
    expect(outcome, ApplyOutcome.applied);
    final row = await (db.select(db.detections)..where((t) => t.id.equals('det-1'))).getSingle();
    expect(row.diseaseKey, 'tomato_early_blight');
    expect(row.cropPredicted, 'Tomato');
    expect(row.source, 'cloud');
    expect(row.imagePath, '/local/images/leaf.jpg', reason: 'local photo path is kept');
    expect(row.analysisState, AnalysisStates.completed);
    expect(row.remoteImageUrl, '/uploads/detections/server.jpg');
    expect(row.imageUploadState, ImageUploadStates.uploaded);
    expect(row.notes, 'from server');
  });

  test('a farm tombstone from the server cascades local hidden state to children', () async {
    final farmId = await farms.createFarm(name: 'Shared Farm');
    final cropId = await farms.createCrop(farmId: farmId, name: 'Corn');
    final activityId = await farms.createActivity(farmId: farmId, cropId: cropId, type: 'weeding', title: 'Weed');
    final reminderId = await reminders.createReminder(
      farmId: farmId,
      title: 'Fertilize',
      dueAt: DateTime.now().toUtc().add(const Duration(days: 1)),
    );
    final serverTime = DateTime.now().toUtc().add(const Duration(hours: 1));

    final outcome = await applier.applyServerRecord(
      'farm',
      farmRecord(id: farmId, name: 'Shared Farm', updatedAt: serverTime, deleted: true),
    );
    expect(outcome, ApplyOutcome.conflictBackedUp);
    expect(await farms.getFarms(), isEmpty);
    expect(await farms.getCrops(farmId: farmId), isEmpty);
    expect(await farms.getActivities(farmId: farmId), isEmpty);
    expect(await reminders.getReminders(), isEmpty);
    final cropRow = await (db.select(db.crops)..where((t) => t.id.equals(cropId))).getSingle();
    final activityRow = await (db.select(db.activities)..where((t) => t.id.equals(activityId))).getSingle();
    final reminderRow = await (db.select(db.reminders)..where((t) => t.id.equals(reminderId))).getSingle();
    expect(cropRow.deleted, isTrue);
    expect(activityRow.deleted, isTrue);
    expect(reminderRow.deleted, isTrue);
    expect(reminderRow.completed, isTrue);
  });

  test('a reminder tombstone from the server clears the device-local notification id and schedules nothing', () async {
    final id = await reminders.createReminder(
      title: 'Check pump',
      dueAt: DateTime.now().toUtc().add(const Duration(days: 1)),
    );
    await reminders.setNotificationId(id, 4242);
    final local = (await reminders.getReminder(id))!;
    final serverTime = local.updatedAt.add(const Duration(minutes: 10));
    await applier.applyServerRecord('reminder', {
      'id': id,
      'farm_id': null,
      'title': 'Check pump',
      'notes': null,
      'due_at': isoUtc(local.dueAt),
      'completed': true,
      'completed_at': isoUtc(serverTime),
      'created_at': isoUtc(local.createdAt),
      'updated_at': isoUtc(serverTime),
      'deleted': true,
    });
    final row = await (db.select(db.reminders)..where((t) => t.id.equals(id))).getSingle();
    expect(row.deleted, isTrue);
    expect(row.completed, isTrue);
    expect(row.notificationId, isNull);
  });
}
