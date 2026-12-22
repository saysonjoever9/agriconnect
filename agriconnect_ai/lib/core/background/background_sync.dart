import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';
import 'package:workmanager/workmanager.dart';

import '../../core/auth/token_store.dart';
import '../../core/config/app_config.dart';
import '../../core/network/api_client.dart';
import '../../core/network/connectivity_service.dart';
import '../../core/notifications/local_notifier.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/storage/local_image_store.dart';
import '../../core/utils/time_utils.dart';
import '../../data/local/app_database.dart';
import '../../data/repositories/assistant_repository.dart';
import '../../data/repositories/detection_repository.dart';
import '../../data/repositories/farm_repository.dart';
import '../../data/repositories/notification_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/local_change_applier.dart';
import '../../data/sync/sync_engine.dart';

/// Registers periodic background sync (Android WorkManager / iOS BGTaskScheduler).
/// Failures are non-fatal: foreground sync still works if registration is
/// unsupported by the host platform.
Future<void> initializeBackgroundSync() async {
  try {
    await Workmanager().initialize(backgroundSyncCallbackDispatcher);
    await Workmanager().registerPeriodicTask(
      AppConfig.periodicSyncUniqueName,
      AppConfig.backgroundSyncTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.keep,
    );
  } catch (e) {
    debugPrint('Background sync registration unavailable: $e');
  }
}

@pragma('vm:entry-point')
void backgroundSyncCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != AppConfig.backgroundSyncTask && task != AppConfig.periodicSyncUniqueName) {
      return true;
    }
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
      return await runBackgroundSync();
    } catch (e) {
      debugPrint('Background sync failed: $e');
      return true;
    }
  });
}

/// Performs one automatic sync cycle in a background isolate.
///
/// Background cycles honour the saved sync policy, Low Data Mode, and photo
/// backup preference. They never download the on-device model or guides and
/// never display notifications directly (reminders are already scheduled with
/// the OS; inbox items are cached for the next foreground view).
Future<bool> runBackgroundSync() async {
  final db = AppDatabase.openDefault();
  ApiClient? api;
  ConnectivityService? connectivity;
  try {
    final tokens = SecureTokenStore();
    final stored = await tokens.read();
    if (stored == null) return true;
    final settings = SettingsRepository(db);
    await settings.ensureDefaults();

    connectivity = ConnectivityService(apiBaseUrl: AppConfig.apiBaseUrl);
    final snapshot = await connectivity.checkNow();
    if (!snapshot.isOnline) return true;

    final policy = await settings.syncPolicy;
    if (!shouldAutoSync(
      policy: policy,
      onWifi: snapshot.isWifi,
      onMobile: snapshot.isMobile,
    )) {
      return true;
    }

    api = ApiClient(baseUrl: AppConfig.apiBaseUrl, tokenStore: tokens);
    final images = LocalImageStore();
    final detections = DetectionRepository(db, api: api, images: images);
    final assistant = AssistantRepository(db, api);
    final notifications = NotificationRepository(db, api, settings, NoopNotifier());
    final farms = FarmRepository(db);
    final engine = SyncEngine(
      db: db,
      settings: settings,
      api: api,
      detections: detections,
      assistant: assistant,
      notifications: notifications,
      farms: farms,
      applier: LocalChangeApplier(db),
    );
    final result = await engine.run(
      connectivity: snapshot,
      manual: false,
      forceUploads: false,
    );
    if (result.completed) {
      final summary = _backgroundSummary(result);
      await settings.setDateTime(SettingKeys.lastSyncAt, nowUtc());
      await settings.set(SettingKeys.lastSyncSummary, summary);
      await settings.set(SettingKeys.lastSyncError, null);
      await settings.setDateTime(SettingKeys.lastSyncErrorAt, null);
    } else if (!result.skipped && result.error != null) {
      await settings.set(SettingKeys.lastSyncError, result.error);
      await settings.setDateTime(SettingKeys.lastSyncErrorAt, nowUtc());
    }
    return true;
  } catch (e) {
    debugPrint('Background sync error: $e');
    return true;
  } finally {
    api?.dispose();
    await connectivity?.dispose();
    await db.close();
  }
}

String _backgroundSummary(SyncRunResult r) {
  final parts = <String>[];
  if (r.pushed > 0) parts.add('${r.pushed} sent');
  if (r.pulled > 0) parts.add('${r.pulled} received');
  if (r.uploadedImages > 0) parts.add('${r.uploadedImages} photo${r.uploadedImages == 1 ? '' : 's'} backed up');
  if (r.analyzedCloud > 0) parts.add('${r.analyzedCloud} cloud scan${r.analyzedCloud == 1 ? '' : 's'}');
  if (r.conflicts > 0) parts.add('${r.conflicts} conflict${r.conflicts == 1 ? '' : 's'}');
  return parts.isEmpty ? 'Everything is up to date' : parts.join(' · ');
}

/// Exposed for tests that need a deterministic device id independent of
/// background task registration.
String newDeviceId() => const Uuid().v4();
