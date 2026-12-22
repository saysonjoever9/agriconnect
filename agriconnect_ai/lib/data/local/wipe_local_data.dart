import '../local/app_database.dart';

/// Deletes every user-specific local row. Used when a different account signs
/// in and on logout, so one farmer's cached records never leak to another.
Future<void> wipeLocalDatabase(AppDatabase db) async {
  await db.transaction(() async {
    await db.delete(db.syncQueue).go();
    await db.delete(db.syncConflicts).go();
    await db.delete(db.detections).go();
    await db.delete(db.activities).go();
    await db.delete(db.reminders).go();
    await db.delete(db.crops).go();
    await db.delete(db.farms).go();
    await db.delete(db.weatherSnapshots).go();
    await db.delete(db.marketPrices).go();
    await db.delete(db.guides).go();
    await db.delete(db.diseaseReferences).go();
    await db.delete(db.sensorReadings).go();
    await db.delete(db.sensorDevices).go();
    await db.delete(db.chatMessages).go();
    await db.delete(db.appNotifications).go();
    await db.delete(db.aiModels).go();
    await db.delete(db.appSettings).go();
  });
}
