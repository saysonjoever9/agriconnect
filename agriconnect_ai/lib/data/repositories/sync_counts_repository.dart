import '../local/app_database.dart';

class SyncCounts {
  const SyncCounts({
    this.queueCount = 0,
    this.pendingImages = 0,
    this.pendingCloudAnalyses = 0,
    this.queuedAssistant = 0,
    this.conflicts = 0,
    this.failed = 0,
  });

  final int queueCount;
  final int pendingImages;
  final int pendingCloudAnalyses;
  final int queuedAssistant;
  final int conflicts;
  final int failed;

  int get pendingTotal => queueCount + pendingCloudAnalyses + queuedAssistant + pendingImages;
  int get unresolvedConflicts => conflicts;

  static const empty = SyncCounts();
}

/// Watches lightweight counts that drive the connectivity badge and sync UI.
class SyncCountsRepository {
  SyncCountsRepository(this.db);
  final AppDatabase db;

  Stream<SyncCounts> watch() {
    return db
        .customSelect(
          '''
          SELECT
            (SELECT COUNT(*) FROM sync_queue) AS queue_count,
            (SELECT COUNT(*) FROM detections
              WHERE deleted = 0 AND image_upload_state = 'pending' AND remote_image_url IS NULL) AS pending_images,
            (SELECT COUNT(*) FROM detections
              WHERE deleted = 0 AND analysis_state = 'queued_cloud') AS pending_cloud,
            (SELECT COUNT(*) FROM chat_messages
              WHERE role = 'user' AND provider = 'queued') AS queued_assistant,
            (SELECT COUNT(*) FROM sync_conflicts) AS conflicts,
            ((SELECT COUNT(*) FROM farms WHERE sync_state = 'failed') +
             (SELECT COUNT(*) FROM crops WHERE sync_state = 'failed') +
             (SELECT COUNT(*) FROM activities WHERE sync_state = 'failed') +
             (SELECT COUNT(*) FROM reminders WHERE sync_state = 'failed') +
             (SELECT COUNT(*) FROM detections WHERE sync_state = 'failed')) AS failed_count
          ''',
          readsFrom: {
            db.syncQueue,
            db.detections,
            db.chatMessages,
            db.syncConflicts,
            db.farms,
            db.crops,
            db.activities,
            db.reminders,
            db.appSettings,
          },
        )
        .watchSingle()
        .map((row) {
          int read(String key) {
            final value = row.data[key];
            if (value is int) return value;
            if (value is num) return value.toInt();
            return int.tryParse('$value') ?? 0;
          }

          return SyncCounts(
            queueCount: read('queue_count'),
            pendingImages: read('pending_images'),
            pendingCloudAnalyses: read('pending_cloud'),
            queuedAssistant: read('queued_assistant'),
            conflicts: read('conflicts'),
            failed: read('failed_count'),
          );
        });
  }
}
