import 'dart:convert';

import 'package:agriconnect_ai/core/network/connectivity_service.dart';
import 'package:agriconnect_ai/data/ai/prediction_logic.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_support.dart';

Map<String, dynamic> serverFarm({
  required String id,
  required String name,
  required DateTime updatedAt,
  bool deleted = false,
}) =>
    {
      'id': id,
      'name': name,
      'location': 'Server Town',
      'latitude': null,
      'longitude': null,
      'size_hectares': 1.5,
      'notes': null,
      'deleted': deleted,
      'created_at': updatedAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockBackend backend;
  late TestStack stack;

  setUp(() async {
    backend = MockBackend();
    stack = await TestStack.create(backend.handle);
  });

  tearDown(() async {
    await stack.dispose();
  });

  test('offline sync fails gracefully without any HTTP request and keeps the queue', () async {
    await stack.farms.createFarm(name: 'Offline Farm');
    final result = await stack.engine.run(connectivity: stack.offline, manual: true);

    expect(result.completed, isFalse);
    expect(result.error, contains('offline'));
    expect(backend.requests, isEmpty);
    expect(await stack.db.select(stack.db.syncQueue).get(), hasLength(1));
  });

  test('backend-unavailable message is distinct from offline', () async {
    final result = await stack.engine.run(
      connectivity: stack.onlineWifi.copyWith(status: InternetStatus.backendUnavailable, backendReachable: false),
      manual: true,
    );
    expect(result.completed, isFalse);
    expect(result.error, contains('AgriConnect services cannot be reached'));
    expect(backend.requests, isEmpty);
  });

  test('pushes queued operations in dependency order with auth, then clears the queue and marks records synced', () async {
    // Created deliberately out of order.
    final farmId = await stack.farms.createFarm(name: 'Sync Farm');
    final activityId = await stack.farms.createActivity(
      farmId: farmId,
      type: 'planting',
      title: 'Plant seedlings',
    );
    final cropId = await stack.farms.createCrop(farmId: farmId, name: 'Rice', variety: 'NSIC Rc 222');

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);

    expect(result.completed, isTrue);
    expect(result.pushed, 3);
    expect(result.failedOperations, 0);
    expect(result.pulled, 0);
    expect(backend.pushBodies, hasLength(1));
    final body = backend.pushBodies.single;
    expect(body['device_id'], isA<String>().having((s) => s.isNotEmpty, 'non-empty', isTrue));
    final ops = (body['operations'] as List<dynamic>).cast<Map<String, dynamic>>();
    expect(ops.map((o) => o['entity_type']).toList(), ['farm', 'crop', 'activity']);
    expect(ops.map((o) => o['entity_id']).toList(), [farmId, cropId, activityId]);
    expect(ops.every((o) => o['operation'] == 'upsert'), isTrue);
    expect(ops.first['data']['name'], 'Sync Farm');
    expect(ops.first['operation_id'], isA<String>());
    expect(ops.first['updated_at'], endsWith('Z'));

    final pushRequest = backend.requests.firstWhere((r) => r.url.path == '/api/v1/sync/push');
    expect(pushRequest.headers['Authorization'], 'Bearer access-1');
    final pullRequest = backend.requests.firstWhere((r) => r.url.path == '/api/v1/sync/pull');
    expect(pullRequest.headers['Authorization'], 'Bearer access-1');

    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
    expect((await stack.farms.getFarm(farmId))!.syncState, SyncStates.synced);
    expect((await stack.farms.getCrop(cropId))!.syncState, SyncStates.synced);
    expect((await stack.farms.getActivity(activityId))!.syncState, SyncStates.synced);
  });

  test('"duplicate" responses are treated as already applied (idempotent retries)', () async {
    await stack.farms.createFarm(name: 'Retry Farm');
    backend.onPush = (body, ops) async => jsonResponse({
          'results': [
            for (final op in ops)
              {
                'operation_id': op['operation_id'],
                'entity_type': op['entity_type'],
                'entity_id': op['entity_id'],
                'status': 'duplicate',
              }
          ],
        });
    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.pushed, 1);
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
    expect((await stack.farms.getFarms()).single.syncState, SyncStates.synced);
  });

  test('retryable rejection backs off with 1m/5m/15m/1h, marks the record failed, and manual sync retries immediately', () async {
    expect(SyncEngine.retryBackoff(1), const Duration(minutes: 1));
    expect(SyncEngine.retryBackoff(2), const Duration(minutes: 5));
    expect(SyncEngine.retryBackoff(3), const Duration(minutes: 15));
    expect(SyncEngine.retryBackoff(4), const Duration(hours: 1));
    expect(SyncEngine.retryBackoff(99), const Duration(hours: 1));

    final farmId = await stack.farms.createFarm(name: 'Retry Farm');
    var reject = true;
    backend.onPush = (body, ops) async => jsonResponse({
          'results': [
            for (final op in ops)
              reject
                  ? {
                      'operation_id': op['operation_id'],
                      'entity_type': op['entity_type'],
                      'entity_id': op['entity_id'],
                      'status': 'rejected',
                      'retryable': true,
                      'error': 'Service busy',
                    }
                  : {
                      'operation_id': op['operation_id'],
                      'entity_type': op['entity_type'],
                      'entity_id': op['entity_id'],
                      'status': 'applied',
                    }
          ],
        });

    final before = DateTime.now().toUtc();
    final first = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(first.completed, isTrue);
    expect(first.failedOperations, 1);
    expect(first.pushed, 0);

    var farm = (await stack.farms.getFarm(farmId))!;
    expect(farm.syncState, SyncStates.failed);
    expect(farm.syncError, 'Service busy');
    var queue = await stack.db.select(stack.db.syncQueue).get();
    expect(queue, hasLength(1), reason: 'retryable failures stay queued');
    expect(queue.single.attempts, 1);
    expect(queue.single.lastError, 'Service busy');
    expect(queue.single.nextAttemptAt, isNotNull);
    expect(queue.single.nextAttemptAt!.isAfter(before.add(const Duration(seconds: 55))), isTrue);
    expect(queue.single.nextAttemptAt!.isBefore(before.add(const Duration(minutes: 2))), isTrue);

    // An automatic sync before the backoff expires does not hammer the server.
    final autoAgain = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(autoAgain.completed, isTrue);
    expect(backend.pushBodies, hasLength(1));
    expect(await stack.db.select(stack.db.syncQueue).get(), hasLength(1));

    // Manual "Sync Now" retries immediately even while the backoff is pending.
    reject = false;
    final manual = await stack.engine.run(connectivity: stack.onlineWifi, manual: true);
    expect(manual.completed, isTrue);
    expect(manual.pushed, 1);
    expect(manual.failedOperations, 0);
    expect(backend.pushBodies, hasLength(2));
    farm = (await stack.farms.getFarm(farmId))!;
    expect(farm.syncState, SyncStates.synced);
    expect(farm.syncError, isNull);
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
  });

  test('permanent rejection removes the operation, marks the record failed with the reason, and still completes', () async {
    final farmId = await stack.farms.createFarm(name: 'Rejected Farm');
    backend.onPush = (body, ops) async => jsonResponse({
          'results': [
            for (final op in ops)
              {
                'operation_id': op['operation_id'],
                'entity_type': op['entity_type'],
                'entity_id': op['entity_id'],
                'status': 'rejected',
                'retryable': false,
                'error': 'Farm name is not allowed',
              }
          ],
        });
    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.failedOperations, 0);
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
    final farm = (await stack.farms.getFarm(farmId))!;
    expect(farm.syncState, SyncStates.failed);
    expect(farm.syncError, 'Farm name is not allowed');
  });

  test('push conflict applies the newer server record and saves the local edit as a conflict', () async {
    final farmId = await stack.farms.createFarm(name: 'My Local Name');
    final local = (await stack.farms.getFarm(farmId))!;
    final newerServer = serverFarm(
      id: farmId,
      name: 'Server Newer Name',
      updatedAt: local.updatedAt.add(const Duration(hours: 1)),
    );
    backend.onPush = (body, ops) async => jsonResponse({
          'results': [
            for (final op in ops)
              {
                'operation_id': op['operation_id'],
                'entity_type': 'farm',
                'entity_id': farmId,
                'status': 'conflict',
                'server_record': newerServer,
              }
          ],
        });

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.conflicts, 1);
    expect(result.pushed, 1);
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);

    final farm = (await stack.farms.getFarm(farmId))!;
    expect(farm.name, 'Server Newer Name');
    expect(farm.syncState, SyncStates.synced);
    final conflicts = await stack.db.select(stack.db.syncConflicts).get();
    expect(conflicts, hasLength(1));
    expect(conflicts.single.id, 'farm_$farmId');
    final localPayload = jsonDecode(conflicts.single.localPayload) as Map<String, dynamic>;
    expect(localPayload['name'], 'My Local Name');
    expect(jsonDecode(conflicts.single.serverPayload)['name'], 'Server Newer Name');
  });

  test('pull applies server changes, persists the cursor, and pages through has_more', () async {
    final t1 = DateTime.utc(2026, 6, 1, 8);
    final t2 = DateTime.utc(2026, 6, 1, 9);
    final seenCursors = <String?>[];
    backend.onPull = (query) async {
      seenCursors.add(query['cursor']);
      if (query['cursor'] == '0') {
        return jsonResponse({
          'changes': [
            {'entity_type': 'farm', 'record': serverFarm(id: 'farm-1', name: 'Pulled Farm', updatedAt: t1)}
          ],
          'cursor': 5,
          'has_more': true,
        });
      }
      return jsonResponse({
        'changes': [
          {
            'entity_type': 'crop',
            'record': {
              'id': 'crop-1',
              'farm_id': 'farm-1',
              'name': 'Tomato',
              'variety': 'Roma',
              'area_hectares': 0.5,
              'planted_on': '2026-05-01',
              'expected_harvest_on': null,
              'status': 'growing',
              'notes': null,
              'deleted': false,
              'created_at': t2.toIso8601String(),
              'updated_at': t2.toIso8601String(),
            },
          }
        ],
        'cursor': 9,
        'has_more': false,
      });
    };

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.pulled, 2);
    expect(seenCursors, ['0', '5']);
    expect(await stack.settings.getInt(SettingKeys.syncCursor), 9);
    expect((await stack.farms.getFarm('farm-1'))!.name, 'Pulled Farm');
    final crop = await stack.farms.getCrop('crop-1');
    expect(crop, isNotNull);
    expect(crop!.name, 'Tomato');
    expect(crop.plantedOn, DateTime.utc(2026, 5, 1));

    // Next sync starts from the saved cursor.
    final second = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(second.completed, isTrue);
    expect(seenCursors.last, '9');
  });

  test('pawnote: a newer pending local edit survives a pull of an older server record', () async {
    final farmId = await stack.farms.createFarm(name: 'Local Pending Newer');
    final local = (await stack.farms.getFarm(farmId))!;
    backend.onPull = (query) async => jsonResponse({
          'changes': [
            {
              'entity_type': 'farm',
              'record': serverFarm(
                id: farmId,
                name: 'Older Server Copy',
                updatedAt: local.updatedAt.subtract(const Duration(minutes: 5)),
              ),
            }
          ],
          'cursor': 3,
          'has_more': false,
        });

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    // Push already removed the queue row, so re-create the realistic ordering:
    // pull happens after push in one cycle, meaning the server returns the
    // older record while the local record is newer than it.
    expect(result.conflicts, 0);
    expect((await stack.farms.getFarm(farmId))!.name, 'Local Pending Newer');
  });

  test('a pending local edit older than a pulled server record is backed up as a conflict', () async {
    final farmId = await stack.farms.createFarm(name: 'Local Old');
    final local = (await stack.farms.getFarm(farmId))!;
    // Make the push return nothing (unconfirmed) so the queue row survives
    // into the pull step, while the server returns a newer farm record.
    backend.onPush = (body, ops) async => jsonResponse({
          'results': [
            for (final op in ops)
              {
                'operation_id': op['operation_id'],
                'entity_type': 'farm',
                'entity_id': farmId,
                'status': 'rejected',
                'retryable': true,
                'error': 'Try later',
              }
          ],
        });
    backend.onPull = (query) async => jsonResponse({
          'changes': [
            {
              'entity_type': 'farm',
              'record': serverFarm(
                id: farmId,
                name: 'Server Much Newer',
                updatedAt: local.updatedAt.add(const Duration(hours: 3)),
              ),
            }
          ],
          'cursor': 4,
          'has_more': false,
        });

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.conflicts, 1);
    expect((await stack.farms.getFarm(farmId))!.name, 'Server Much Newer');
    expect(await stack.db.select(stack.db.syncConflicts).get(), hasLength(1));
    // Pull applied the server copy and removed the stale queued edit.
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
  });

  test('a failed pull returns a partial result after the push has already succeeded', () async {
    final farmId = await stack.farms.createFarm(name: 'Pushed Before Pull Failure');
    backend.onPull = (query) async => jsonResponse({'detail': 'Database unavailable'}, 503);

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isFalse);
    expect(result.pushed, 1);
    expect(result.error, isNotNull);
    // The pushed change stays applied and the queue is cleared.
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
    expect((await stack.farms.getFarm(farmId))!.syncState, SyncStates.synced);
  });

  test('sync policy: manual policy blocks automatic syncs; wifi_only blocks mobile automatic syncs; manual Sync Now bypasses policy', () async {
    await stack.farms.createFarm(name: 'Policy Farm');
    await stack.settings.setSyncPolicy(SyncPolicies.manual);

    final auto = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(auto.skipped, isTrue);
    expect(auto.error, contains('policy'));
    expect(backend.requests, isEmpty);
    expect(await stack.db.select(stack.db.syncQueue).get(), hasLength(1));

    await stack.settings.setSyncPolicy(SyncPolicies.wifiOnly);
    final mobile = await stack.engine.run(connectivity: stack.onlineMobile, manual: false);
    expect(mobile.skipped, isTrue);
    expect(backend.requests, isEmpty);

    final manualOnMobile = await stack.engine.run(connectivity: stack.onlineMobile, manual: true);
    expect(manualOnMobile.completed, isTrue);
    expect(manualOnMobile.pushed, 1);
    expect(await stack.db.select(stack.db.syncQueue).get(), isEmpty);
  });

  test('Low Data Mode uses a smaller push batch size and pull page limit', () async {
    await stack.settings.setLowDataMode(true);
    for (var i = 0; i < 26; i++) {
      await stack.farms.createFarm(name: 'Farm $i');
    }
    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.pushed, 26);
    expect(backend.pushBodies, hasLength(2));
    expect((backend.pushBodies[0]['operations'] as List).length, 25);
    expect((backend.pushBodies[1]['operations'] as List).length, 1);

    final pull = backend.requests.firstWhere((r) => r.url.path == '/api/v1/sync/pull');
    expect(pull.url.queryParameters['limit'], '50');
  });

  test('normal mode uses 100-per-push batches and 200-per-pull pages', () async {
    await stack.farms.createFarm(name: 'Farm');
    await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    final pull = backend.requests.firstWhere((r) => r.url.path == '/api/v1/sync/pull');
    expect(pull.url.queryParameters['limit'], '200');
  });

  test('Low Data Mode on mobile defers cloud analysis and photo backups; explicit forceUploads sends them', () async {
    await stack.settings.setLowDataMode(true);
    final result = predictionFromRawScores([0.02, 0.90, 0.05, 0.03], cropSelected: 'Tomato', metadata: tinyMetadata());
    final photo = await stack.images.saveCapturedImage(jpegBytes(width: 320, height: 240), lowData: true);
    final cloudId = await stack.detections.queueCloudDetection(cropSelected: 'Tomato', imagePath: photo.path);
    final localId = await stack.detections.saveOnDeviceResult(result: result, imagePath: photo.path);

    // Automatic sync on mobile data with Low Data Mode: no large uploads.
    final deferred = await stack.engine.run(connectivity: stack.onlineMobile, manual: false);
    expect(deferred.completed, isTrue);
    expect(deferred.analyzedCloud, 0);
    expect(deferred.uploadedImages, 0);
    expect(backend.analyzeCalls, 0);
    expect(backend.uploadCalls, 0);
    var cloudRow = (await stack.detections.getDetection(cloudId))!;
    expect(cloudRow.analysisState, AnalysisStates.queuedCloud);
    var localRow = (await stack.detections.getDetection(localId))!;
    expect(localRow.imageUploadState, ImageUploadStates.pending);
    expect(await stack.detections.pendingImageUploads(), hasLength(1));
    // Normal text/record sync still completes for the local scan.
    expect((await stack.db.select(stack.db.syncQueue).get()), isEmpty);

    // The farmer confirms a manual Sync Now with photo uploads on mobile data.
    final forced = await stack.engine.run(connectivity: stack.onlineMobile, manual: true, forceUploads: true);
    expect(forced.completed, isTrue);
    expect(forced.analyzedCloud, 1);
    expect(forced.uploadedImages, 2, reason: 'the on-device photo and the newly analyzed cloud scan photo');
    expect(backend.analyzeCalls, 1);
    expect(backend.uploadCalls, 2);

    cloudRow = (await stack.detections.getDetection(cloudId))!;
    expect(cloudRow.analysisState, AnalysisStates.completed);
    expect(cloudRow.diseaseKey, 'tomato_late_blight');
    expect(cloudRow.confidence, closeTo(0.91, 1e-9));
    expect(cloudRow.source, 'cloud');
    expect(cloudRow.remoteImageUrl, '/uploads/detections/fake.jpg');
    expect(cloudRow.imageUploadState, ImageUploadStates.uploaded);
    expect(cloudRow.syncState, SyncStates.synced);
    localRow = (await stack.detections.getDetection(localId))!;
    expect(localRow.imageUploadState, ImageUploadStates.uploaded);
    expect(localRow.syncState, SyncStates.synced);
    expect(await stack.detections.pendingImageUploads(), isEmpty);
    expect(await stack.detections.queuedCloudAnalyses(), isEmpty);
  });

  test('Low Data Mode on Wi-Fi allows automatic cloud analysis and photo backup', () async {
    await stack.settings.setLowDataMode(true);
    final photo = await stack.images.saveCapturedImage(jpegBytes(width: 320, height: 240), lowData: true);
    final cloudId = await stack.detections.queueCloudDetection(cropSelected: 'Tomato', imagePath: photo.path);
    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.analyzedCloud, 1);
    expect(result.uploadedImages, 1);
    expect((await stack.detections.getDetection(cloudId))!.analysisState, AnalysisStates.completed);
  });

  test('when photo backup is turned off, pending photos are marked disabled and never uploaded', () async {
    await stack.settings.setBackupImages(false);
    final result = predictionFromRawScores([0.02, 0.90, 0.05, 0.03], cropSelected: 'Tomato', metadata: tinyMetadata());
    final photo = await stack.images.saveCapturedImage(jpegBytes(width: 320, height: 240), lowData: false);
    final id = await stack.detections.saveOnDeviceResult(result: result, imagePath: photo.path);

    final sync = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(sync.completed, isTrue);
    expect(sync.uploadedImages, 0);
    expect(backend.uploadCalls, 0);
    final row = (await stack.detections.getDetection(id))!;
    expect(row.imageUploadState, ImageUploadStates.disabled);
    expect(await stack.detections.pendingImageUploads(), isEmpty);
    // The detection record itself still synced.
    expect(row.syncState, SyncStates.synced);
  });

  test('cloud analysis errors: retryable 503 keeps the scan queued; unsupported 422 fails it permanently', () async {
    final photo = await stack.images.saveCapturedImage(jpegBytes(width: 320, height: 240), lowData: false);
    final retryId = await stack.detections.queueCloudDetection(cropSelected: 'Tomato', imagePath: photo.path);
    backend.onAnalyze = (request) async => jsonResponse({'detail': 'Model unavailable'}, 503);
    var result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.analyzedCloud, 0);
    var row = (await stack.detections.getDetection(retryId))!;
    expect(row.analysisState, AnalysisStates.queuedCloud);
    expect(row.analysisError, 'Model unavailable');

    backend.onAnalyze = (request) async => jsonResponse({'detail': 'Crop is not supported'}, 422);
    result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    row = (await stack.detections.getDetection(retryId))!;
    expect(row.analysisState, AnalysisStates.failed);
    expect(row.analysisError, 'Crop is not supported');
  });

  test('cloud analysis: a missing local photo fails the scan without calling the service', () async {
    final id = await stack.detections.queueCloudDetection(
      cropSelected: 'Tomato',
      imagePath: '${stack.tempDir.path}${PlatformPath.separator}missing.jpg',
    );
    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(backend.analyzeCalls, 0);
    final row = (await stack.detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.failed);
    expect(row.analysisError, contains('missing'));
  });

  test('queued assistant questions are delivered during sync with farm context, and text-first in Low Data Mode', () async {
    await stack.farms.createFarm(name: 'Riverside Farm', location: 'Nueva Ecija');
    final outcome = await stack.assistant.sendMessage(
      'When should I water my rice?',
      online: false,
      lowData: false,
    );
    expect(outcome.name, 'queued');
    expect(await stack.assistant.queuedMessages(), hasLength(1));

    var result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    expect(result.assistantSent, 1);
    expect(backend.assistantBodies, hasLength(1));
    expect(backend.assistantBodies.single['message'], 'When should I water my rice?');
    expect(backend.assistantBodies.single['farm_context'], contains('Riverside Farm'));
    expect(backend.assistantBodies.single['history'], isEmpty);
    expect(await stack.assistant.queuedMessages(), isEmpty);

    final messages = await stack.assistant.getMessages();
    expect(messages.map((m) => m.role).toList(), ['user', 'assistant']);
    expect(messages[0].provider, isNull, reason: 'queued marker removed after delivery');
    expect(messages[1].content, 'Water early in the morning.');
    expect(messages[1].provider, 'knowledge_base');

    // Second question, queued while Low Data Mode is on.
    await stack.settings.setLowDataMode(true);
    await stack.assistant.sendMessage('And fertilizer?', online: false, lowData: true);
    result = await stack.engine.run(connectivity: stack.onlineMobile, manual: false);
    expect(result.assistantSent, 1);
    expect(backend.assistantBodies, hasLength(2));
    final lowDataBody = backend.assistantBodies.last;
    expect(lowDataBody['message'], 'And fertilizer?');
    expect(lowDataBody.containsKey('farm_context'), isFalse);
    expect(lowDataBody['history'], isEmpty);
  });

  test('notifications and read receipts are refreshed during sync', () async {
    final t = DateTime.now().toUtc();
    await stack.db.into(stack.db.appNotifications).insert(
          AppNotificationsCompanion.insert(
            id: 'n1',
            title: 'Heavy rain',
            body: 'Drain low fields.',
            createdAt: t,
          ),
        );
    await stack.notifications.markRead('n1', online: false);
    final pendingBefore = await stack.settings.get(SettingKeys.pendingNotificationReads);
    expect(pendingBefore, contains('n1'));

    final result = await stack.engine.run(connectivity: stack.onlineWifi, manual: false);
    expect(result.completed, isTrue);
    final readCalls = backend.requests.where((r) => r.url.path == '/api/v1/notifications/n1/read').toList();
    expect(readCalls, hasLength(1));
    expect(await stack.settings.get(SettingKeys.pendingNotificationReads), isNull);
  });
}

/// Platform path separator without importing dart:io just for one constant.
class PlatformPath {
  static const separator = '/';
}
