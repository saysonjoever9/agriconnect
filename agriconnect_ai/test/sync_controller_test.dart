import 'dart:async';

import 'package:agriconnect_ai/core/network/connectivity_service.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/repositories/sync_counts_repository.dart';
import 'package:agriconnect_ai/data/sync/sync_controller.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/test_support.dart';

class _ConnectivityApi {
  bool healthOk = true;
  bool probeOk = true;

  Future<http.Response> handle(http.Request request) async {
    if (request.url.path == '/health') {
      if (healthOk) return jsonResponse({'status': 'ok', 'service': 'agriconnect-api'});
      return jsonResponse({'detail': 'down'}, 503);
    }
    return http.Response('', probeOk ? 204 : 503);
  }
}

class _FakeInterfaces {
  List<ConnectivityResult> results = [ConnectivityResult.none];
  final StreamController<List<ConnectivityResult>> controller = StreamController.broadcast();

  Future<List<ConnectivityResult>> check() async => results;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockBackend backend;
  late TestStack stack;
  late _FakeInterfaces interfaces;
  late _ConnectivityApi connectivityApi;
  late ConnectivityService connectivity;
  late SyncController controller;

  setUp(() async {
    backend = MockBackend();
    stack = await TestStack.create(backend.handle);
    interfaces = _FakeInterfaces();
    connectivityApi = _ConnectivityApi();
    connectivity = ConnectivityService(
      apiBaseUrl: 'http://test.local',
      probeUrl: 'https://probe.test/generate_204',
      client: MockClient(connectivityApi.handle),
      checkInterfaces: interfaces.check,
      watchInterfaces: () => interfaces.controller.stream,
      checkInterval: const Duration(hours: 1),
      requestTimeout: const Duration(seconds: 2),
    );
    controller = SyncController(
      connectivityService: connectivity,
      engine: stack.engine,
      countsRepository: SyncCountsRepository(stack.db),
      settings: stack.settings,
    );
  });

  tearDown(() async {
    controller.dispose();
    await connectivity.dispose();
    await interfaces.controller.close();
    await stack.dispose();
  });

  Future<void> goOnline({ConnectionTransport transport = ConnectionTransport.wifi}) async {
    interfaces.results = [transport == ConnectionTransport.wifi ? ConnectivityResult.wifi : ConnectivityResult.mobile];
    final snapshot = await connectivity.checkNow();
    expect(snapshot.isOnline, isTrue);
  }

  test('before the first probe the badge is offline and reports "Checking connection…"', () {
    expect(controller.badgeState, SyncBadgeState.offline);
    expect(controller.badgeDetail, 'Checking connection…');
    expect(controller.connectivity, isNull);
    expect(controller.isOnline, isFalse);
  });

  test('syncNow requires a signed-in session', () async {
    await controller.start();
    final result = await controller.syncNow();
    expect(result.completed, isFalse);
    expect(result.error, 'Sign in to sync your records.');
    expect(backend.requests, isEmpty);
  });

  test('offline start shows Offline; reconnecting online auto-syncs queued work and returns to Online', () async {
    await controller.start();
    await waitUntil(() => controller.connectivity != null);
    expect(controller.badgeState, SyncBadgeState.offline);
    expect(controller.badgeDetail, 'No network connection');

    await stack.farms.createFarm(name: 'Reconnect Farm');
    controller.setSignedIn(true);
    await waitUntil(() => controller.counts.pendingTotal == 1);
    // Offline outranks Pending: changes wait safely without a badge error.
    expect(controller.badgeState, SyncBadgeState.offline);
    expect(connectivity.current!.status, InternetStatus.offline);

    await goOnline();
    await waitUntil(() => controller.lastSyncAt != null && controller.badgeState == SyncBadgeState.online);
    expect(controller.badgeDetail, 'Connected via Wi-Fi.');
    expect(backend.pushBodies, hasLength(1));
    expect((backend.pushBodies.single['operations'] as List).length, 1);
    expect(controller.lastSummary, '1 sent');
    expect(await stack.settings.get(SettingKeys.lastSyncSummary), '1 sent');
    expect(await stack.settings.getDateTime(SettingKeys.lastSyncAt), isNotNull);
    expect((await stack.farms.getFarms()).single.syncState, SyncStates.synced);
  });

