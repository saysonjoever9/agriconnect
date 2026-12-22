import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;

enum InternetStatus { online, offline, backendUnavailable }

enum ConnectionTransport { wifi, mobile, other, none }

class ConnectivitySnapshot {
  const ConnectivitySnapshot({
    required this.status,
    required this.transport,
    required this.checkedAt,
    this.internetReachable = false,
    this.backendReachable = false,
    this.detail,
  });

  final InternetStatus status;
  final ConnectionTransport transport;
  final DateTime checkedAt;
  final bool internetReachable;
  final bool backendReachable;
  final String? detail;

  bool get isOnline => status == InternetStatus.online;
  bool get hasInternet => internetReachable;
  bool get isWifi => transport == ConnectionTransport.wifi;
  bool get isMobile => transport == ConnectionTransport.mobile;

  ConnectivitySnapshot copyWith({
    InternetStatus? status,
    ConnectionTransport? transport,
    DateTime? checkedAt,
    bool? internetReachable,
    bool? backendReachable,
    String? detail,
  }) =>
      ConnectivitySnapshot(
        status: status ?? this.status,
        transport: transport ?? this.transport,
        checkedAt: checkedAt ?? this.checkedAt,
        internetReachable: internetReachable ?? this.internetReachable,
        backendReachable: backendReachable ?? this.backendReachable,
        detail: detail ?? this.detail,
      );
}

typedef InterfaceCheck = Future<List<ConnectivityResult>> Function();
typedef InterfaceWatch = Stream<List<ConnectivityResult>> Function();

/// Determines whether the device is *actually* online.
///
/// Wi-Fi or mobile data being switched on is only a hint. The service also:
///  1. checks the AgriConnect backend `/health` endpoint and validates its body;
///  2. if the backend is unreachable, checks a neutral connectivity endpoint to
///     distinguish "no internet" from "internet available, service down".
class ConnectivityService {
  ConnectivityService({
    required this.apiBaseUrl,
    String? probeUrl,
    http.Client? client,
    InterfaceCheck? checkInterfaces,
    InterfaceWatch? watchInterfaces,
    this.checkInterval = const Duration(seconds: 25),
    this.requestTimeout = const Duration(seconds: 5),
  })  : probeUrl = probeUrl ?? 'https://clients3.google.com/generate_204',
        _client = client ?? http.Client(),
        _checkInterfaces = checkInterfaces ?? Connectivity().checkConnectivity,
        _watchInterfaces = watchInterfaces ?? (() => Connectivity().onConnectivityChanged),
        _ownsClient = client == null;

  final String apiBaseUrl;
  final String probeUrl;
  final Duration checkInterval;
  final Duration requestTimeout;

  final http.Client _client;
  final InterfaceCheck _checkInterfaces;
  final InterfaceWatch _watchInterfaces;
  final bool _ownsClient;

  final StreamController<ConnectivitySnapshot> _controller =
      StreamController<ConnectivitySnapshot>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _interfaceSubscription;
  Timer? _periodicTimer;
  Timer? _debounceTimer;
  Future<ConnectivitySnapshot>? _pendingCheck;
  ConnectivitySnapshot? _current;
  bool _started = false;
  bool _disposed = false;

  Stream<ConnectivitySnapshot> get stream => _controller.stream;
  ConnectivitySnapshot? get current => _current;

  Future<void> start({bool periodic = true}) async {
    if (_started || _disposed) return;
    _started = true;
    _interfaceSubscription = _watchInterfaces().listen(
      (_) => _scheduleCheck(),
      onError: (_) => _scheduleCheck(),
    );
    await checkNow();
    if (periodic) {
      _periodicTimer = Timer.periodic(checkInterval, (_) => checkNow().ignore());
    }
  }

  void _scheduleCheck() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 350), () {
      if (!_disposed) checkNow().ignore();
    });
  }

  /// Force a fresh probe. Concurrent callers share the in-flight check.
  Future<ConnectivitySnapshot> checkNow() {
    if (_pendingCheck != null) return _pendingCheck!;
    final future = _doCheck();
    _pendingCheck = future;
    future.whenComplete(() {
      if (identical(_pendingCheck, future)) _pendingCheck = null;
    }).ignore();
    return future;
  }

  static ConnectionTransport transportFromResults(List<ConnectivityResult> results) {
    if (results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet)) {
      return ConnectionTransport.wifi;
    }
    if (results.contains(ConnectivityResult.mobile)) {
      return ConnectionTransport.mobile;
    }
    if (results.contains(ConnectivityResult.vpn) ||
        results.contains(ConnectivityResult.other) ||
        results.contains(ConnectivityResult.bluetooth)) {
      return ConnectionTransport.other;
    }
    return ConnectionTransport.none;
  }

  Future<ConnectivitySnapshot> _doCheck() async {
    List<ConnectivityResult> interfaces;
    try {
      interfaces = await _checkInterfaces();
    } catch (_) {
      interfaces = const [ConnectivityResult.none];
    }
    final transport = transportFromResults(interfaces);
    final now = DateTime.now().toUtc();

    if (transport == ConnectionTransport.none) {
      return _emit(ConnectivitySnapshot(
        status: InternetStatus.offline,
        transport: ConnectionTransport.none,
        checkedAt: now,
        detail: 'No network connection',
      ));
    }

    // 1. Backend health check (must return the AgriConnect health document).
    try {
      final base = apiBaseUrl.endsWith('/') ? apiBaseUrl.substring(0, apiBaseUrl.length - 1) : apiBaseUrl;
      final response = await _client
          .get(Uri.parse('$base/health'), headers: const {'Accept': 'application/json'})
          .timeout(requestTimeout);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic> &&
            decoded['status'] == 'ok' &&
            decoded['service'] == 'agriconnect-api') {
          return _emit(ConnectivitySnapshot(
            status: InternetStatus.online,
            transport: transport,
            checkedAt: now,
            internetReachable: true,
            backendReachable: true,
          ));
        }
      }
    } catch (_) {
      // Continue to the neutral probe.
    }

    // 2. Neutral internet probe; reaches here only if the backend failed.
    var internetReachable = false;
    try {
      final response = await _client
          .get(Uri.parse(probeUrl))
          .timeout(requestTimeout);
      internetReachable = response.statusCode == 204 || response.statusCode == 200;
    } catch (_) {
      internetReachable = false;
    }

    if (internetReachable) {
      return _emit(ConnectivitySnapshot(
        status: InternetStatus.backendUnavailable,
        transport: transport,
        checkedAt: now,
        internetReachable: true,
        backendReachable: false,
        detail: 'Internet is available, but AgriConnect services cannot be reached.',
      ));
    }

    return _emit(ConnectivitySnapshot(
      status: InternetStatus.offline,
      transport: transport,
      checkedAt: now,
      internetReachable: false,
      backendReachable: false,
      detail: 'No internet access',
    ));
  }

  ConnectivitySnapshot _emit(ConnectivitySnapshot snapshot) {
    _current = snapshot;
    if (!_disposed) _controller.add(snapshot);
    return snapshot;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _periodicTimer?.cancel();
    _debounceTimer?.cancel();
    await _interfaceSubscription?.cancel();
    await _controller.close();
    if (_ownsClient) _client.close();
  }
}
