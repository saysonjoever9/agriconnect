import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/network/connectivity_service.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import '../repositories/assistant_repository.dart';
import '../repositories/detection_repository.dart';
import '../repositories/farm_repository.dart';
import '../repositories/notification_repository.dart';
import '../repositories/settings_repository.dart';
import '../services/reminder_scheduler.dart';
import 'local_change_applier.dart';

class SyncRunResult {
  const SyncRunResult({
    required this.completed,
    this.skipped = false,
    this.error,
    this.pushed = 0,
    this.pulled = 0,
    this.conflicts = 0,
    this.uploadedImages = 0,
    this.analyzedCloud = 0,
    this.assistantSent = 0,
    this.notificationsAdded = 0,
    this.failedOperations = 0,
  });

  final bool completed;
  final bool skipped;
  final String? error;

  /// Operations acknowledged by the server (applied or conflict-resolved).
  final int pushed;
  final int pulled;
  final int conflicts;
  final int uploadedImages;
  final int analyzedCloud;
  final int assistantSent;
  final int notificationsAdded;

  /// Operations temporarily rejected and kept for a later retry.
  final int failedOperations;

  static SyncRunResult skip(String reason) => SyncRunResult(completed: false, skipped: true, error: reason);
}

class _SyncAbort implements Exception {
  _SyncAbort(this.message);
  final String message;
}

/// Durable, idempotent synchronisation.
///
/// Order of work in one cycle:
///  1. queued cloud leaf analyses (subject to data policy),
///  2. pending photo backups (subject to user preference and data policy),
///  3. push coalesced local operations in dependency order, in batches,
///  4. pull remote changes with a cursor and apply conflict rules,
///  5. send queued assistant questions,
///  6. refresh notifications / pending read receipts,
///  7. reconcile local reminder alarms with synced state.
class SyncEngine {
  SyncEngine({
    required this.db,
    required this.settings,
    required this.api,
    required this.detections,
    required this.assistant,
    required this.notifications,
    required this.farms,
    required this.applier,
    this.reminderScheduler,
  });

  final AppDatabase db;
  final SettingsRepository settings;
  final ApiClient api;
  final DetectionRepository detections;
  final AssistantRepository assistant;
  final NotificationRepository notifications;
  final FarmRepository farms;
  final LocalChangeApplier applier;
  final ReminderScheduler? reminderScheduler;

  Future<SyncRunResult>? _active;

  static const _entityOrder = {
    'farm': 0,
    'crop': 1,
    'reminder': 2,
    'activity': 3,
    'detection': 4,
  };

  /// Runs a sync. Concurrent callers share the in-flight cycle's result.
  Future<SyncRunResult> run({
    required ConnectivitySnapshot connectivity,
    required bool manual,
    bool forceUploads = false,
  }) {
    final active = _active;
    if (active != null) {
      return active.then((result) => SyncRunResult.skip('A sync is already running.'));
    }
    final future = _run(connectivity: connectivity, manual: manual, forceUploads: forceUploads);
    _active = future;
    future.whenComplete(() {
      if (identical(_active, future)) _active = null;
    }).ignore();
    return future;
  }

