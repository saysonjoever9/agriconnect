import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agriconnect_ai/core/auth/token_store.dart';
import 'package:agriconnect_ai/core/models/app_user.dart';
import 'package:agriconnect_ai/core/network/api_exception.dart';
import 'package:agriconnect_ai/core/storage/local_image_store.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/content_repository.dart';
import 'package:agriconnect_ai/data/repositories/farm_repository.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/services/auth_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/test_support.dart';

const demoUser = AppUser(id: 'u-1', email: 'maria@example.com', fullName: 'Maria Santos', region: 'Laguna');

Map<String, dynamic> authPayload({AppUser user = demoUser}) => {
      'access_token': 'access-new',
      'refresh_token': 'refresh-new',
      'expires_in': 1800,
      'user': user.toJson(),
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late Directory tempDir;
  late SettingsRepository settings;
  late StaticTokenStore tokens;
  late LocalImageStore images;
  late ContentRepository content;
  late RecordingNotifier notifier;
  late List<http.Request> requests;

  setUp(() async {
    db = AppDatabase.memory();
    tempDir = await Directory.systemTemp.createTemp('agriconnect_auth_');
    settings = SettingsRepository(db);
    tokens = StaticTokenStore();
    images = LocalImageStore(baseDir: tempDir);
    notifier = RecordingNotifier();
    requests = [];
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  AuthController build({required Future<http.Response> Function(http.Request request) handler}) {
    final api = apiWith((request) async {
      requests.add(request);
      return handler(request);
    }, tokens: tokens);
    content = ContentRepository(db, api);
    return AuthController(
      db: db,
      settings: settings,
      tokens: tokens,
      api: api,
      images: images,
      content: content,
      notifier: notifier,
    );
  }

  test('initialize with no session starts signed out and seeds defaults and bundled content', () async {
    final auth = build(handler: (_) async => fail('no request expected during initialize'));
    await auth.initialize();
    expect(auth.status, AuthStatus.signedOut);
    expect(auth.isSignedIn, isFalse);
    expect(auth.user, isNull);
    expect(await settings.lowDataMode, isFalse);
    expect(await settings.syncPolicy, SyncPolicies.wifiAndMobile);
    expect(await settings.backupImages, isTrue);
    expect(await settings.getOrCreateDeviceId(), isNotEmpty);
    expect(await content.getDiseaseReferences(), hasLength(38));
    expect(await content.getGuides(), hasLength(2));
    expect(requests, isEmpty);
    auth.dispose();
  });

  test('initialize with stored tokens and user restores the session offline', () async {
    await settings.ensureDefaults();
    await settings.setUser(demoUser);
    await tokens.write(freshTokens());
    final auth = build(handler: (_) async => fail('no request expected during initialize'));
    await auth.initialize();
    expect(auth.status, AuthStatus.signedIn);
    expect(auth.user!.email, 'maria@example.com');
    expect(auth.user!.fullName, 'Maria Santos');
    expect(requests, isEmpty);
    auth.dispose();
  });

  test('initialize clears a half-session (tokens without a stored user)', () async {
    await tokens.write(freshTokens());
    final auth = build(handler: (_) async => fail('no request expected'));
    await auth.initialize();
    expect(auth.status, AuthStatus.signedOut);
    expect(tokens.tokens, isNull);
    expect(auth.user, isNull);
    auth.dispose();
  });

  test('login normalizes the email, stores tokens and user, and signs in', () async {
    final auth = build(handler: (request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/auth/login');
      expect(request.headers.containsKey('Authorization'), isFalse);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body, {'email': 'maria@example.com', 'password': 'secret-pass'});
      return jsonResponse(authPayload());
    });
    await auth.initialize();
    final states = <AuthStatus>[];
    auth.addListener(() => states.add(auth.status));

    final ok = await auth.login(email: '  Maria@Example.com ', password: 'secret-pass');
    expect(ok, isTrue);
    expect(auth.isSignedIn, isTrue);
    expect(auth.busy, isFalse);
    expect(auth.error, isNull);
    expect(auth.user!.fullName, 'Maria Santos');
    expect(tokens.tokens!.accessToken, 'access-new');
    expect(tokens.tokens!.refreshToken, 'refresh-new');
    expect(tokens.tokens!.accessExpiresAt.isAfter(DateTime.now().toUtc()), isTrue);
    final stored = await settings.getUser();
    expect(stored!.email, 'maria@example.com');
    expect(states, contains(AuthStatus.signedIn));
    auth.dispose();
  });

  test('login failure exposes the server message and stores no tokens', () async {
    final auth = build(handler: (_) async => jsonResponse({'detail': 'Incorrect email or password.'}, 401));
    await auth.initialize();
    final ok = await auth.login(email: 'maria@example.com', password: 'wrong');
    expect(ok, isFalse);
    expect(auth.status, AuthStatus.signedOut);
    expect(auth.error, 'Incorrect email or password.');
    expect(tokens.tokens, isNull);
    expect(await settings.getUser(), isNull);

    auth.clearError();
    expect(auth.error, isNull);
    auth.dispose();
  });

  test('login network failure shows a clear offline message and is not busy afterwards', () async {
    final auth = build(handler: (_) async => throw http.ClientException('no route'));
    await auth.initialize();
    final ok = await auth.login(email: 'maria@example.com', password: 'secret-pass');
    expect(ok, isFalse);
    expect(auth.busy, isFalse);
    expect(auth.error, contains('Cannot reach AgriConnect services'));
    auth.dispose();
  });

  test('register sends profile fields including a supplied region', () async {
    final auth = build(handler: (request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/auth/register');
      expect(request.headers.containsKey('Authorization'), isFalse);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body, {
        'full_name': 'Maria Santos',
        'email': 'maria@example.com',
        'password': 'longenough',
        'region': 'Laguna',
      });
      return jsonResponse(authPayload());
    });
    await auth.initialize();
    expect(
      await auth.register(
        fullName: '  Maria Santos  ',
        email: ' Maria@Example.com ',
        password: 'longenough',
        region: ' Laguna ',
      ),
      isTrue,
    );
    expect(auth.isSignedIn, isTrue);
    expect(auth.user!.region, 'Laguna');
    auth.dispose();
  });

  test('register omits a blank region', () async {
    final auth = build(handler: (request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body, {
        'full_name': 'Juan Dela Cruz',
        'email': 'new@example.com',
        'password': 'longenough',
      });
      return jsonResponse(authPayload(user: const AppUser(id: 'u-2', email: 'new@example.com', fullName: 'Juan Dela Cruz')));
    });
    await auth.initialize();
    expect(
      await auth.register(fullName: ' Juan Dela Cruz ', email: ' NEW@example.com ', password: 'longenough', region: '   '),
      isTrue,
    );
    expect(auth.user!.email, 'new@example.com');
    auth.dispose();
  });

  test('a second login attempt while busy is rejected without sending a second request', () async {
    final gate = Completer<void>();
    final auth = build(handler: (request) async {
      await gate.future;
      return jsonResponse(authPayload());
    });
    await auth.initialize();
    final first = auth.login(email: 'maria@example.com', password: 'secret-pass');
    await waitUntil(() => auth.busy && requests.isNotEmpty);
    final second = await auth.login(email: 'maria@example.com', password: 'secret-pass');
    expect(second, isFalse);
    expect(requests, hasLength(1));
    gate.complete();
    expect(await first, isTrue);
    auth.dispose();
  });

  test('logout revokes the refresh token, wipes all local data, photos, settings, and re-seeds content', () async {
    final auth = build(handler: (request) async {
      final path = request.url.path;
      if (path == '/api/v1/auth/login') return jsonResponse(authPayload());
      if (path == '/api/v1/auth/logout') return jsonResponse(<String, dynamic>{'ok': true});
      return jsonResponse({'detail': 'unexpected'}, 500);
    });
    await auth.initialize();
    await auth.login(email: 'maria@example.com', password: 'secret-pass');

    // Device-only data that belongs to the signed-in farmer.
    final farms = FarmRepository(db);
    final farmId = await farms.createFarm(name: 'Private Farm', notes: 'Only mine');
    await farms.createCrop(farmId: farmId, name: 'Rice');
    await settings.setLowDataMode(true);
    await settings.set(SettingKeys.syncCursor, '42');
    await settings.set(SettingKeys.notificationsLastAt, '2026-06-01T00:00:00.000Z');
    final imageDir = await images.imagesDir();
    final photo = File('${imageDir.path}${Platform.pathSeparator}det_1.jpg')..writeAsBytesSync([1, 2, 3, 4]);
    final savedDeviceId = await settings.getOrCreateDeviceId();
    await db.into(db.aiModels).insert(
          AiModelsCompanion.insert(
            id: 'm1',
            name: 'Model',
            version: '1',
            cropsJson: '[]',
            sizeBytes: 10,
            sha256: 'abc',
            license: 'Apache-2.0',
            downloadUrl: '/api/v1/models/m1/file',
            updatedAt: DateTime.utc(2026),
          ),
        );

    await auth.logout();

    expect(auth.status, AuthStatus.signedOut);
    expect(auth.user, isNull);
    expect(tokens.tokens, isNull);
    expect(await settings.getUser(), isNull);
    expect(await db.select(db.farms).get(), isEmpty);
    expect(await db.select(db.crops).get(), isEmpty);
    expect(await db.select(db.syncQueue).get(), isEmpty);
    expect(await db.select(db.aiModels).get(), isEmpty);
    expect(await db.select(db.appSettings).get().then((r) => r.map((e) => e.key).toSet()),
        isNot(contains(SettingKeys.syncCursor)));
    expect(await settings.lowDataMode, isFalse, reason: 'defaults are restored');
    expect(await settings.syncPolicy, SyncPolicies.wifiAndMobile);
    expect(await settings.getUser(), isNull);
    expect(await settings.getOrCreateDeviceId(), isNot(savedDeviceId), reason: 'fresh device id after wipe');
    expect(photo.existsSync(), isFalse);
    expect(notifier.cancelAllCalls, 1);
    // Bundled content is available again immediately after logout.
    expect(await content.getDiseaseReferences(), hasLength(38));
    expect((await content.getGuides()).map((g) => g.id).toSet(), {'water-smart-rice', 'tomato-leaf-disease-basics'});

    final logoutRequest = requests.singleWhere((r) => r.url.path == '/api/v1/auth/logout');
    expect(logoutRequest.headers.containsKey('Authorization'), isFalse);
    expect(jsonDecode(logoutRequest.body), {'refresh_token': 'refresh-new'});
    auth.dispose();
  });

  test('logout still clears the local session when the revoke request fails', () async {
    final auth = build(handler: (request) async {
      if (request.url.path == '/api/v1/auth/login') return jsonResponse(authPayload());
      throw http.ClientException('offline');
    });
    await auth.initialize();
    await auth.login(email: 'maria@example.com', password: 'secret-pass');
    await FarmRepository(db).createFarm(name: 'Offline Farm');

    await auth.logout();

    expect(auth.status, AuthStatus.signedOut);
    expect(tokens.tokens, isNull);
    expect(await db.select(db.farms).get(), isEmpty);
    expect(await db.select(db.syncQueue).get(), isEmpty);
    auth.dispose();
  });

  test('a rejected refresh token emits session expiry: the controller wipes local data and signs out', () async {
    final auth = build(handler: (request) async {
      if (request.url.path == '/api/v1/auth/login') return jsonResponse(authPayload());
      if (request.url.path == '/api/v1/auth/refresh') {
        return jsonResponse({'detail': 'Refresh token is invalid or expired'}, 401);
      }
      return jsonResponse({'detail': 'unexpected'}, 500);
    });
    await auth.initialize();
    await auth.login(email: 'maria@example.com', password: 'secret-pass');
    await FarmRepository(db).createFarm(name: 'Session Farm');
    // Force the access token to look expired so the next call refreshes.
    await tokens.write(AuthTokens(
      accessToken: 'expired',
      refreshToken: 'refresh-new',
      accessExpiresAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
    ));

    await expectLater(
      auth.api.getJson('/farms'),
      throwsA(isA<ApiException>().having((e) => e.isSessionExpired, 'isSessionExpired', true)),
    );
    // The refresh token was rotated away/revoked server-side; local session must be wiped.
    expect(tokens.tokens, isNull);
    await waitUntil(() => auth.status == AuthStatus.signedOut);
    expect(auth.user, isNull);
    expect(auth.error, contains('session expired'));
    expect(await db.select(db.farms).get(), isEmpty);
    expect(await db.select(db.syncQueue).get(), isEmpty);
    auth.dispose();
  });

  test('a temporary refresh failure (503/network) keeps tokens and the signed-in session', () async {
    final auth = build(handler: (request) async {
      if (request.url.path == '/api/v1/auth/login') return jsonResponse(authPayload());
      if (request.url.path == '/api/v1/auth/refresh') {
        return jsonResponse({'detail': 'Temporarily unavailable'}, 503);
      }
      return jsonResponse({'detail': 'unexpected'}, 500);
    });
    await auth.initialize();
    await auth.login(email: 'maria@example.com', password: 'secret-pass');
    await tokens.write(AuthTokens(
      accessToken: 'expired',
      refreshToken: 'refresh-new',
      accessExpiresAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
    ));

    await expectLater(
      auth.api.getJson('/farms'),
      throwsA(isA<ApiException>().having((e) => e.retryable, 'retryable', true)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(auth.status, AuthStatus.signedIn);
    expect(tokens.tokens, isNotNull);
    expect(tokens.tokens!.refreshToken, 'refresh-new');
    auth.dispose();
  });

  test('handleSessionExpired is ignored while signed out', () async {
    final auth = build(handler: (_) async => jsonResponse({}));
    await auth.initialize();
    await auth.handleSessionExpired();
    expect(auth.status, AuthStatus.signedOut);
    expect(auth.error, isNull);
    auth.dispose();
  });
}
