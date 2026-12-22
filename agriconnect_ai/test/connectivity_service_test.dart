import 'dart:async';

import 'package:agriconnect_ai/core/network/connectivity_service.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/test_support.dart';

class FakeInterfaces {
  FakeInterfaces(this.results);

  List<ConnectivityResult> results;
  bool throwOnCheck = false;
  final StreamController<List<ConnectivityResult>> controller = StreamController.broadcast();

  Future<List<ConnectivityResult>> check() async {
    if (throwOnCheck) throw StateError('platform unavailable');
    return results;
  }

  void emit(List<ConnectivityResult> next) {
    results = next;
    controller.add(next);
  }
}

void main() {
  test('transportFromResults prefers Wi-Fi/ethernet, then mobile, then other, else none', () {
    expect(ConnectivityService.transportFromResults([ConnectivityResult.wifi]), ConnectionTransport.wifi);
    expect(
      ConnectivityService.transportFromResults([ConnectivityResult.mobile, ConnectivityResult.ethernet]),
      ConnectionTransport.wifi,
    );
    expect(ConnectivityService.transportFromResults([ConnectivityResult.mobile]), ConnectionTransport.mobile);
    for (final other in [ConnectivityResult.vpn, ConnectivityResult.other, ConnectivityResult.bluetooth]) {
      expect(ConnectivityService.transportFromResults([other]), ConnectionTransport.other);
    }
    expect(ConnectivityService.transportFromResults([ConnectivityResult.none]), ConnectionTransport.none);
    expect(ConnectivityService.transportFromResults(const []), ConnectionTransport.none);
  });

  group('ConnectivityService', () {
    late FakeInterfaces interfaces;
    late List<Uri> requested;
    late MockClient client;
    late ConnectivityService service;

    ConnectivityService build({
      required Future<http.Response> Function(http.Request request) handler,
      List<ConnectivityResult> results = const [ConnectivityResult.wifi],
      String baseUrl = 'https://api.example.test',
    }) {
      interfaces = FakeInterfaces(results.toList());
      requested = [];
      client = MockClient((request) async {
        requested.add(request.url);
        return handler(request);
      });
      service = ConnectivityService(
        apiBaseUrl: baseUrl,
        probeUrl: 'https://probe.example.test/generate_204',
        client: client,
        checkInterfaces: interfaces.check,
        watchInterfaces: () => interfaces.controller.stream,
        checkInterval: const Duration(hours: 1),
        requestTimeout: const Duration(seconds: 2),
      );
      return service;
    }

    tearDown(() async {
      await service.dispose();
      await interfaces.controller.close();
    });

    test('no network interface means offline without any HTTP request', () async {
      build(handler: (_) async => fail('must not call the network'), results: const [ConnectivityResult.none]);
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.offline);
      expect(snapshot.transport, ConnectionTransport.none);
      expect(snapshot.isOnline, isFalse);
      expect(snapshot.detail, 'No network connection');
      expect(requested, isEmpty);
      expect(service.current, same(snapshot));
    });

    test('real backend health document means online, and the neutral probe is not called', () async {
      build(handler: (request) async {
        expect(request.url.toString(), 'https://api.example.test/health');
        expect(request.headers['Accept'], 'application/json');
        return http.Response(
          '{"status":"ok","service":"agriconnect-api","version":"1.0.0"}',
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.online);
      expect(snapshot.isOnline, isTrue);
      expect(snapshot.transport, ConnectionTransport.wifi);
      expect(snapshot.internetReachable, isTrue);
      expect(snapshot.backendReachable, isTrue);
      expect(snapshot.detail, isNull);
      expect(requested.map((u) => u.host).toList(), ['api.example.test']);
    });

    test('a health response with the wrong service name is not trusted (falls back to probe)', () async {
      build(handler: (request) async {
        if (request.url.path == '/health') {
          return http.Response('{"status":"ok","service":"some-other-app"}', 200);
        }
        return http.Response('', 204);
      });
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.backendUnavailable);
      expect(snapshot.transport, ConnectionTransport.wifi);
      expect(snapshot.internetReachable, isTrue);
      expect(snapshot.backendReachable, isFalse);
      expect(snapshot.isOnline, isFalse);
      expect(snapshot.detail, contains('AgriConnect services cannot be reached'));
      expect(requested.map((u) => u.host).toList(), ['api.example.test', 'probe.example.test']);
    });

    test('malformed health JSON or HTTP 500 falls back to the probe', () async {
      var healthResponse = http.Response('<html>gateway error</html>', 200);
      build(handler: (request) async {
        if (request.url.path == '/health') return healthResponse;
        return http.Response('', 204);
      });
      var snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.backendUnavailable);

      healthResponse = http.Response('boom', 500);
      snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.backendUnavailable);
      expect(snapshot.internetReachable, isTrue);
    });

    test('backend down but internet reachable is backendUnavailable on mobile data', () async {
      build(
        results: const [ConnectivityResult.mobile],
        handler: (request) async {
          if (request.url.path == '/health') throw http.ClientException('connection refused');
          return http.Response('', 204);
        },
      );
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.backendUnavailable);
      expect(snapshot.transport, ConnectionTransport.mobile);
      expect(snapshot.isMobile, isTrue);
      expect(snapshot.isWifi, isFalse);
      expect(snapshot.internetReachable, isTrue);
      expect(snapshot.backendReachable, isFalse);
    });

    test('backend unreachable and probe unreachable is offline even with Wi-Fi enabled', () async {
      build(handler: (request) async {
        if (request.url.path == '/health') return http.Response('down', 503);
        return http.Response('blocked', 503);
      });
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.offline);
      expect(snapshot.transport, ConnectionTransport.wifi);
      expect(snapshot.internetReachable, isFalse);
      expect(snapshot.backendReachable, isFalse);
      expect(snapshot.detail, 'No internet access');
    });

    test('a probe returning 200 also counts as internet reachable', () async {
      build(handler: (request) async {
        if (request.url.path == '/health') return http.Response('bad gateway', 502);
        return http.Response('ok', 200);
      });
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.backendUnavailable);
    });

    test('interface lookup failure is treated as no network', () async {
      build(handler: (_) async => fail('must not call the network'));
      interfaces.throwOnCheck = true;
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.offline);
      expect(snapshot.transport, ConnectionTransport.none);
      expect(requested, isEmpty);
    });

    test('a base URL with a trailing slash is normalized for the health check', () async {
      build(
        baseUrl: 'https://api.example.test/',
        handler: (request) async {
          expect(request.url.toString(), 'https://api.example.test/health');
          return http.Response('{"status":"ok","service":"agriconnect-api"}', 200);
        },
      );
      final snapshot = await service.checkNow();
      expect(snapshot.status, InternetStatus.online);
    });

    test('concurrent checkNow calls share one in-flight probe', () async {
      final gate = Completer<void>();
      build(handler: (request) async {
        await gate.future;
        return http.Response('{"status":"ok","service":"agriconnect-api"}', 200);
      });
      final a = service.checkNow();
      final b = service.checkNow();
      final c = service.checkNow();
      expect(identical(a, b), isTrue);
      expect(identical(b, c), isTrue);
      gate.complete();
      final results = await Future.wait([a, b, c]);
      expect(results.every((s) => s.status == InternetStatus.online), isTrue);
      expect(requested, hasLength(1));

      final d = await service.checkNow();
      expect(d.status, InternetStatus.online);
      expect(requested, hasLength(2));
    });

    test('start() performs an initial check, reacts to interface changes, and emits on the stream', () async {
      build(handler: (request) async {
        if (interfaces.results.contains(ConnectivityResult.wifi)) {
          return http.Response('{"status":"ok","service":"agriconnect-api"}', 200);
        }
        return http.Response('', 204);
      });
      final emitted = <ConnectivitySnapshot>[];
      final sub = service.stream.listen(emitted.add);

      await service.start(periodic: false);
      await waitUntil(() => emitted.isNotEmpty);
      expect(service.current!.status, InternetStatus.online);
      expect(emitted, hasLength(1));

      // Losing Wi-Fi triggers a debounced re-check through the watched stream.
      interfaces.emit(const [ConnectivityResult.mobile]);
      await waitUntil(() => service.current!.status == InternetStatus.backendUnavailable);
      expect(service.current!.transport, ConnectionTransport.mobile);
      await waitUntil(() => emitted.length >= 2);
      final countAfterReconnect = emitted.length;

      // start() is idempotent: calling it again does not re-probe or re-subscribe.
      await service.start(periodic: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(emitted, hasLength(countAfterReconnect));

      await sub.cancel();
    });

    test('dispose closes the stream and stops reacting to interface changes', () async {
      build(handler: (_) async => http.Response('{"status":"ok","service":"agriconnect-api"}', 200));
      await service.start(periodic: false);
      final emitted = <ConnectivitySnapshot>[];
      final done = Completer<void>();
      service.stream.listen(emitted.add, onDone: done.complete);
      // Broadcast stream listeners only see future events.
      interfaces.emit(const [ConnectivityResult.none]);
      await service.dispose();
      await done.future;
      // After dispose, emitting interface changes must not throw.
      interfaces.emit(const [ConnectivityResult.wifi]);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(emitted, isEmpty);
    });
  });
}
