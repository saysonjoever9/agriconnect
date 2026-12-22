import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agriconnect_ai/core/auth/token_store.dart';
import 'package:agriconnect_ai/core/network/api_client.dart';
import 'package:agriconnect_ai/core/network/connectivity_service.dart';
import 'package:agriconnect_ai/data/ai/model_metadata.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/assistant_repository.dart';
import 'package:agriconnect_ai/data/repositories/detection_repository.dart';
import 'package:agriconnect_ai/data/repositories/farm_repository.dart';
import 'package:agriconnect_ai/data/repositories/notification_repository.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/sync/local_change_applier.dart';
import 'package:agriconnect_ai/data/sync/sync_engine.dart';
import 'package:agriconnect_ai/core/notifications/local_notifier.dart';
import 'package:agriconnect_ai/core/storage/local_image_store.dart';
import 'package:flutter_test/flutter_test.dart' show fail;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

const testBaseUrl = 'http://test.local';

AuthTokens freshTokens() => AuthTokens(
      accessToken: 'access-1',
      refreshToken: 'refresh-1',
      accessExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
    );

/// Synchronous in-memory token store so tests can build clients without
/// async setup.
class StaticTokenStore implements TokenStore {
  StaticTokenStore([this.tokens]);

  AuthTokens? tokens;

  @override
  Future<AuthTokens?> read() async => tokens;

  @override
  Future<void> write(AuthTokens value) async => tokens = value;

  @override
  Future<void> clear() async => tokens = null;
}

ApiClient apiWith(MockClientHandler handler, {TokenStore? tokens}) {
  return ApiClient(
    baseUrl: testBaseUrl,
    tokenStore: tokens ?? StaticTokenStore(freshTokens()),
    httpClient: MockClient(handler),
    defaultTimeout: const Duration(seconds: 5),
  );
}

http.Response jsonResponse(Object? body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

ModelMetadata loadRealMetadata() {
  final raw = File('assets/data/model_metadata.json').readAsStringSync();
  return ModelMetadata.fromJsonString(raw);
}

/// Small deterministic metadata used to test threshold edge cases without
/// depending on label ordering of the production model.
ModelMetadata tinyMetadata({int classCount = 4}) {
  final classes = <Map<String, dynamic>>[
    {'index': 0, 'key': 'tomato_healthy', 'crop': 'Tomato', 'disease_name': 'Tomato healthy', 'healthy': true, 'label': 'Tomato___healthy'},
    {'index': 1, 'key': 'tomato_blight', 'crop': 'Tomato', 'disease_name': 'Tomato late blight', 'healthy': false, 'label': 'Tomato___Late_blight'},
    {'index': 2, 'key': 'potato_blight', 'crop': 'Potato', 'disease_name': 'Potato late blight', 'healthy': false, 'label': 'Potato___Late_blight'},
    {'index': 3, 'key': 'tomato_mosaic', 'crop': 'Tomato', 'disease_name': 'Tomato mosaic virus', 'healthy': false, 'label': 'Tomato___Tomato_mosaic_virus'},
  ];
  return ModelMetadata.fromJson({
    'id': 'tiny',
    'name': 'Tiny test model',
    'version': 'tiny-1.0.0',
    'input_size': 64,
    'confidence_threshold': 0.60,
    'margin_threshold': 0.15,
    'crops': ['Tomato', 'Potato'],
    'classes': classes.take(classCount).toList(),
  });
}

/// Creates a real decodable JPEG byte buffer of the given size.
Uint8List jpegBytes({int width = 640, int height = 480, int quality = 90}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 7 + y) % 256, (y * 5 + 40) % 256, ((x + y) * 3) % 256);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: quality));
}

/// Records local notification calls so schedules/cancellations can be asserted.
class RecordingNotifier implements LocalNotifier {
  final List<String> shown = [];
  final List<({int id, String title, String body, DateTime scheduledAt, String? payload})> scheduled = [];
  final List<int> cancelled = [];
  int cancelAllCalls = 0;
  int permissionRequests = 0;
  bool permissionResult = true;

  List<int> get scheduledIds => scheduled.map((s) => s.id).toList();

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return permissionResult;
  }

  @override
  Future<void> show({required int id, required String title, required String body, String? payload}) async {
    shown.add('$title: $body');
  }

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    scheduled.add((id: id, title: title, body: body, scheduledAt: scheduledAt, payload: payload));
  }

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
  }

  @override
  Future<void> cancelAll() async {
    cancelAllCalls++;
  }
}

/// Polls [condition] until it is true or [timeout] elapses. Used for async
/// side effects (stream listeners, fire-and-forget controller work).
Future<void> waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  Duration step = const Duration(milliseconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(step);
  }
}

/// Builds a service stack around an in-memory database and a mock HTTP
/// backend. Used by sync engine/controller tests.
class TestStack {
  TestStack._({
    required this.db,
    required this.tokens,
    required this.api,
    required this.settings,
    required this.images,
    required this.notifier,
    required this.farms,
    required this.detections,
    required this.assistant,
    required this.notifications,
    required this.applier,
    required this.engine,
    required this.tempDir,
  });

  final AppDatabase db;
  final StaticTokenStore tokens;
  final ApiClient api;
  final SettingsRepository settings;
  final LocalImageStore images;
  final NoopNotifier notifier;
  final FarmRepository farms;
  final DetectionRepository detections;
  final AssistantRepository assistant;
  final NotificationRepository notifications;
  final LocalChangeApplier applier;
  final SyncEngine engine;
  final Directory tempDir;

  late ConnectivitySnapshot onlineWifi;
  late ConnectivitySnapshot onlineMobile;
  late ConnectivitySnapshot offline;