  test('pending work shows Pending (count) and manual Sync Now bypasses the manual policy', () async {
    await controller.start();
    await stack.settings.setSyncPolicy(SyncPolicies.manual);
    controller.setSignedIn(true);
    await goOnline();
    await waitUntil(() => controller.isOnline);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(controller.badgeState, SyncBadgeState.online, reason: 'no work and no error on a fresh session');
    expect(backend.pushBodies, isEmpty);

    await stack.farms.createFarm(name: 'Queued Farm A');
    await stack.farms.createFarm(name: 'Queued Farm B');
    await waitUntil(() => controller.counts.pendingTotal == 2);
    expect(controller.badgeState, SyncBadgeState.pending);
    expect(controller.badgeDetail, '2 changes waiting to sync.');

    // Explicit manual sync still runs and clears the queue.
    final result = await controller.syncNow();
    expect(result.completed, isTrue);
    expect(result.pushed, 2);
    await waitUntil(() => controller.counts.pendingTotal == 0);
    expect(controller.badgeState, SyncBadgeState.online);
    expect(controller.lastSummary, '2 sent');
    expect(controller.lastError, isNull);
    expect(await stack.settings.get(SettingKeys.lastSyncError), isNull);
  });

  test('Syncing has the highest priority and a second Sync Now is skipped while running', () async {
    final gate = Completer<void>();
    var hold = true;
    backend.onPush = (body, ops) async {
      if (hold) await gate.future;
      return jsonResponse({
        'results': [
          for (final op in ops)
            {
              'operation_id': op['operation_id'],
              'entity_type': op['entity_type'],
              'entity_id': op['entity_id'],
              'status': 'applied',
            }
        ],
      });
    };
    await controller.start();
    await stack.settings.setSyncPolicy(SyncPolicies.manual);
    controller.setSignedIn(true);
    await goOnline();
    await waitUntil(() => controller.isOnline);
    await stack.farms.createFarm(name: 'Slow Farm');
    await waitUntil(() => controller.counts.pendingTotal == 1);

    final run = controller.syncNow();
    await waitUntil(() => controller.syncing);
    expect(controller.badgeState, SyncBadgeState.syncing);
    expect(controller.badgeDetail, contains('Syncing your records'));
    expect(controller.counts.pendingTotal, greaterThan(0), reason: 'still pending while syncing');

    final skipped = await controller.syncNow();
    expect(skipped.skipped, isTrue);
    expect(skipped.error, 'A sync is already running.');

    hold = false;
    gate.complete();
    final result = await run;
    expect(result.completed, isTrue);
    expect(controller.syncing, isFalse);
    await waitUntil(() => controller.counts.pendingTotal == 0);
    expect(controller.badgeState, SyncBadgeState.online);
  });

  test('offline Sync Now records an error; once online the error persists as Sync failed until a successful retry', () async {
    await controller.start();
    await stack.settings.setSyncPolicy(SyncPolicies.manual);
    controller.setSignedIn(true);
    await waitUntil(() => controller.isOnline == false && connectivity.current != null);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final offlineResult = await controller.syncNow();
    expect(offlineResult.completed, isFalse);
    expect(offlineResult.error, contains('offline'));
    expect(controller.lastError, contains('offline'));
    expect(controller.lastErrorAt, isNotNull);
    expect(controller.badgeState, SyncBadgeState.offline, reason: 'offline outranks failed');
    expect(await stack.settings.get(SettingKeys.lastSyncError), contains('offline'));
    expect(backend.requests, isEmpty);

    // Internet returns, but the manual policy does not auto-sync.
    await goOnline();
    await waitUntil(() => controller.isOnline);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(controller.badgeState, SyncBadgeState.syncFailed);
    expect(controller.badgeDetail, contains('offline'));
    expect(backend.pushBodies, isEmpty);

    final ok = await controller.syncNow();
    expect(ok.completed, isTrue);
    expect(controller.badgeState, SyncBadgeState.online);
    expect(controller.lastError, isNull);
    expect(controller.lastErrorAt, isNull);
    expect(await stack.settings.get(SettingKeys.lastSyncError), isNull);
    expect(controller.lastSummary, 'Everything is up to date');
  });

