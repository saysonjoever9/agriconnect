import 'package:drift/drift.dart';

import '../local/app_database.dart';
import '../sync/local_change_applier.dart';

/// Reads and resolves sync conflicts. The server version is already applied
/// locally when a conflict is recorded; "Keep server" simply discards the
/// saved local copy, while "Re-apply mine" writes the local values back and
/// queues them as a new, newer revision.
class ConflictRepository {
  ConflictRepository(this.db, this.applier);

  final AppDatabase db;
  final LocalChangeApplier applier;

  Stream<List<SyncConflictRow>> watchConflicts() {
    return (db.select(db.syncConflicts)..orderBy([(t) => OrderingTerm.desc(t.detectedAt)])).watch();
  }

  Future<List<SyncConflictRow>> getConflicts() {
    return (db.select(db.syncConflicts)..orderBy([(t) => OrderingTerm.desc(t.detectedAt)])).get();
  }

  Future<SyncConflictRow?> getConflict(String id) {
    return (db.select(db.syncConflicts)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<void> keepServer(String conflictId) async {
    await (db.delete(db.syncConflicts)..where((t) => t.id.equals(conflictId))).go();
  }

  Future<bool> reapplyMine(String conflictId) async {
    final conflict = await getConflict(conflictId);
    if (conflict == null) return false;
    var ok = false;
    await db.transaction(() async {
      ok = await applier.reapplyLocalPayload(
        entityType: conflict.entityType,
        localPayload: conflict.localPayload,
      );
      if (ok) {
        await (db.delete(db.syncConflicts)..where((t) => t.id.equals(conflictId))).go();
      }
    });
    return ok;
  }
}
