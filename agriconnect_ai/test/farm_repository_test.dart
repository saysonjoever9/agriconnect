import 'dart:convert';
import 'dart:io';

import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/farm_repository.dart';
import 'package:agriconnect_ai/data/repositories/reminder_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FarmRepository farms;

  setUp(() {
    db = AppDatabase.memory();
    farms = FarmRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('creating a farm works offline, sets pending state, and queues an upsert', () async {
    final id = await farms.createFarm(
      name: '  Riverside Farm  ',
      location: ' Nueva Ecija ',
      latitude: 15.5,
      longitude: 120.9,
      sizeHectares: 2.5,
      notes: '  ',
    );

    final farm = await farms.getFarm(id);
    expect(farm, isNotNull);
    expect(farm!.name, 'Riverside Farm');
    expect(farm.location, 'Nueva Ecija');
    expect(farm.sizeHectares, 2.5);
    expect(farm.notes, isNull, reason: 'blank optional fields are stored as null');
    expect(farm.syncState, SyncStates.pending);
    expect(farm.deleted, isFalse);
    expect(farm.updatedAt.isUtc, isTrue);

    final queue = await db.select(db.syncQueue).get();
    expect(queue, hasLength(1));
    final op = queue.single;
    expect(op.entityType, 'farm');
    expect(op.entityId, id);
    expect(op.operation, 'upsert');
    expect(op.attempts, 0);
    expect(op.payloadUpdatedAt, farm.updatedAt);
    final payload = jsonDecode(op.payload) as Map<String, dynamic>;
    expect(payload['id'], id);
    expect(payload['name'], 'Riverside Farm');
    expect(payload['location'], 'Nueva Ecija');
    expect(payload['size_hectares'], 2.5);
    expect(payload['created_at'], isA<String>());
    expect(payload['updated_at'], isA<String>());
  });

  test('rapid edits coalesce into one queue row with a newer timestamp and fresh operation id', () async {
    final id = await farms.createFarm(name: 'Farm A');
    final firstQueue = (await db.select(db.syncQueue).get()).single;

    await farms.updateFarm(id, name: 'Farm B', location: 'Pampanga');
    final secondQueue = (await db.select(db.syncQueue).get()).single;
    await farms.updateFarm(id, name: 'Farm C');

    final queue = await db.select(db.syncQueue).get();
    expect(queue, hasLength(1), reason: 'one coalesced operation per record');
    final op = queue.single;
    expect(op.id, isNot(firstQueue.id), reason: 'changed payload gets a fresh idempotency key');
    expect(op.id, isNot(secondQueue.id));
    expect(op.createdAt, firstQueue.createdAt, reason: 'original queue creation time is kept');
    expect(op.attempts, 0);

    final farm = (await farms.getFarm(id))!;
    expect(farm.name, 'Farm C');
    expect(farm.location, isNull);
    expect(farm.updatedAt.isAfter(firstQueue.payloadUpdatedAt), isTrue);
    expect(op.payloadUpdatedAt, farm.updatedAt);
    final payload = jsonDecode(op.payload) as Map<String, dynamic>;
    expect(payload['name'], 'Farm C');
  });

  test('updating a missing farm throws', () async {
    expect(() => farms.updateFarm('missing', name: 'Nope'), throwsStateError);
  });

  test('deleting a farm cascades local tombstones and queue deletes to children', () async {
    final reminders = ReminderRepository(db);
    final farmId = await farms.createFarm(name: 'Cascade Farm');
    final cropId = await farms.createCrop(
      farmId: farmId,
      name: 'Rice',
      variety: 'NSIC Rc 222',
      plantedOn: DateTime.utc(2026, 5, 1),
    );
    final activityId = await farms.createActivity(
      farmId: farmId,
      cropId: cropId,
      type: 'fertilizer',
      title: 'Apply urea',
    );
    final reminderId = await reminders.createReminder(
      farmId: farmId,
      title: 'Check irrigation',
      dueAt: DateTime.now().toUtc().add(const Duration(days: 2)),
    );

    await farms.deleteFarm(farmId);

    expect(await farms.getFarms(), isEmpty);
    expect(await farms.getCrops(), isEmpty);
    expect(await farms.getActivities(), isEmpty);
    expect(await reminders.getReminders(), isEmpty);

    expect((await farms.getFarm(farmId)), isNull);
    final farmRow = await (db.select(db.farms)..where((t) => t.id.equals(farmId))).getSingle();
    expect(farmRow.deleted, isTrue);
    final cropRow = await (db.select(db.crops)..where((t) => t.id.equals(cropId))).getSingle();
    expect(cropRow.deleted, isTrue);
    final activityRow = await (db.select(db.activities)..where((t) => t.id.equals(activityId))).getSingle();
    expect(activityRow.deleted, isTrue);
    final reminderRow = await (db.select(db.reminders)..where((t) => t.id.equals(reminderId))).getSingle();
    expect(reminderRow.deleted, isTrue);
    expect(reminderRow.completed, isTrue);

    final queue = await db.select(db.syncQueue).get();
    expect(queue, hasLength(4));
    final byEntity = {for (final row in queue) '${row.entityType}:${row.entityId}': row.operation};
    expect(byEntity['farm:$farmId'], 'delete');
    expect(byEntity['crop:$cropId'], 'delete');
    expect(byEntity['activity:$activityId'], 'delete');
    expect(byEntity['reminder:$reminderId'], 'delete');
    // Delete operations carry no field payload, only id and updated_at.
    final farmDelete = queue.firstWhere((r) => r.entityType == 'farm');
    final deletePayload = jsonDecode(farmDelete.payload) as Map<String, dynamic>;
    expect(deletePayload.keys.toSet(), {'id', 'updated_at'});
  });

  test('crop and activity updates/deletes are offline-first and queued', () async {
    final farmId = await farms.createFarm(name: 'Farm');
    final cropId = await farms.createCrop(farmId: farmId, name: 'Tomato', variety: 'Roma');
    await farms.updateCrop(cropId, name: 'Tomato', variety: 'San Marzano', status: 'harvested');

    var crop = (await farms.getCrop(cropId))!;
    expect(crop.variety, 'San Marzano');
    expect(crop.status, 'harvested');
    expect(crop.syncState, SyncStates.pending);

    await farms.deleteCrop(cropId);
    expect(await farms.getCrop(cropId), isNull);
    expect(await farms.getCrops(farmId: farmId), isEmpty);

    final activityId = await farms.createActivity(
      farmId: farmId,
      type: 'irrigation',
      title: 'Water field',
      performedAt: DateTime.utc(2026, 6, 1, 6),
    );
    expect((await farms.getActivities(farmId: farmId)).single.title, 'Water field');
    await farms.updateActivity(activityId, farmId: farmId, type: 'irrigation', title: 'Water field thoroughly');
    expect((await farms.getActivity(activityId))!.title, 'Water field thoroughly');
    await farms.deleteActivity(activityId);
    expect(await farms.getActivity(activityId), isNull);
    expect(await farms.getActivities(farmId: farmId), isEmpty);

    final queue = await db.select(db.syncQueue).get();
    expect(
      queue.firstWhere((r) => r.entityId == cropId).operation,
      'delete',
    );
    expect(
      queue.firstWhere((r) => r.entityId == activityId).operation,
      'delete',
    );
  });

  test('watchFarms emits changes without needing a server', () async {
    final emissions = <List<FarmRow>>[];
    final sub = farms.watchFarms().listen(emissions.add);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await farms.createFarm(name: 'Watched Farm');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await sub.cancel();
    expect(emissions.last.map((f) => f.name), contains('Watched Farm'));
  });

  test('offline data and the sync queue survive a database close and reopen (restart)', () async {
    final dir = await Directory.systemTemp.createTemp('agriconnect_restart_');
    final file = File('${dir.path}${Platform.pathSeparator}farm.sqlite');
    try {
      var diskDb = AppDatabase(NativeDatabase(file));
      var diskFarms = FarmRepository(diskDb);
      final farmId = await diskFarms.createFarm(name: 'Persistent Farm', location: 'Iloilo');
      final cropId = await diskFarms.createCrop(farmId: farmId, name: 'Rice', variety: 'Dinorado');
      await diskDb.close();

      diskDb = AppDatabase(NativeDatabase(file));
      diskFarms = FarmRepository(diskDb);
      final farmsAfter = await diskFarms.getFarms();
      expect(farmsAfter, hasLength(1));
      expect(farmsAfter.single.id, farmId);
      expect(farmsAfter.single.name, 'Persistent Farm');
      expect(farmsAfter.single.syncState, SyncStates.pending);
      final cropsAfter = await diskFarms.getCrops(farmId: farmId);
      expect(cropsAfter.single.id, cropId);
      expect(cropsAfter.single.variety, 'Dinorado');
      final queueAfter = await diskDb.select(diskDb.syncQueue).get();
      expect(queueAfter.map((q) => q.entityType).toSet(), {'farm', 'crop'});
      await diskDb.close();
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