  static Future<TestStack> create(
    MockClientHandler handler, {
    AppDatabase? db,
    Directory? tempDir,
    TokenStore? tokenStore,
  }) async {
    final database = db ?? AppDatabase.memory();
    final dir = tempDir ?? await Directory.systemTemp.createTemp('agriconnect_test_');
    final store = StaticTokenStore(freshTokens());
    final api = apiWith(handler, tokens: store);
    final settingsRepo = SettingsRepository(database);
    await settingsRepo.ensureDefaults();
    final imageStore = LocalImageStore(baseDir: dir);
    final notifier = NoopNotifier();
    final farmsRepo = FarmRepository(database);
    final detectionsRepo = DetectionRepository(database, api: api, images: imageStore);
    final assistantRepo = AssistantRepository(database, api);
    final notificationsRepo = NotificationRepository(database, api, settingsRepo, notifier);
    final applier = LocalChangeApplier(database);
    final engine = SyncEngine(
      db: database,
      settings: settingsRepo,
      api: api,
      detections: detectionsRepo,
      assistant: assistantRepo,
      notifications: notificationsRepo,
      farms: farmsRepo,
      applier: applier,
    );
    final stack = TestStack._(
      db: database,
      tokens: store,
      api: api,
      settings: settingsRepo,
      images: imageStore,
      notifier: notifier,
      farms: farmsRepo,
      detections: detectionsRepo,
      assistant: assistantRepo,
      notifications: notificationsRepo,
      applier: applier,
      engine: engine,
      tempDir: dir,
    );
    final now = DateTime.now().toUtc();
    stack.onlineWifi = ConnectivitySnapshot(
      status: InternetStatus.online,
      transport: ConnectionTransport.wifi,
      checkedAt: now,
      internetReachable: true,
      backendReachable: true,
    );
    stack.onlineMobile = ConnectivitySnapshot(
      status: InternetStatus.online,
      transport: ConnectionTransport.mobile,
      checkedAt: now,
      internetReachable: true,
      backendReachable: true,
    );
    stack.offline = ConnectivitySnapshot(
      status: InternetStatus.offline,
      transport: ConnectionTransport.none,
      checkedAt: now,
      detail: 'No network connection',
    );
    return stack;
  }

  Future<void> dispose({bool deleteTemp = true}) async {
    api.dispose();
    await db.close();
    if (deleteTemp && await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}

/// Common mock backend for sync engine tests: accepts every pushed operation,
/// returns an empty pull page, and empty notifications unless overridden.
class MockBackend {
  MockBackend({
    this.onPush,
    this.onPull,
    this.onNotifications,
    this.onAssistant,
    this.onAnalyze,
    this.onUpload,
    this.onOther,
  });

  Future<http.Response> Function(Map<String, dynamic> body, List<Map<String, dynamic>> ops)? onPush;
  Future<http.Response> Function(Map<String, String> query)? onPull;
  Future<http.Response> Function(Map<String, String> query)? onNotifications;
  Future<http.Response> Function(Map<String, dynamic> body)? onAssistant;
  Future<http.Response> Function(http.Request request)? onAnalyze;
  Future<http.Response> Function(http.Request request)? onUpload;
  Future<http.Response> Function(http.Request request)? onOther;

  final List<http.Request> requests = [];
  final List<Map<String, dynamic>> pushBodies = [];
  final List<Map<String, dynamic>> assistantBodies = [];
  int analyzeCalls = 0;
  int uploadCalls = 0;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    if (request.method == 'POST' && path == '/api/v1/sync/push') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      pushBodies.add(body);
      final ops = (body['operations'] as List<dynamic>).cast<Map<String, dynamic>>();
      if (onPush != null) return onPush!(body, ops);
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
    }
    if (request.method == 'GET' && path == '/api/v1/sync/pull') {
      if (onPull != null) return onPull!(request.url.queryParameters);
      return jsonResponse({'changes': <dynamic>[], 'cursor': 0, 'has_more': false});
    }
    if (request.method == 'GET' && path == '/api/v1/notifications') {
      if (onNotifications != null) return onNotifications!(request.url.queryParameters);
      return jsonResponse(<dynamic>[]);
    }
    if (request.method == 'POST' && path.startsWith('/api/v1/notifications/')) {
      return jsonResponse(<String, dynamic>{});
    }
    if (request.method == 'POST' && path == '/api/v1/assistant/chat') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      assistantBodies.add(body);
      if (onAssistant != null) return onAssistant!(body);
      return jsonResponse({
        'answer': 'Water early in the morning.',
        'provider': 'knowledge_base',
        'sources': [
          {'title': 'Water-smart rice irrigation', 'guide_id': 'water-smart-rice'}
        ],
        'disclaimer': 'General guidance only.',
      });
    }
    if (request.method == 'POST' && path == '/api/v1/detections/analyze') {
      analyzeCalls++;
      if (onAnalyze != null) return onAnalyze!(request);
      return jsonResponse({
        'crop_selected': 'Tomato',
        'crop_predicted': 'Tomato',
        'disease_key': 'tomato_late_blight',
        'disease_name': 'Tomato late blight',
        'confidence': 0.91,
        'uncertain': false,
        'model_version': 'plantvillage-38class-1.0.0',
      });
    }
    if (request.method == 'POST' && path == '/api/v1/uploads/detection-image') {
      uploadCalls++;
      if (onUpload != null) return onUpload!(request);
      return jsonResponse({'url': '/uploads/detections/fake.jpg'});
    }
    if (onOther != null) return onOther!(request);
    return jsonResponse({'detail': 'Not found in mock backend: $path'}, 404);
  }
}
