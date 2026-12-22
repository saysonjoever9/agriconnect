import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/network/api_client.dart';
import '../../core/storage/local_image_store.dart';
import '../../core/utils/time_utils.dart';
import '../ai/prediction_logic.dart';
import '../local/app_database.dart';
import 'sync_queue_writer.dart';

/// Offline-first storage for leaf scans.
///
/// A detection row is always created locally first. On-device results are
/// complete immediately; cloud scans are stored as `queued_cloud` and analyzed
/// by the sync engine when connectivity and data policies allow it. Photo
/// backup is a separate, optional state so a failed image upload never blocks
/// record sync.
class DetectionRepository {
  DetectionRepository(this.db, {required this.api, required this.images})
      : _queue = SyncQueueWriter(db);

  final AppDatabase db;
  final ApiClient api;
  final LocalImageStore images;
  final SyncQueueWriter _queue;

  Stream<List<DetectionRow>> watchDetections({int limit = 100}) {
    return (db.select(db.detections)
          ..where((t) => t.deleted.equals(false))
          ..orderBy([
            (t) => OrderingTerm.desc(t.capturedAt),
            (t) => OrderingTerm.desc(t.createdAt),
          ])
          ..limit(limit))
        .watch();
  }

  Future<List<DetectionRow>> getDetections({int limit = 100}) {
    return (db.select(db.detections)
          ..where((t) => t.deleted.equals(false))
          ..orderBy([
            (t) => OrderingTerm.desc(t.capturedAt),
            (t) => OrderingTerm.desc(t.createdAt),
          ])
          ..limit(limit))
        .get();
  }

  Stream<DetectionRow?> watchDetection(String id) {
    return (db.select(db.detections)..where((t) => t.id.equals(id))).watchSingleOrNull();
  }

