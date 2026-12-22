import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';

/// Serializes domain rows into the wire format expected by the backend and
/// writes coalesced operations into the durable sync queue.
class SyncQueueWriter {
  SyncQueueWriter(this.db);

  final AppDatabase db;

  Map<String, dynamic> farmPayload(FarmRow row) => {
        'name': row.name,
        'location': row.location,
        'latitude': row.latitude,
        'longitude': row.longitude,
        'size_hectares': row.sizeHectares,
        'notes': row.notes,
        'created_at': isoUtc(row.createdAt),
      };

  Map<String, dynamic> cropPayload(CropRow row) => {
        'farm_id': row.farmId,
        'name': row.name,
        'variety': row.variety,
        'area_hectares': row.areaHectares,
        'planted_on': dateOnlyOrNull(row.plantedOn),
        'expected_harvest_on': dateOnlyOrNull(row.expectedHarvestOn),
        'status': row.status,
        'notes': row.notes,
        'created_at': isoUtc(row.createdAt),
      };

  Map<String, dynamic> activityPayload(ActivityRow row) => {
        'farm_id': row.farmId,
        'crop_id': row.cropId,
        'type': row.type,
        'title': row.title,
        'notes': row.notes,
        'performed_at': isoUtc(row.performedAt),
        'created_at': isoUtc(row.createdAt),
      };

  Map<String, dynamic> reminderPayload(ReminderRow row) => {
        'farm_id': row.farmId,
        'title': row.title,
        'notes': row.notes,
        'due_at': isoUtc(row.dueAt),
        'completed': row.completed,
        'completed_at': isoUtcOrNull(row.completedAt),
        'created_at': isoUtc(row.createdAt),
      };

  Map<String, dynamic> detectionPayload(DetectionRow row) => {
        'farm_id': row.farmId,
        'crop_selected': row.cropSelected,
        'crop_predicted': row.cropPredicted,
        'disease_key': row.diseaseKey,
        'disease_name': row.diseaseName,
        'confidence': row.confidence,
        'uncertain': row.uncertain,
        'source': row.source,
        'model_version': row.modelVersion,
        'image_url': row.remoteImageUrl,
        'notes': row.notes,
        'captured_at': isoUtc(row.capturedAt),
        'created_at': isoUtc(row.createdAt),
      };

  Map<String, dynamic> payloadFor(String entityType, Object row) {
    switch (entityType) {
      case 'farm':
        return farmPayload(row as FarmRow);
      case 'crop':
        return cropPayload(row as CropRow);
      case 'activity':
        return activityPayload(row as ActivityRow);
      case 'reminder':
        return reminderPayload(row as ReminderRow);
      case 'detection':
        return detectionPayload(row as DetectionRow);
      default:
        throw ArgumentError('Unknown entity type $entityType');
    }
  }

  Future<void> enqueue({
    required String entityType,
    required String entityId,
    required String operation,
    required Map<String, dynamic>? data,
    required DateTime updatedAt,
  }) async {
    final payload = jsonEncode({
      'id': entityId,
      'updated_at': isoUtc(updatedAt),
      ...?data,
    });
    await db.transaction(() async {
      final existing = await (db.select(db.syncQueue)
            ..where((t) => t.entityType.equals(entityType) & t.entityId.equals(entityId)))
          .getSingleOrNull();
      final createdAt = existing?.createdAt ?? nowUtc();
      if (existing != null) {
        // Coalesce rapid edits into one pending operation per record. The queue
        // row id doubles as the server-side idempotency key, so a changed
        // payload gets a fresh operation id: retries of *this* payload reuse
        // it, while a replay of an older, already-processed payload can never
        // mask the newer edit.
        await (db.delete(db.syncQueue)..where((t) => t.id.equals(existing.id))).go();
      }
      await db.into(db.syncQueue).insert(
            SyncQueueCompanion.insert(
              id: const Uuid().v4(),
              entityType: entityType,
              entityId: entityId,
              operation: operation,
              payload: payload,
              payloadUpdatedAt: updatedAt.toUtc(),
              createdAt: createdAt,
            ),
          );
    });
  }

  /// Re-enqueue an entity directly from its current soft-deleted row.
  Future<void> enqueueDelete({
    required String entityType,
    required String entityId,
    required DateTime updatedAt,
  }) =>
      enqueue(
        entityType: entityType,
        entityId: entityId,
        operation: 'delete',
        data: null,
        updatedAt: updatedAt,
      );
}
