import 'dart:convert';
import 'dart:io';

import 'package:agriconnect_ai/core/storage/local_image_store.dart';
import 'package:agriconnect_ai/data/ai/prediction_logic.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/detection_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_support.dart';

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LocalImageStore store;
  late DetectionRepository detections;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = AppDatabase.memory();
    tempDir = await Directory.systemTemp.createTemp('agriconnect_det_');
    store = LocalImageStore(baseDir: tempDir);
    detections = DetectionRepository(db, api: apiWith((_) async => jsonResponse({})), images: store);
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<String> savedPhoto({bool lowData = false}) async {
    final saved = await store.saveCapturedImage(jpegBytes(width: 160, height: 120), lowData: lowData);
    return saved.path;
  }

  test('on-device result is saved locally, marked completed, and queued for sync', () async {
    final result = predictionFromRawScores(
      [0.02, 0.90, 0.05, 0.03],
      cropSelected: 'Tomato',
      metadata: tinyMetadata(),
    );
    final photo = await savedPhoto();
    final id = await detections.saveOnDeviceResult(
      result: result,
      imagePath: photo,
      farmId: 'farm-1',
      notes: '  lower leaves  ',
    );

    final row = (await detections.getDetection(id))!;
    expect(row.cropSelected, 'Tomato');
    expect(row.diseaseKey, 'tomato_blight');
    expect(row.diseaseName, 'Tomato late blight');
    expect(row.uncertain, isFalse);
    expect(row.source, 'on_device');
    expect(row.analysisState, AnalysisStates.completed);
    expect(row.imageUploadState, ImageUploadStates.pending);
    expect(row.notes, 'lower leaves');
    expect(row.syncState, SyncStates.pending);

    final queue = await db.select(db.syncQueue).get();
    expect(queue, hasLength(1));
    expect(queue.single.entityType, 'detection');
    expect(queue.single.operation, 'upsert');
    final payload = jsonDecode(queue.single.payload) as Map<String, dynamic>;
    expect(payload['disease_key'], 'tomato_blight');
    expect(payload['image_url'], isNull);
    expect(payload['farm_id'], 'farm-1');
  });

  test('uncertain on-device results are still saved and synced', () async {
    final result = predictionFromRawScores(
      [0.20, 0.35, 0.25, 0.20],
      cropSelected: 'Tomato',
      metadata: tinyMetadata(),
    );
    expect(result.uncertain, isTrue);
    final id = await detections.saveOnDeviceResult(
      result: result,
      imagePath: await savedPhoto(),
      backupImage: false,
    );
    final row = (await detections.getDetection(id))!;
    expect(row.uncertain, isTrue);
    expect(row.diseaseKey, 'uncertain');
    expect(row.diseaseName, 'Uncertain result');
    expect(row.imageUploadState, ImageUploadStates.disabled);
    expect(await detections.pendingImageUploads(), isEmpty);
    expect(await detections.queuedCloudAnalyses(), isEmpty);
  });

  test('cloud scan placeholder is not queued until analysis completes', () async {
    final photo = await savedPhoto();
    final id = await detections.queueCloudDetection(
      cropSelected: 'Tomato',
      imagePath: photo,
      farmId: 'farm-1',
    );
    var row = (await detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.queuedCloud);
    expect(row.diseaseKey, 'pending_analysis');
    expect(row.syncState, SyncStates.synced);
    expect(await db.select(db.syncQueue).get(), isEmpty);
    expect((await detections.queuedCloudAnalyses()).map((r) => r.id), [id]);
    expect(await detections.pendingImageUploads(), isEmpty, reason: 'only completed scans upload photos in this model');

    await detections.applyCloudResult(id, {
      'crop_selected': 'Tomato',
      'crop_predicted': 'Tomato',
      'disease_key': 'tomato_late_blight',
      'disease_name': 'Tomato late blight',
      'confidence': 0.92,
      'uncertain': false,
      'model_version': 'server-1',
    });
    row = (await detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.completed);
    expect(row.diseaseKey, 'tomato_late_blight');
    expect(row.source, 'cloud');
    expect(row.syncState, SyncStates.pending);
    expect(await detections.queuedCloudAnalyses(), isEmpty);
    final queue = await db.select(db.syncQueue).get();
    expect(queue.single.entityType, 'detection');
    expect(await detections.pendingImageUploads(), [hasId(id)]);
  });

  test('failed analysis can be retried only while the photo exists', () async {
    final photo = await savedPhoto();
    final id = await detections.queueCloudDetection(cropSelected: 'Tomato', imagePath: photo);
    await detections.markAnalysisFailed(id, 'Unsupported crop', retryable: false);
    var row = (await detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.failed);
    expect(row.analysisError, 'Unsupported crop');
    expect(await detections.queuedCloudAnalyses(), isEmpty);

    await detections.retryCloudAnalysis(id);
    row = (await detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.queuedCloud);
    expect(row.analysisError, isNull);

    // Retryable failures stay queued with the error message.
    await detections.markAnalysisFailed(id, 'Service unavailable', retryable: true);
    row = (await detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.queuedCloud);
    expect(row.analysisError, 'Service unavailable');

    // If the local photo is gone, retry is a no-op.
    await store.deleteImage(photo);
    await detections.markAnalysisFailed(id, 'Unsupported crop', retryable: false);
    await detections.retryCloudAnalysis(id);
    row = (await detections.getDetection(id))!;
    expect(row.analysisState, AnalysisStates.failed);
  });

  test('notes update queues only for completed scans', () async {
    final cloudId = await detections.queueCloudDetection(cropSelected: 'Tomato', imagePath: await savedPhoto());
    await detections.updateNotes(cloudId, 'Before result');
    expect(await db.select(db.syncQueue).get(), isEmpty);
    expect((await detections.getDetection(cloudId))!.notes, 'Before result');
  });

  test('photo upload state transitions and deletion removes the local file', () async {
    final photo = await savedPhoto();
    final result = predictionFromRawScores([0.02, 0.90, 0.05, 0.03], cropSelected: 'Tomato', metadata: tinyMetadata());
    final id = await detections.saveOnDeviceResult(result: result, imagePath: photo);
    expect((await detections.pendingImageUploads()).single.id, id);

    await detections.markImageUploaded(id, '/uploads/detections/a.jpg');
    var row = (await detections.getDetection(id))!;
    expect(row.imageUploadState, ImageUploadStates.uploaded);
    expect(row.remoteImageUrl, '/uploads/detections/a.jpg');
    expect(row.syncState, SyncStates.pending);
    expect(await detections.pendingImageUploads(), isEmpty);
    final payload = jsonDecode((await db.select(db.syncQueue).get()).single.payload) as Map<String, dynamic>;
    expect(payload['image_url'], '/uploads/detections/a.jpg');

    await detections.deleteDetection(id);
    expect(await detections.getDetection(id), isA<DetectionRow>().having((r) => r.deleted, 'deleted', isTrue));
    expect(await detections.getDetections(), isEmpty);
    expect(File(photo).existsSync(), isFalse);
    final deleteOp = (await db.select(db.syncQueue).get()).single;
    expect(deleteOp.operation, 'delete');
  });
}

Matcher hasId(String id) => isA<DetectionRow>().having((r) => r.id, 'id', id);