  Future<DetectionRow?> getDetection(String id) {
    return (db.select(db.detections)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<int> countDetections() async {
    final rows = await (db.select(db.detections)..where((t) => t.deleted.equals(false))).get();
    return rows.length;
  }

  Future<bool> imageExists(String path) => images.exists(path);

  /// Saves an on-device classification result and queues it for sync.
  Future<String> saveOnDeviceResult({
    required PredictionResult result,
    required String imagePath,
    String? farmId,
    String? notes,
    DateTime? capturedAt,
    bool backupImage = true,
  }) async {
    final id = const Uuid().v4();
    final now = nowUtc();
    final captured = (capturedAt ?? now).toUtc();
    await db.transaction(() async {
      await db.into(db.detections).insert(
            DetectionsCompanion.insert(
              id: id,
              farmId: Value(farmId),
              cropSelected: Value(result.cropSelected),
              cropPredicted: Value(result.cropPredicted),
              diseaseKey: result.diseaseKey,
              diseaseName: result.diseaseName,
              confidence: Value(result.confidence),
              uncertain: Value(result.uncertain),
              source: Value('on_device'),
              modelVersion: Value(result.modelVersion),
              imagePath: imagePath,
              notes: Value(_clean(notes)),
              capturedAt: captured,
              createdAt: now,
              updatedAt: now,
              analysisState: const Value(AnalysisStates.completed),
              imageUploadState: Value(backupImage ? ImageUploadStates.pending : ImageUploadStates.disabled),
            ),
          );
      final row = await getDetection(id);
      await _queue.enqueue(
        entityType: 'detection',
        entityId: id,
        operation: 'upsert',
        data: _queue.detectionPayload(row!),
        updatedAt: now,
      );
    });
    return id;
  }

  /// Creates a local placeholder for a cloud scan. The record is not sent to
  /// the server until an analysis result exists.
  Future<String> queueCloudDetection({
    required String cropSelected,
    required String imagePath,
    String? farmId,
    String? notes,
    DateTime? capturedAt,
  }) async {
    final id = const Uuid().v4();
    final now = nowUtc();
    final captured = (capturedAt ?? now).toUtc();
    await db.into(db.detections).insert(
          DetectionsCompanion.insert(
            id: id,
            farmId: Value(farmId),
            cropSelected: Value(cropSelected),
            cropPredicted: const Value(null),
            diseaseKey: 'pending_analysis',
            diseaseName: 'Waiting for cloud analysis',
            confidence: const Value(0),
            uncertain: const Value(false),
            source: const Value('cloud'),
            modelVersion: const Value(null),
            imagePath: imagePath,
            notes: Value(_clean(notes)),
            capturedAt: captured,
            createdAt: now,
            updatedAt: now,
            syncState: const Value(SyncStates.synced),
            analysisState: const Value(AnalysisStates.queuedCloud),
            imageUploadState: const Value(ImageUploadStates.pending),
          ),
        );
    return id;
  }

  /// Stores a successful cloud analysis and queues the final record for sync.
  Future<void> applyCloudResult(String id, Map<String, dynamic> result) async {
    await db.transaction(() async {
      final existing = await getDetection(id);
      if (existing == null || existing.deleted) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
        DetectionsCompanion(
          cropSelected: Value((result['crop_selected'] as String?) ?? existing.cropSelected),
          cropPredicted: Value(result['crop_predicted'] as String?),
          diseaseKey: Value(result['disease_key'] as String? ?? 'uncertain'),
          diseaseName: Value(result['disease_name'] as String? ?? 'Uncertain result'),
          confidence: Value((result['confidence'] as num?)?.toDouble() ?? 0),
          uncertain: Value(result['uncertain'] as bool? ?? false),
          source: const Value('cloud'),
          modelVersion: Value(result['model_version'] as String?),
          analysisState: const Value(AnalysisStates.completed),
          analysisError: const Value(null),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getDetection(id);
      await _queue.enqueue(
        entityType: 'detection',
        entityId: id,
        operation: 'upsert',
        data: _queue.detectionPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  /// Marks a queued cloud scan as failed (e.g. unsupported crop or invalid
  /// image). Network failures should leave the row queued instead.
  Future<void> markAnalysisFailed(String id, String message, {bool retryable = false}) async {
    await db.transaction(() async {
      final existing = await getDetection(id);
      if (existing == null) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
        DetectionsCompanion(
          analysisState: Value(retryable ? AnalysisStates.queuedCloud : AnalysisStates.failed),
          analysisError: Value(message),
          updatedAt: Value(updatedAt),
        ),
      );
    });
  }

  Future<void> retryCloudAnalysis(String id) async {
    final existing = await getDetection(id);
    if (existing == null) return;
    if (existing.cropSelected == null) return;
    if (!await images.exists(existing.imagePath)) return;
    final updatedAt = bumpTimestamp(existing.updatedAt);
    await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
      DetectionsCompanion(
        analysisState: const Value(AnalysisStates.queuedCloud),
        analysisError: const Value(null),
        updatedAt: Value(updatedAt),
      ),
    );
  }

  Future<void> updateNotes(String id, String? notes) async {
    await db.transaction(() async {
      final existing = await getDetection(id);
      if (existing == null || existing.deleted) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
        DetectionsCompanion(
          notes: Value(_clean(notes)),
          updatedAt: Value(updatedAt),
        ),
      );
      if (existing.analysisState == AnalysisStates.completed) {
        final row = await getDetection(id);
        await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
          const DetectionsCompanion(
            syncState: Value(SyncStates.pending),
            syncError: Value(null),
          ),
        );
        await _queue.enqueue(
          entityType: 'detection',
          entityId: id,
          operation: 'upsert',
          data: _queue.detectionPayload(row!),
          updatedAt: updatedAt,
        );
      }
    });
  }

  Future<void> deleteDetection(String id) async {
    await db.transaction(() async {
      final existing = await getDetection(id);
      if (existing == null) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
        DetectionsCompanion(
          deleted: const Value(true),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      await _queue.enqueueDelete(entityType: 'detection', entityId: id, updatedAt: updatedAt);
      await images.deleteImage(existing.imagePath);
    });
  }

  Future<List<DetectionRow>> queuedCloudAnalyses({int limit = 5}) {
    return (db.select(db.detections)
          ..where((t) =>
              t.deleted.equals(false) &
              t.analysisState.equals(AnalysisStates.queuedCloud) &
              t.cropSelected.isNotNull())
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
          ..limit(limit))
        .get();
  }

  Future<List<DetectionRow>> pendingImageUploads({int limit = 5}) {
    return (db.select(db.detections)
          ..where((t) =>
              t.deleted.equals(false) &
              t.analysisState.equals(AnalysisStates.completed) &
              t.imageUploadState.equals(ImageUploadStates.pending) &
              t.remoteImageUrl.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.capturedAt)])
          ..limit(limit))
        .get();
  }

  Future<void> markImageUploaded(String id, String url) async {
    await db.transaction(() async {
      final existing = await getDetection(id);
      if (existing == null || existing.deleted) return;
      final updatedAt = bumpTimestamp(existing.updatedAt);
      await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
        DetectionsCompanion(
          remoteImageUrl: Value(url),
          imageUploadState: const Value(ImageUploadStates.uploaded),
          updatedAt: Value(updatedAt),
          syncState: const Value(SyncStates.pending),
          syncError: const Value(null),
        ),
      );
      final row = await getDetection(id);
      await _queue.enqueue(
        entityType: 'detection',
        entityId: id,
        operation: 'upsert',
        data: _queue.detectionPayload(row!),
        updatedAt: updatedAt,
      );
    });
  }

  Future<void> markImageUnavailable(String id, String state) async {
    await (db.update(db.detections)..where((t) => t.id.equals(id))).write(
      DetectionsCompanion(imageUploadState: Value(state)),
    );
  }

  /// Uploads the local photo to the backend and returns its public URL.
  Future<String> uploadImage(String imagePath) async {
    final file = File(imagePath);
    if (!await file.exists()) {
      throw StateError('Local photo is missing');
    }
    final data = await api.postMultipart(
      '/uploads/detection-image',
      fields: const {},
      fileField: 'image',
      filePath: imagePath,
      filename: 'leaf.jpg',
    ) as Map<String, dynamic>;
    return data['url'] as String;
  }

  /// Calls the stateless cloud classifier. Returns the parsed response.
  Future<Map<String, dynamic>> analyzeInCloud({
    required String imagePath,
    required String crop,
  }) async {
    final data = await api.postMultipart(
      '/detections/analyze',
      fields: {'crop': crop},
      fileField: 'image',
      filePath: imagePath,
      filename: 'leaf.jpg',
      timeout: const Duration(seconds: 90),
    );
    return data as Map<String, dynamic>;
  }

  static String? _clean(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  static Map<String, dynamic> decodePayload(String raw) =>
      jsonDecode(raw) as Map<String, dynamic>;
}
