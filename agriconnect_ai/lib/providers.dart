import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/auth/token_store.dart';
import 'core/config/app_config.dart';
import 'core/network/api_client.dart';
import 'core/network/connectivity_service.dart';
import 'core/notifications/local_notifier.dart';
import 'core/storage/local_image_store.dart';
import 'data/ai/model_manager.dart';
import 'data/ai/tflite_classifier.dart';
import 'data/local/app_database.dart';
import 'data/repositories/assistant_repository.dart';
import 'data/repositories/conflict_repository.dart';
import 'data/repositories/content_repository.dart';
import 'data/repositories/detection_repository.dart';
import 'data/repositories/farm_repository.dart';
import 'data/repositories/iot_repository.dart';
import 'data/repositories/market_repository.dart';
import 'data/repositories/notification_repository.dart';
import 'data/repositories/reminder_repository.dart';
import 'data/repositories/settings_repository.dart';
import 'data/repositories/sync_counts_repository.dart';
import 'data/repositories/weather_repository.dart';
import 'data/services/auth_controller.dart';
import 'data/services/reminder_scheduler.dart';
import 'data/sync/local_change_applier.dart';
import 'data/sync/sync_controller.dart';
import 'data/sync/sync_engine.dart';

// ---------------------------------------------------------------- Foundation

/// Overridden in `main()` with the on-device database (and in tests with an
/// in-memory or temporary-file database).
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  throw UnimplementedError('appDatabaseProvider must be overridden');
});

final localImageStoreProvider = Provider<LocalImageStore>((ref) => LocalImageStore());

final tokenStoreProvider = Provider<TokenStore>((ref) => SecureTokenStore());

final apiClientProvider = Provider<ApiClient>((ref) {
  final api = ApiClient(baseUrl: AppConfig.apiBaseUrl, tokenStore: ref.watch(tokenStoreProvider));
  ref.onDispose(api.dispose);
  return api;
});

final localNotifierProvider = Provider<LocalNotifier>((ref) => FlutterLocalNotifier());

// ---------------------------------------------------------------- Repositories

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(appDatabaseProvider)),
);

final contentRepositoryProvider = Provider<ContentRepository>(
  (ref) => ContentRepository(ref.watch(appDatabaseProvider), ref.watch(apiClientProvider)),
);

final farmRepositoryProvider = Provider<FarmRepository>(
  (ref) => FarmRepository(ref.watch(appDatabaseProvider)),
);

final reminderRepositoryProvider = Provider<ReminderRepository>(
  (ref) => ReminderRepository(ref.watch(appDatabaseProvider)),
);

final reminderSchedulerProvider = Provider<ReminderScheduler>((ref) {
  return ReminderScheduler(
    repository: ref.watch(reminderRepositoryProvider),
    notifier: ref.watch(localNotifierProvider),
    settings: ref.watch(settingsRepositoryProvider),
  );
});

final detectionRepositoryProvider = Provider<DetectionRepository>((ref) {
  return DetectionRepository(
    ref.watch(appDatabaseProvider),
    api: ref.watch(apiClientProvider),
    images: ref.watch(localImageStoreProvider),
  );
});

final weatherRepositoryProvider = Provider<WeatherRepository>(
  (ref) => WeatherRepository(ref.watch(appDatabaseProvider), ref.watch(apiClientProvider)),
);

final marketRepositoryProvider = Provider<MarketRepository>(
  (ref) => MarketRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(apiClientProvider),
    ref.watch(settingsRepositoryProvider),
  ),
);

final assistantRepositoryProvider = Provider<AssistantRepository>(
  (ref) => AssistantRepository(ref.watch(appDatabaseProvider), ref.watch(apiClientProvider)),
);

final notificationRepositoryProvider = Provider<NotificationRepository>((ref) {
  return NotificationRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(apiClientProvider),
    ref.watch(settingsRepositoryProvider),
    ref.watch(localNotifierProvider),
  );
});

final iotRepositoryProvider = Provider<IotRepository>((ref) {
  final repo = IotRepository(
    db: ref.watch(appDatabaseProvider),
    api: ref.watch(apiClientProvider),
    tokens: ref.watch(tokenStoreProvider),
  );
  ref.onDispose(() {
    repo.dispose();
  });
  return repo;
});

final modelManagerProvider = Provider<ModelManager>((ref) {
  return ModelManager(
    db: ref.watch(appDatabaseProvider),
    api: ref.watch(apiClientProvider),
    files: ref.watch(localImageStoreProvider),
  );
});

final diseaseClassifierProvider = Provider<DiseaseClassifier>((ref) {
  final classifier = TfliteDiseaseClassifier();
  ref.onDispose(classifier.dispose);
  return classifier;
});

final localChangeApplierProvider = Provider<LocalChangeApplier>(
  (ref) => LocalChangeApplier(ref.watch(appDatabaseProvider)),
);

final conflictRepositoryProvider = Provider<ConflictRepository>(
  (ref) => ConflictRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(localChangeApplierProvider),
  ),
);

final syncCountsRepositoryProvider = Provider<SyncCountsRepository>(
  (ref) => SyncCountsRepository(ref.watch(appDatabaseProvider)),
);