  Future<SyncRunResult> _run({
    required ConnectivitySnapshot connectivity,
    required bool manual,
    required bool forceUploads,
  }) async {
    final lowData = await settings.lowDataMode;
    final policy = await settings.syncPolicy;
    final onWifi = connectivity.isWifi;

    if (!connectivity.isOnline) {
      final message = connectivity.status == InternetStatus.backendUnavailable
          ? 'AgriConnect services cannot be reached right now. Your work is saved on this device.'
          : 'You are offline. Your work is saved on this device and will sync when you are online.';
      return SyncRunResult(completed: false, error: message);
    }
    if (!manual &&
        !shouldAutoSync(
          policy: policy,
          onWifi: connectivity.isWifi,
          onMobile: connectivity.isMobile,
        )) {
      return SyncRunResult.skip('Automatic sync is not allowed by the current sync policy.');
    }

    var uploadedImages = 0;
    var analyzedCloud = 0;
    var pushed = 0;
    var pulled = 0;
    var conflicts = 0;
    var assistantSent = 0;
    var notificationsAdded = 0;
    var failedOperations = 0;

    try {
      final deviceId = await settings.getOrCreateDeviceId();
      final backupImages = await settings.backupImages;

      // 1. Cloud analyses (photo bytes + result). Deferred in Low Data Mode on
      //    mobile unless the farmer explicitly confirmed this manual sync.
      final allowCloud = forceUploads ||
          LowDataPolicy.allowAutomaticCloudAnalysis(lowData: lowData, onWifi: onWifi);
      if (allowCloud) {
        final limit = forceUploads
            ? 5
            : LowDataPolicy.autoCloudAnalysisLimit(lowData, onWifi: onWifi);
        final queued = await detections.queuedCloudAnalyses(limit: limit < 1 ? 1 : limit);
        for (final row in queued) {
          if (row.cropSelected == null) continue;
          if (!await detections.imageExists(row.imagePath)) {
            await detections.markAnalysisFailed(
              row.id,
              'The photo for this scan is missing on this device. Delete it and take a new photo.',
              retryable: false,
            );
            continue;
          }
          try {
            final result = await detections.analyzeInCloud(
              imagePath: row.imagePath,
              crop: row.cropSelected!,
            );
            await detections.applyCloudResult(row.id, result);
            if (!backupImages) {
              await detections.markImageUnavailable(row.id, ImageUploadStates.disabled);
            }
            analyzedCloud++;
          } on ApiException catch (e) {
            if (e.isUnauthorized || e.isSessionExpired) rethrow;
            if (e.retryable) {
              await detections.markAnalysisFailed(row.id, e.message, retryable: true);
              // Network/service trouble: stop hammering the service this cycle.
              if (e.isNetwork || (e.statusCode ?? 0) >= 500 || e.statusCode == 429) break;
            } else {
              await detections.markAnalysisFailed(row.id, e.message, retryable: false);
            }
          }
        }
      }

      // 2. Photo backups. Without consent, pending photos are marked disabled.
      if (!backupImages) {
        final pending = await detections.pendingImageUploads(limit: 5000);
        for (final row in pending) {
          await detections.markImageUnavailable(row.id, ImageUploadStates.disabled);
        }
      } else {
        final allowImages = forceUploads ||
            LowDataPolicy.allowAutomaticImageUpload(lowData: lowData, onWifi: onWifi);
        if (allowImages) {
          final limit = forceUploads
              ? 20
              : LowDataPolicy.autoImageUploadLimit(lowData, onWifi: onWifi);
          final pending = await detections.pendingImageUploads(limit: limit < 1 ? 1 : limit);
          for (final row in pending) {
            if (!await detections.imageExists(row.imagePath)) {
              await detections.markImageUnavailable(row.id, ImageUploadStates.missing);
              continue;
            }
            try {
              final url = await detections.uploadImage(row.imagePath);
              await detections.markImageUploaded(row.id, url);
              uploadedImages++;
            } on ApiException catch (e) {
              if (e.isUnauthorized || e.isSessionExpired) rethrow;
              if ((e.statusCode ?? 0) == 422) {
                await detections.markImageUnavailable(row.id, ImageUploadStates.missing);
                continue;
              }
              if (e.isNetwork || e.retryable) break;
              // Other permanent upload errors: leave pending for a later retry
              // without blocking record sync.
              break;
            }
          }
        }
      }

      // 3. Push local operations in dependency order.
      final pushOutcome = await _pushQueue(
        deviceId: deviceId,
        manual: manual,
        lowData: lowData,
      );
      pushed = pushOutcome.pushed;
      conflicts += pushOutcome.conflicts;
      failedOperations += pushOutcome.failed;

      // 4. Pull remote changes.
      final pullOutcome = await _pull(lowData: lowData);
      pulled = pullOutcome.pulled;
      conflicts += pullOutcome.conflicts;

      // 5. Queued assistant questions.
      try {
        final context = lowData ? null : await _farmContext();
        assistantSent = await assistant.flushQueued(lowData: lowData, farmContext: context);
      } on ApiException catch (e) {
        if (e.isUnauthorized || e.isSessionExpired) rethrow;
        // Assistant delivery is retried on the next sync.
      }

      // 6. Notifications / read receipts.
      try {
        await notifications.flushPendingReads();
        notificationsAdded = await notifications.refreshAndNotify(lowData: lowData, force: manual);
      } on ApiException catch (e) {
        if (e.isUnauthorized || e.isSessionExpired) rethrow;
        // Inbox refresh is best-effort; cached notifications remain available.
      }

      // 7. Align local reminder alarms with any synced changes.
      try {
        await reminderScheduler?.reconcileAll();
      } catch (e) {
        debugPrint('Reminder reconciliation failed: $e');
      }

      return SyncRunResult(
        completed: true,
        pushed: pushed,
        pulled: pulled,
        conflicts: conflicts,
        uploadedImages: uploadedImages,
        analyzedCloud: analyzedCloud,
        assistantSent: assistantSent,
        notificationsAdded: notificationsAdded,
        failedOperations: failedOperations,
      );
    } on _SyncAbort catch (e) {
      return SyncRunResult(
        completed: false,
        error: e.message,
        pushed: pushed,
        pulled: pulled,
        conflicts: conflicts,
        uploadedImages: uploadedImages,
        analyzedCloud: analyzedCloud,
        assistantSent: assistantSent,
        notificationsAdded: notificationsAdded,
        failedOperations: failedOperations,
        // Surfacing partial info in error text helps the farmer know work was saved.
      );
    } on ApiException catch (e) {
      return SyncRunResult(
        completed: false,
        error: e.message,
        pushed: pushed,
        pulled: pulled,
        conflicts: conflicts,
        uploadedImages: uploadedImages,
        analyzedCloud: analyzedCloud,
        assistantSent: assistantSent,
        notificationsAdded: notificationsAdded,
        failedOperations: failedOperations,
      );
    } catch (e) {
      debugPrint('Sync failed unexpectedly: $e');
      return SyncRunResult(
        completed: false,
        error: 'Sync could not be completed. Your changes are still saved on this device.',
        pushed: pushed,
        pulled: pulled,
        conflicts: conflicts,
        uploadedImages: uploadedImages,
        analyzedCloud: analyzedCloud,
        assistantSent: assistantSent,
        notificationsAdded: notificationsAdded,
        failedOperations: failedOperations,
      );
    }
  }