  test('backend unavailable (internet reachable, service down) is reported distinctly and never calls sync', () async {
    await controller.start();
    controller.setSignedIn(true);
    connectivityApi.healthOk = false;
    connectivityApi.probeOk = true;
    interfaces.results = [ConnectivityResult.mobile];

    final result = await controller.syncNow();
    expect(result.completed, isFalse);
    expect(result.error, 'Internet is available, but AgriConnect services cannot be reached. Your work is still saved on this device.');
    expect(controller.snapshotIsBackendDown, isTrue);
    expect(controller.badgeState, SyncBadgeState.offline);
    expect(controller.badgeDetail, 'Internet is available, but AgriConnect services cannot be reached.');
    expect(controller.connectivity!.transport, ConnectionTransport.mobile);
    expect(backend.requests, isEmpty);

    // Regaining the backend restores Online (fresh session, no errors).
    connectivityApi.healthOk = true;
    final ok = await controller.syncNow();
    expect(ok.completed, isTrue);
    expect(controller.badgeState, SyncBadgeState.online);
  });

  test('retryable push rejection surfaces Sync failed via failed record counts; manual retry clears it', () async {
    await controller.start();
    await stack.settings.setSyncPolicy(SyncPolicies.manual);
    controller.setSignedIn(true);
    await goOnline();
    await waitUntil(() => controller.isOnline);
    final farmId = await stack.farms.createFarm(name: 'Rejected Farm');
    await waitUntil(() => controller.counts.pendingTotal == 1);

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

    final first = await controller.syncNow();
    expect(first.completed, isTrue);
    expect(first.failedOperations, 1);
    await waitUntil(() => controller.counts.failed == 1);
    expect(controller.badgeState, SyncBadgeState.syncFailed);
    expect(controller.badgeDetail, 'Some changes could not be synced. Open Sync status to retry.');
    expect(controller.lastError, isNull);
    expect(controller.lastSummary, '1 rejected');
    expect((await stack.farms.getFarm(farmId))!.syncState, SyncStates.failed);

    reject = false;
    final second = await controller.syncNow();
    expect(second.pushed, 1);
    expect(second.failedOperations, 0);
    await waitUntil(() => controller.counts.failed == 0 && controller.counts.pendingTotal == 0);
    expect(controller.badgeState, SyncBadgeState.online);
    expect((await stack.farms.getFarm(farmId))!.syncState, SyncStates.synced);
  });

  test('a persisted error from a previous session is restored and cleared on sign-out', () async {
    await stack.settings.setSyncPolicy(SyncPolicies.manual);
    await stack.settings.set(SettingKeys.lastSyncError, 'Previous failed sync');
    await stack.settings.setDateTime(SettingKeys.lastSyncErrorAt, DateTime.now().toUtc());
    await stack.settings.setDateTime(SettingKeys.lastSyncAt, DateTime.now().toUtc().subtract(const Duration(minutes: 10)));
    await stack.settings.set(SettingKeys.lastSyncSummary, '2 sent');
    await controller.start();
    controller.setSignedIn(true);
    await waitUntil(() => controller.lastError == 'Previous failed sync');
    expect(controller.lastSyncAt, isNotNull);
    expect(controller.lastSummary, '2 sent');

    await goOnline();
    await waitUntil(() => controller.isOnline);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(controller.badgeState, SyncBadgeState.syncFailed);
    expect(controller.badgeDetail, 'Previous failed sync');
    // No automatic sync ran because the policy is manual.
    expect(backend.pushBodies, isEmpty);

    controller.setSignedIn(false);
    expect(controller.lastError, isNull);
    expect(controller.lastErrorAt, isNull);
    expect(controller.lastSyncAt, isNull);
    expect(controller.lastSummary, isNull);
    expect(controller.counts.pendingTotal, 0);
    expect(controller.badgeState, SyncBadgeState.online);
  });

  test('Low Data Mode on mobile defers cloud analysis; syncNow(forceUploads: true) sends it', () async {
    await controller.start();
    controller.setSignedIn(true);
    await stack.settings.setLowDataMode(true);
    await stack.settings.setSyncPolicy(SyncPolicies.manual);
    final photo = await stack.images.saveCapturedImage(jpegBytes(width: 320, height: 240), lowData: true);
    final cloudId = await stack.detections.queueCloudDetection(cropSelected: 'Tomato', imagePath: photo.path);
    await goOnline(transport: ConnectionTransport.mobile);
    await waitUntil(() => controller.isOnline);
    await waitUntil(() => controller.counts.pendingCloudAnalyses == 1 && controller.counts.pendingImages == 1);
    expect(controller.badgeState, SyncBadgeState.pending);
    // One scan has two deferred steps on mobile data: photo upload + analysis.
    expect(controller.badgeDetail, '2 changes waiting to sync.');

    final deferred = await controller.syncNow();
    expect(deferred.completed, isTrue);
    expect(deferred.analyzedCloud, 0);
    expect(backend.analyzeCalls, 0);
    expect((await stack.detections.getDetection(cloudId))!.analysisState, AnalysisStates.queuedCloud);
    await waitUntil(() => controller.counts.pendingCloudAnalyses == 1);
    expect(controller.badgeState, SyncBadgeState.pending);

    final forced = await controller.syncNow(forceUploads: true);
    expect(forced.completed, isTrue);
    expect(forced.analyzedCloud, 1);
    expect(backend.analyzeCalls, 1);
    expect((await stack.detections.getDetection(cloudId))!.analysisState, AnalysisStates.completed);
    await waitUntil(() => controller.badgeState == SyncBadgeState.online && controller.counts.pendingTotal == 0);
  });

