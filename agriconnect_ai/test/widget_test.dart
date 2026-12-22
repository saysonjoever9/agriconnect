import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agriconnect_ai/app.dart';
import 'package:agriconnect_ai/core/auth/token_store.dart';
import 'package:agriconnect_ai/core/models/app_user.dart';
import 'package:agriconnect_ai/core/network/api_client.dart';
import 'package:agriconnect_ai/core/network/connectivity_service.dart';
import 'package:agriconnect_ai/core/notifications/local_notifier.dart';
import 'package:agriconnect_ai/core/storage/local_image_store.dart';
import 'package:agriconnect_ai/core/widgets/common.dart';
import 'package:agriconnect_ai/core/widgets/connectivity_badge.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/sync/sync_controller.dart';
import 'package:agriconnect_ai/providers.dart';
import 'package:agriconnect_ai/ui/screens/auth/auth_screen.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/test_support.dart';

const _user = AppUser(id: 'u-1', email: 'maria@example.com', fullName: 'Maria Santos', region: 'Laguna');

Map<String, dynamic> _authPayload() => {
      'access_token': 'access-1',
      'refresh_token': 'refresh-1',
      'expires_in': 1800,
      'user': _user.toJson(),
    };

Future<void> pumpUntil(WidgetTester tester, bool Function() condition, {String? reason, int attempts = 200}) async {
  for (var i = 0; i < attempts; i++) {
    if (condition()) return;
    // Let real asynchronous work (asset loading, file I/O) finish, then advance
    // the fake test clock so widgets rebuild.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for widget condition${reason == null ? '' : ': $reason'}');
}

Future<void> pumpUntilFound(WidgetTester tester, Finder finder, {String? reason}) {
  return pumpUntil(tester, () => finder.evaluate().isNotEmpty, reason: reason ?? finder.toString());
}

/// Scrolls the primary form button into view before tapping it (the auth form
/// is taller than the default test viewport).
Future<void> tapPrimaryButton(WidgetTester tester, String label) async {
  final finder = find.widgetWithText(PrimaryButton, label);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

void main() {
  group('AppDropdown', () {
    testWidgets('re-keys when value or items change and clears an unknown value', (tester) async {
      final changes = <String?>[];
      Widget build({required String? value, required List<String> options}) {
        return MaterialApp(
          home: Scaffold(
            body: AppDropdown<String>(
              label: 'Crop',
              hint: 'Select a crop',
              value: value,
              items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o))],
              onChanged: changes.add,
            ),
          ),
        );
      }

      await tester.pumpWidget(build(value: 'Rice', options: ['Rice', 'Corn']));
      expect(find.byKey(const ValueKey<String>('Crop::Rice::Rice|Corn')), findsOneWidget);
      expect(find.text('Rice'), findsOneWidget);

      // The item list changes (e.g. rice is unsupported by the model).
      await tester.pumpWidget(build(value: 'Rice', options: ['Tomato', 'Corn']));
      expect(find.byKey(const ValueKey<String>('Crop::Rice::Tomato|Corn')), findsOneWidget);
      expect(find.text('Select a crop'), findsOneWidget, reason: 'value not in items falls back to the hint');

      // Value changes programmatically.
      await tester.pumpWidget(build(value: 'Corn', options: ['Tomato', 'Corn']));
      expect(find.byKey(const ValueKey<String>('Crop::Corn::Tomato|Corn')), findsOneWidget);
      expect(find.text('Corn'), findsOneWidget);

      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tomato').last);
      await tester.pumpAndSettle();
      expect(changes, ['Tomato']);
    });
  });

  group('ConnectivityBadge', () {
    testWidgets('renders all five states with the documented labels', (tester) async {
      Future<void> pumpBadge(SyncBadgeState state, {int pendingCount = 0}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: ConnectivityBadge(state: state, pendingCount: pendingCount)),
          ),
        );
      }

      await pumpBadge(SyncBadgeState.online);
      expect(find.text('Online'), findsOneWidget);

      await pumpBadge(SyncBadgeState.offline);
      expect(find.text('Offline'), findsOneWidget);

      await pumpBadge(SyncBadgeState.syncing);
      expect(find.text('Syncing…'), findsOneWidget);

      await pumpBadge(SyncBadgeState.pending, pendingCount: 3);
      expect(find.text('Pending (3)'), findsOneWidget);

      await pumpBadge(SyncBadgeState.pending);
      expect(find.text('Pending'), findsOneWidget);

      await pumpBadge(SyncBadgeState.syncFailed);
      expect(find.text('Sync failed'), findsOneWidget);
      expect(find.text('Retry'), findsNothing, reason: 'no retry affordance without a callback');
    });

    testWidgets('non-compact Sync failed exposes a Retry text action; compact uses a tooltip icon', (tester) async {
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectivityBadge(
              state: SyncBadgeState.syncFailed,
              tooltip: 'Some changes could not be synced.',
              onRetry: () => retries++,
            ),
          ),
        ),
      );
      expect(find.text('Sync failed'), findsOneWidget);
      expect(find.byTooltip('Some changes could not be synced.'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      expect(retries, 1);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectivityBadge(
              state: SyncBadgeState.syncFailed,
              compact: true,
              onRetry: () => retries++,
            ),
          ),
        ),
      );
      expect(find.text('Sync failed'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.byTooltip('Retry sync'));
      expect(retries, 2);
    });
  });

  group('AuthScreen', () {
    late AppDatabase db;
    late Directory tempDir;
    late MemoryTokenStore tokens;
    late List<http.Request> requests;
    late Future<http.Response> Function(http.Request request) handler;
    late ApiClient api;

    setUp(() async {
      db = AppDatabase.memory();
      tempDir = await Directory.systemTemp.createTemp('agriconnect_widget_auth_');
      tokens = MemoryTokenStore();
      requests = [];
      handler = (_) async => jsonResponse({'detail': 'not mocked'}, 500);
      api = ApiClient(
        baseUrl: testBaseUrl,
        tokenStore: tokens,
        httpClient: MockClient((request) async {
          requests.add(request);
          return handler(request);
        }),
      );
    });

    tearDown(() async {
      api.dispose();
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    Future<void> pumpAuthScreen(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            localImageStoreProvider.overrideWithValue(LocalImageStore(baseDir: tempDir)),
            tokenStoreProvider.overrideWithValue(tokens),
            apiClientProvider.overrideWithValue(api),
            localNotifierProvider.overrideWithValue(NoopNotifier()),
          ],
          child: const MaterialApp(home: AuthScreen()),
        ),
      );
      await tester.pump();
    }

    testWidgets('empty sign-in submit shows field validation and sends no request', (tester) async {
      await pumpAuthScreen(tester);
      await tapPrimaryButton(tester, 'Sign in');

      expect(find.text('Enter your email address.'), findsOneWidget);
      expect(find.text('Enter your password.'), findsOneWidget);
      expect(requests, isEmpty);
    });

    testWidgets('switching to Create account reveals name and region and validates a short password', (tester) async {
      await pumpAuthScreen(tester);
      await tester.tap(find.text('Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Create your account'), findsOneWidget);
      expect(find.text('Full name'), findsOneWidget);
      expect(find.text('Region or province (optional)'), findsOneWidget);

      await tapPrimaryButton(tester, 'Create account');
      expect(find.text('Enter your full name.'), findsOneWidget);
      expect(find.text('Enter your email address.'), findsOneWidget);
      expect(find.text('Enter a password.'), findsOneWidget);
      expect(requests, isEmpty);

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Maria Santos');
      await tester.enterText(fields.at(1), 'not-an-email');
      await tester.enterText(fields.at(2), 'short');
      await tapPrimaryButton(tester, 'Create account');
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid email address, like name@example.com.'), findsOneWidget);
      expect(find.text('Use at least 8 characters.'), findsOneWidget);
      expect(requests, isEmpty);
    });

    testWidgets('server error is shown inline under "Could not continue" and tokens are not stored', (tester) async {
      handler = (request) async => jsonResponse({'detail': 'Incorrect email or password.'}, 401);
      await pumpAuthScreen(tester);

      await tester.enterText(find.byType(TextFormField).at(0), 'maria@example.com');
      await tester.enterText(find.byType(TextFormField).at(1), 'wrong-password');
      await tapPrimaryButton(tester, 'Sign in');
      await pumpUntilFound(tester, find.text('Could not continue'));

      expect(find.text('Incorrect email or password.'), findsOneWidget);
      expect(await tokens.read(), isNull);
      expect(find.widgetWithText(PrimaryButton, 'Sign in'), findsOneWidget);
    });

    testWidgets('valid credentials call the login endpoint and store the session', (tester) async {
      handler = (request) async {
        expect(request.url.path, '/api/v1/auth/login');
        expect(jsonDecode(request.body), {'email': 'maria@example.com', 'password': 'secret-pass'});
        return jsonResponse(_authPayload());
      };
      await pumpAuthScreen(tester);

      await tester.enterText(find.byType(TextFormField).at(0), '  Maria@Example.com ');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret-pass');
      await tester.tap(find.widgetWithText(PrimaryButton, 'Sign in'));
      await pumpUntil(tester, () => requests.isNotEmpty);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect((await tokens.read())!.accessToken, 'access-1');
      expect(await SettingsRepository(db).getUser(), isNotNull);
      expect(find.text('Could not continue'), findsNothing);
    });
  });

  group('AgriConnectApp', () {
    late AppDatabase db;
    late Directory tempDir;
    late MemoryTokenStore tokens;
    late MockBackend backend;
    late ConnectivityService connectivity;
    late ApiClient api;
    late StreamController<List<ConnectivityResult>> interfaceEvents;

    setUp(() async {
      db = AppDatabase.memory();
      tempDir = await Directory.systemTemp.createTemp('agriconnect_widget_app_');
      tokens = MemoryTokenStore();
      backend = MockBackend(onOther: (request) async {
        if (request.url.path == '/api/v1/auth/login') return jsonResponse(_authPayload());
        if (request.url.path == '/api/v1/sync/status') return jsonResponse({'ok': true});
        return jsonResponse({'detail': 'Not mocked in widget test: ${request.url.path}'}, 404);
      });
      final settings = SettingsRepository(db);
      await settings.ensureDefaults();
      // Keep automatic sync out of the way so widget tests stay deterministic.
      await settings.setSyncPolicy(SyncPolicies.manual);
      api = ApiClient(
        baseUrl: testBaseUrl,
        tokenStore: tokens,
        httpClient: MockClient(backend.handle),
      );
      interfaceEvents = StreamController<List<ConnectivityResult>>.broadcast();
      connectivity = ConnectivityService(
        apiBaseUrl: testBaseUrl,
        probeUrl: 'https://probe.test/generate_204',
        client: MockClient((request) async {
          if (request.url.path == '/health') {
            return jsonResponse({'status': 'ok', 'service': 'agriconnect-api'});
          }
          return http.Response('', 204);
        }),
        checkInterfaces: () async => [ConnectivityResult.wifi],
        watchInterfaces: () => interfaceEvents.stream,
        checkInterval: const Duration(hours: 1),
        requestTimeout: const Duration(seconds: 2),
      );
    });

    tearDown(() async {
      await connectivity.dispose();
      await interfaceEvents.close();
      api.dispose();
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    Future<void> pumpApp(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            localImageStoreProvider.overrideWithValue(LocalImageStore(baseDir: tempDir)),
            tokenStoreProvider.overrideWithValue(tokens),
            apiClientProvider.overrideWithValue(api),
            localNotifierProvider.overrideWithValue(NoopNotifier()),
            connectivityServiceProvider.overrideWithValue(connectivity),
          ],
          child: const AgriConnectApp(),
        ),
      );
      await tester.pump();
    }

    Future<void> disposeApp(WidgetTester tester) async {
      // Unmount so ProviderScope disposes controllers; also cancel timers.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await connectivity.dispose();
    }

    testWidgets('signed out: bootstrap finishes to the sign-in screen', (tester) async {
      await pumpApp(tester);
      expect(find.text('Opening your farm records…'), findsOneWidget);
      await pumpUntilFound(tester, find.text('Sign in to your farm records'));
      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      await disposeApp(tester);
    });

    testWidgets('signing in from the auth screen switches to the five-tab home shell', (tester) async {
      await pumpApp(tester);
      await pumpUntilFound(tester, find.text('Sign in to your farm records'));

      await tester.enterText(find.byType(TextFormField).at(0), 'maria@example.com');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret-pass');
      await tapPrimaryButton(tester, 'Sign in');
      await pumpUntilFound(tester, find.byType(NavigationBar));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AuthScreen), findsNothing);
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(
        bar.destinations.map((d) => (d as NavigationDestination).label).toList(),
        ['Home', 'Farms', 'Scan', 'Assistant', 'More'],
      );
      await pumpUntilFound(tester, find.text('Hello, Maria'));
      expect(find.text('Farms'), findsWidgets);

      // Tabs can be switched.
      await tester.tap(find.text('Farms').last);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      await disposeApp(tester);
    });

    testWidgets('restores a stored offline session straight into the home shell without calling the network', (tester) async {
      final settings = SettingsRepository(db);
      await settings.setUser(_user);
      await tokens.write(freshTokens());
      await pumpApp(tester);
      await pumpUntilFound(tester, find.byType(NavigationBar));
      await pumpUntilFound(tester, find.text('Hello, Maria'));
      expect(find.byType(AuthScreen), findsNothing);
      // No auth or sync request was needed to restore the session.
      expect(backend.requests.where((r) => r.url.path.startsWith('/api/v1/')), isEmpty);
      await disposeApp(tester);
    });
  });
}