  // ------------------------------------------------------------------- Push

  Future<({int pushed, int conflicts, int failed})> _pushQueue({
    required String deviceId,
    required bool manual,
    required bool lowData,
  }) async {
    final batchSize = LowDataPolicy.pushBatchSize(lowData).clamp(1, 100);
    final attempted = <String>{};
    var pushed = 0;
    var conflicts = 0;
    var failed = 0;

    for (var batchIndex = 0; batchIndex < 80; batchIndex++) {
      final rows = await db.select(db.syncQueue).get();
      final now = nowUtc();
      final eligible = rows.where((row) {
        if (attempted.contains(row.id)) return false;
        if (!manual && row.nextAttemptAt != null && row.nextAttemptAt!.isAfter(now)) return false;
        return true;
      }).toList()
        ..sort((a, b) {
          final pa = _entityOrder[a.entityType] ?? 99;
          final pb = _entityOrder[b.entityType] ?? 99;
          if (pa != pb) return pa.compareTo(pb);
          final ca = a.createdAt.compareTo(b.createdAt);
          if (ca != 0) return ca;
          return a.id.compareTo(b.id);
        });
      if (eligible.isEmpty) break;
      final batch = eligible.take(batchSize).toList();
      for (final row in batch) {
        attempted.add(row.id);
      }

      Map<String, dynamic> response;
      try {
        response = await api.postJson(
          '/sync/push',
          body: {
            'device_id': deviceId,
            'operations': batch.map(_operationJson).toList(),
          },
          timeout: const Duration(seconds: 40),
        ) as Map<String, dynamic>;
      } on ApiException catch (e) {
        if (e.isUnauthorized || e.isSessionExpired) rethrow;
        throw _SyncAbort(e.message);
      } catch (_) {
        throw _SyncAbort('The server returned an unexpected sync response.');
      }

      final rawResults = response['results'];
      if (rawResults is! List) {
        throw _SyncAbort('The server returned an unexpected sync response.');
      }
      final resultsById = <String, Map<String, dynamic>>{};
      for (final raw in rawResults) {
        if (raw is Map) {
          final map = raw.cast<String, dynamic>();
          final opId = map['operation_id'];
          if (opId is String) resultsById[opId] = map;
        }
      }

      for (final queued in batch) {
        final result = resultsById[queued.id];
        if (result == null) {
          await _recordRetryableRejection(
            queued,
            'The server did not confirm this change. It will be retried.',
          );
          failed++;
          continue;
        }
        final status = result['status'] as String? ?? 'rejected';
        if (status == 'applied' || status == 'duplicate') {
          final applied = await _markApplied(queued);
          if (applied) pushed++;
        } else if (status == 'conflict') {
          final serverRecord = result['server_record'];
          if (serverRecord is! Map) {
            await _recordRetryableRejection(queued, 'The server reported a conflict without a record.');
            failed++;
            continue;
          }
          final outcomes = await _resolvePushConflict(queued, serverRecord.cast<String, dynamic>());
          conflicts += outcomes;
          if (outcomes > 0) {
            pushed++;
          } else {
            failed++;
          }
        } else {
          final message = (result['error'] as String?) ?? 'The server rejected this change.';
          final retryable = result['retryable'] as bool? ?? false;
          if (retryable) {
            await _recordRetryableRejection(queued, message);
            failed++;
          } else {
            await _recordPermanentRejection(queued, message);
          }
        }
      }
    }
    return (pushed: pushed, conflicts: conflicts, failed: failed);
  }