  test('SyncCountsRepository counts queue rows, pending cloud scans, queued assistant questions, images, conflicts and failed rows', () async {
    final repo = SyncCountsRepository(stack.db);
    final now = DateTime.now().toUtc();
    final emissions = <SyncCounts>[];
    final sub = repo.watch().listen(emissions.add);
    await waitUntil(() => emissions.isNotEmpty);
    expect(emissions.last.pendingTotal, 0);

    await stack.farms.createFarm(name: 'Counted Farm');
    await stack.assistant.sendMessage('Queued question', online: false, lowData: false);
    await stack.db.into(stack.db.chatMessages).insert(
          ChatMessagesCompanion.insert(
            id: 'pending-answer',
            role: 'assistant',
            content: 'Already answered',
            provider: const Value('knowledge_base'),
            createdAt: now.add(const Duration(seconds: 1)),
          ),
        );
    // A cloud scan queued for analysis but whose photo was already uploaded.
    await stack.db.into(stack.db.detections).insert(
          DetectionsCompanion.insert(
            id: 'cloud-1',
            diseaseKey: 'pending_analysis',
            diseaseName: 'Pending analysis',
            imagePath: 'x.jpg',
            remoteImageUrl: const Value('/uploads/x.jpg'),
            capturedAt: now,
            createdAt: now,
            updatedAt: now,
            analysisState: const Value(AnalysisStates.queuedCloud),
            imageUploadState: const Value(ImageUploadStates.uploaded),
            syncState: const Value(SyncStates.synced),
          ),
        );
    // A local-only completed scan with an unsent photo.
    await stack.db.into(stack.db.detections).insert(
          DetectionsCompanion.insert(
            id: 'local-1',
            diseaseKey: 'tomato_healthy',
            diseaseName: 'Tomato healthy',
            imagePath: 'y.jpg',
            capturedAt: now,
            createdAt: now,
            updatedAt: now,
            imageUploadState: const Value(ImageUploadStates.pending),
            syncState: const Value(SyncStates.pending),
          ),
        );
    // An uploaded photo is no longer pending.
    await stack.db.into(stack.db.detections).insert(
          DetectionsCompanion.insert(
            id: 'local-2',
            diseaseKey: 'tomato_healthy',
            diseaseName: 'Tomato healthy',
            imagePath: 'z.jpg',
            remoteImageUrl: const Value('/uploads/z.jpg'),
            capturedAt: now,
            createdAt: now,
            updatedAt: now,
            imageUploadState: const Value(ImageUploadStates.pending),
            syncState: const Value(SyncStates.synced),
          ),
        );
    await stack.db.into(stack.db.syncConflicts).insert(
          SyncConflictsCompanion.insert(
            id: 'farm_f1',
            entityType: 'farm',
            entityId: 'f1',
            localPayload: '{}',
            serverPayload: '{}',
            detectedAt: now,
          ),
        );
    await stack.db.into(stack.db.farms).insert(
          FarmsCompanion.insert(
            id: 'failed-farm',
            name: 'Failed Farm',
            createdAt: now,
            updatedAt: now,
            syncState: const Value(SyncStates.failed),
          ),
        );

    await waitUntil(() => emissions.last.conflicts == 1 && emissions.last.failed == 1);
    final counts = emissions.last;
    expect(counts.queueCount, 1);
    expect(counts.pendingCloudAnalyses, 1);
    expect(counts.queuedAssistant, 1);
    expect(counts.pendingImages, 1);
    expect(counts.conflicts, 1);
    expect(counts.unresolvedConflicts, 1);
    expect(counts.failed, 1);
    // pendingTotal = queue(1) + cloud(1) + assistant(1) + images(1)
    expect(counts.pendingTotal, 4);

    await sub.cancel();
  });
}