final syncEngineProvider = Provider<SyncEngine>((ref) {
  return SyncEngine(
    db: ref.watch(appDatabaseProvider),
    settings: ref.watch(settingsRepositoryProvider),
    api: ref.watch(apiClientProvider),
    detections: ref.watch(detectionRepositoryProvider),
    assistant: ref.watch(assistantRepositoryProvider),
    notifications: ref.watch(notificationRepositoryProvider),
    farms: ref.watch(farmRepositoryProvider),
    applier: ref.watch(localChangeApplierProvider),
    reminderScheduler: ref.watch(reminderSchedulerProvider),
  );
});

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  final service = ConnectivityService(apiBaseUrl: AppConfig.apiBaseUrl);
  ref.onDispose(() {
    service.dispose();
  });
  return service;
});

// ------------------------------------------------------------------ Controllers

final authControllerProvider = ChangeNotifierProvider<AuthController>((ref) {
  return AuthController(
    db: ref.watch(appDatabaseProvider),
    settings: ref.watch(settingsRepositoryProvider),
    tokens: ref.watch(tokenStoreProvider),
    api: ref.watch(apiClientProvider),
    images: ref.watch(localImageStoreProvider),
    content: ref.watch(contentRepositoryProvider),
    notifier: ref.watch(localNotifierProvider),
  );
});

final syncControllerProvider = ChangeNotifierProvider<SyncController>((ref) {
  // Riverpod disposes ChangeNotifier notifiers automatically.
  return SyncController(
    connectivityService: ref.watch(connectivityServiceProvider),
    engine: ref.watch(syncEngineProvider),
    countsRepository: ref.watch(syncCountsRepositoryProvider),
    settings: ref.watch(settingsRepositoryProvider),
  );
});

// --------------------------------------------------------------- Data streams

final settingsStreamProvider = StreamProvider<Map<String, String>>(
  (ref) => ref.watch(settingsRepositoryProvider).watchAll(),
);

final lowDataModeProvider = Provider<bool>((ref) {
  final map = ref.watch(settingsStreamProvider).valueOrNull ?? const <String, String>{};
  return map[SettingKeys.lowDataMode] == 'true';
});

final syncPolicyProvider = Provider<String>((ref) {
  final map = ref.watch(settingsStreamProvider).valueOrNull ?? const <String, String>{};
  return map[SettingKeys.syncPolicy] ?? SyncPolicies.wifiAndMobile;
});

final backupImagesProvider = Provider<bool>((ref) {
  final map = ref.watch(settingsStreamProvider).valueOrNull ?? const <String, String>{};
  final raw = map[SettingKeys.backupImages];
  return raw == null || raw == 'true';
});

final farmsProvider = StreamProvider<List<FarmRow>>(
  (ref) => ref.watch(farmRepositoryProvider).watchFarms(),
);

final cropsProvider = StreamProvider.family<List<CropRow>, String?>(
  (ref, farmId) => ref.watch(farmRepositoryProvider).watchCrops(farmId: farmId),
);

final activitiesProvider = StreamProvider.family<List<ActivityRow>, String?>(
  (ref, farmId) => ref.watch(farmRepositoryProvider).watchActivities(farmId: farmId),
);

final remindersProvider = StreamProvider<List<ReminderRow>>(
  (ref) => ref.watch(reminderRepositoryProvider).watchReminders(),
);

final detectionsProvider = StreamProvider<List<DetectionRow>>(
  (ref) => ref.watch(detectionRepositoryProvider).watchDetections(),
);

final detectionProvider = StreamProvider.family<DetectionRow?, String>(
  (ref, id) => ref.watch(detectionRepositoryProvider).watchDetection(id),
);

final weatherLatestProvider = StreamProvider<WeatherSnapshotRow?>(
  (ref) => ref.watch(weatherRepositoryProvider).watchLatest(),
);

final marketPricesProvider = StreamProvider<List<MarketPriceRow>>(
  (ref) => ref.watch(marketRepositoryProvider).watchPrices(),
);

final guidesProvider = StreamProvider<List<GuideRow>>(
  (ref) => ref.watch(contentRepositoryProvider).watchGuides(),
);

final diseaseReferencesProvider = StreamProvider<List<DiseaseReferenceRow>>(
  (ref) => ref.watch(contentRepositoryProvider).watchDiseaseReferences(),
);

final notificationsProvider = StreamProvider<List<NotificationRow>>(
  (ref) => ref.watch(notificationRepositoryProvider).watchNotifications(),
);

final unreadNotificationsProvider = StreamProvider<int>(
  (ref) => ref.watch(notificationRepositoryProvider).watchUnreadCount(),
);

final chatMessagesProvider = StreamProvider<List<ChatMessageRow>>(
  (ref) => ref.watch(assistantRepositoryProvider).watchMessages(),
);

final conflictsProvider = StreamProvider<List<SyncConflictRow>>(
  (ref) => ref.watch(conflictRepositoryProvider).watchConflicts(),
);

final modelsProvider = StreamProvider<List<AiModelRow>>(
  (ref) => ref.watch(modelManagerProvider).watchModels(),
);

final sensorDevicesProvider = StreamProvider<List<SensorDeviceRow>>(
  (ref) => ref.watch(iotRepositoryProvider).watchDevices(),
);

final sensorReadingsProvider = StreamProvider.family<List<SensorReadingRow>, String?>(
  (ref, farmId) => ref.watch(iotRepositoryProvider).watchReadings(farmId: farmId),
);