  Map<String, dynamic> _operationJson(SyncQueueRow row) {
    Map<String, dynamic>? data;
    if (row.operation == 'upsert') {
      data = jsonDecode(row.payload) as Map<String, dynamic>;
    }
    return {
      'operation_id': row.id,
      'entity_type': row.entityType,
      'entity_id': row.entityId,
      'operation': row.operation,
      'updated_at': isoUtc(row.payloadUpdatedAt),
      'data': data,
    };
  }

  Future<SyncQueueRow?> _queueById(String id) {
    return (db.select(db.syncQueue)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<bool> _markApplied(SyncQueueRow queued) async {
    var applied = false;
    await db.transaction(() async {
      final current = await _queueById(queued.id);
      if (current == null) return; // A newer local edit replaced this operation.
      await (db.delete(db.syncQueue)..where((t) => t.id.equals(queued.id))).go();
      await _setEntitySyncState(
        queued.entityType,
        queued.entityId,
        state: SyncStates.synced,
        error: null,
        expectedUpdatedAt: queued.payloadUpdatedAt,
      );
      applied = true;
    });
    return applied;
  }

  Future<int> _resolvePushConflict(SyncQueueRow queued, Map<String, dynamic> serverRecord) async {
    var resolved = 0;
    await db.transaction(() async {
      final current = await _queueById(queued.id);
      if (current == null) return;
      await _upsertConflict(
        entityType: queued.entityType,
        entityId: queued.entityId,
        localPayload: current.payload,
        serverRecord: serverRecord,
      );
      await (db.delete(db.syncQueue)..where((t) => t.id.equals(queued.id))).go();
      await applier.applyServerRecord(queued.entityType, serverRecord);
      resolved = 1;
    });
    return resolved;
  }

  Future<void> _upsertConflict({
    required String entityType,
    required String entityId,
    required String localPayload,
    required Map<String, dynamic> serverRecord,
  }) async {
    await db.into(db.syncConflicts).insertOnConflictUpdate(
          SyncConflictsCompanion.insert(
            id: '${entityType}_$entityId',
            entityType: entityType,
            entityId: entityId,
            localPayload: localPayload,
            serverPayload: jsonEncode(serverRecord),
            detectedAt: nowUtc(),
          ),
        );
  }

  Future<void> _recordRetryableRejection(SyncQueueRow queued, String message) async {
    final attempts = queued.attempts + 1;
    final nextAttempt = nowUtc().add(retryBackoff(attempts));
    await db.transaction(() async {
      final current = await _queueById(queued.id);
      if (current == null) return;
      await (db.update(db.syncQueue)..where((t) => t.id.equals(queued.id))).write(
        SyncQueueCompanion(
          attempts: Value(attempts),
          nextAttemptAt: Value(nextAttempt),
          lastError: Value(message),
        ),
      );
      await _setEntitySyncState(
        queued.entityType,
        queued.entityId,
        state: SyncStates.failed,
        error: message,
        expectedUpdatedAt: queued.payloadUpdatedAt,
      );
    });
  }

  Future<void> _recordPermanentRejection(SyncQueueRow queued, String message) async {
    await db.transaction(() async {
      final current = await _queueById(queued.id);
      if (current == null) return;
      await (db.delete(db.syncQueue)..where((t) => t.id.equals(queued.id))).go();
      await _setEntitySyncState(
        queued.entityType,
        queued.entityId,
        state: SyncStates.failed,
        error: message,
        expectedUpdatedAt: queued.payloadUpdatedAt,
      );
    });
  }

  /// Retry delays for temporary rejections: 1 min, 5 min, 15 min, then hourly.
  static Duration retryBackoff(int attempts) {
    if (attempts <= 1) return const Duration(minutes: 1);
    if (attempts == 2) return const Duration(minutes: 5);
    if (attempts == 3) return const Duration(minutes: 15);
    return const Duration(hours: 1);
  }

  Future<void> _setEntitySyncState(
    String entityType,
    String entityId, {
    required String state,
    required String? error,
    required DateTime expectedUpdatedAt,
  }) async {
    switch (entityType) {
      case 'farm':
        await (db.update(db.farms)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(FarmsCompanion(syncState: Value(state), syncError: Value(error)));
        break;
      case 'crop':
        await (db.update(db.crops)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(CropsCompanion(syncState: Value(state), syncError: Value(error)));
        break;
      case 'activity':
        await (db.update(db.activities)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(ActivitiesCompanion(syncState: Value(state), syncError: Value(error)));
        break;
      case 'reminder':
        await (db.update(db.reminders)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(RemindersCompanion(syncState: Value(state), syncError: Value(error)));
        break;
      case 'detection':
        await (db.update(db.detections)
              ..where((t) => t.id.equals(entityId) & t.updatedAt.equals(expectedUpdatedAt)))
            .write(DetectionsCompanion(syncState: Value(state), syncError: Value(error)));
        break;
    }
  }

  // ------------------------------------------------------------------- Pull

  Future<({int pulled, int conflicts})> _pull({required bool lowData}) async {
    var cursor = await settings.getInt(SettingKeys.syncCursor);
    var pulled = 0;
    var conflicts = 0;
    final limit = LowDataPolicy.pullLimit(lowData).clamp(1, 500);

    for (var page = 0; page < 100; page++) {
      Map<String, dynamic> response;
      try {
        response = await api.getJson(
          '/sync/pull',
          query: {'cursor': cursor, 'limit': limit},
          timeout: const Duration(seconds: 40),
        ) as Map<String, dynamic>;
      } on ApiException catch (e) {
        if (e.isUnauthorized || e.isSessionExpired) rethrow;
        throw _SyncAbort(e.message);
      } catch (_) {
        throw _SyncAbort('The server returned an unexpected sync response.');
      }
      final rawChanges = response['changes'];
      final changes = rawChanges is List ? rawChanges : const <dynamic>[];
      await db.transaction(() async {
        for (final raw in changes) {
          if (raw is! Map) continue;
          final change = raw.cast<String, dynamic>();
          final entityType = change['entity_type'];
          final record = change['record'];
          if (entityType is! String || record is! Map) continue;
          final outcome = await applier.applyServerRecord(
            entityType,
            record.cast<String, dynamic>(),
          );
          pulled++;
          if (outcome == ApplyOutcome.conflictBackedUp) conflicts++;
        }
      });
      final newCursor = (response['cursor'] as num?)?.toInt() ?? cursor;
      cursor = newCursor;
      await settings.setInt(SettingKeys.syncCursor, newCursor);
      final hasMore = response['has_more'] as bool? ?? false;
      if (!hasMore) break;
    }
    return (pulled: pulled, conflicts: conflicts);
  }

  Future<String?> _farmContext() async {
    try {
      final farmRows = await farms.getFarms();
      if (farmRows.isEmpty) return null;
      final crops = await farms.getCrops();
      final parts = <String>[];
      for (final farm in farmRows.take(4)) {
        final names = crops.where((c) => c.farmId == farm.id).map((c) => c.name).toSet().take(3).join(', ');
        final where = (farm.location == null || farm.location!.isEmpty) ? '' : ' in ${farm.location}';
        parts.add('${farm.name}$where${names.isEmpty ? '' : ' (crops: $names)'}');
      }
      final text = 'Farmer farms: ${parts.join('; ')}.';
      return text.length > 900 ? text.substring(0, 900) : text;
    } catch (_) {
      return null;
    }
  }
}
