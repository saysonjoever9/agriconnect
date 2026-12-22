import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/auth/token_store.dart';
import '../../core/network/api_client.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';

class CreatedIotDevice {
  const CreatedIotDevice({required this.device, required this.apiKey});
  final SensorDeviceRow device;

  /// Shown once at creation time. The server stores only a hash.
  final String apiKey;
}

enum IotRealtimeStatus { disconnected, connecting, connected, reconnecting, error }

/// REST + real-time WebSocket access for farm sensors.
///
/// Devices and readings are cached in SQLite so the last readings and their
/// timestamps stay visible offline. Live updates are streamed only while the
/// IoT screen is open (and never in the background), which keeps data use low.
class IotRepository {
  IotRepository({
    required this.db,
    required this.api,
    required this.tokens,
    WebSocketChannel Function(Uri uri)? connector,
  }) : _connector = connector ?? WebSocketChannel.connect;

  final AppDatabase db;
  final ApiClient api;
  final TokenStore tokens;
  final WebSocketChannel Function(Uri uri) _connector;

  final StreamController<IotRealtimeStatus> _statusController =
      StreamController<IotRealtimeStatus>.broadcast();
  final StreamController<SensorReadingRow> _liveReadings = StreamController<SensorReadingRow>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _channelSub;
  Timer? _reconnectTimer;
  bool _shouldReconnect = false;
  bool _disposed = false;
  IotRealtimeStatus _status = IotRealtimeStatus.disconnected;
  String? _statusMessage;

  Stream<IotRealtimeStatus> get statusStream => _statusController.stream;
  Stream<SensorReadingRow> get liveReadings => _liveReadings.stream;
  IotRealtimeStatus get status => _status;
  String? get statusMessage => _statusMessage;

  // ------------------------------------------------------------------ Queries

  Stream<List<SensorDeviceRow>> watchDevices() {
    return (db.select(db.sensorDevices)..orderBy([(t) => OrderingTerm.asc(t.name)])).watch();
  }

  Future<List<SensorDeviceRow>> getDevices() {
    return (db.select(db.sensorDevices)..orderBy([(t) => OrderingTerm.asc(t.name)])).get();
  }

  Stream<List<SensorReadingRow>> watchReadings({String? farmId, int limit = 100}) {
    final query = db.select(db.sensorReadings)
      ..orderBy([
        (t) => OrderingTerm.desc(t.recordedAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(limit);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.watch();
  }

  Future<SensorReadingRow?> latestReading({String? farmId}) async {
    final query = db.select(db.sensorReadings)
      ..orderBy([
        (t) => OrderingTerm.desc(t.recordedAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(1);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.getSingleOrNull();
  }

  Future<List<SensorReadingRow>> getReadings({String? farmId, int limit = 100}) {
    final query = db.select(db.sensorReadings)
      ..orderBy([
        (t) => OrderingTerm.desc(t.recordedAt),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(limit);
    if (farmId != null) query.where((t) => t.farmId.equals(farmId));
    return query.get();
  }

  // --------------------------------------------------------------------- REST

  Future<int> refreshDevices() async {
    final data = await api.getJson('/iot/devices') as List<dynamic>;
    final items = data.cast<Map<String, dynamic>>();
    final now = nowUtc();
    await db.transaction(() async {
      final keepIds = <String>{};
      for (final item in items) {
        final row = _deviceCompanion(item, now);
        keepIds.add(row.id.value);
        await db.into(db.sensorDevices).insertOnConflictUpdate(row);
      }
      if (items.isNotEmpty) {
        final existing = await db.select(db.sensorDevices).get();
        for (final row in existing) {
          if (!keepIds.contains(row.id)) {
            await (db.delete(db.sensorDevices)..where((t) => t.id.equals(row.id))).go();
          }
        }
      }
    });
    return items.length;
  }

  Future<CreatedIotDevice> createDevice({required String farmId, required String name}) async {
    final data = await api.postJson(
      '/iot/devices',
      body: {'farm_id': farmId, 'name': name.trim()},
    ) as Map<String, dynamic>;
    final companion = _deviceCompanion(data, nowUtc());
    await db.into(db.sensorDevices).insertOnConflictUpdate(companion);
    final device = await (db.select(db.sensorDevices)..where((t) => t.id.equals(companion.id.value)))
        .getSingle();
    return CreatedIotDevice(device: device, apiKey: data['api_key'] as String? ?? '');
  }

  Future<int> refreshReadings({String? farmId, int limit = 100}) async {
    final query = <String, dynamic>{'limit': limit};
    if (farmId != null) query['farm_id'] = farmId;
    final data = await api.getJson('/iot/readings', query: query) as List<dynamic>;
    final items = data.cast<Map<String, dynamic>>();
    final rows = items.map(_readingCompanion).toList();
    if (rows.isNotEmpty) {
      await db.batch((batch) => batch.insertAllOnConflictUpdate(db.sensorReadings, rows));
    }
    return rows.length;
  }

  static SensorDevicesCompanion _deviceCompanion(Map<String, dynamic> item, DateTime fallbackNow) {
    return SensorDevicesCompanion.insert(
      id: item['id'] as String,
      farmId: item['farm_id'] as String? ?? '',
      name: item['name'] as String? ?? 'Sensor',
      lastSeenAt: Value(parseUtc(item['last_seen_at'])),
      createdAt: parseUtcOr(item['created_at'], fallbackNow),
    );
  }

  static SensorReadingRow readingFromJson(Map<String, dynamic> item, {DateTime? fallbackNow}) {
    final now = fallbackNow ?? nowUtc();
    return SensorReadingRow(
      id: (item['id'] as num).toInt(),
      deviceId: item['device_id'] as String,
      deviceName: item['device_name'] as String?,
      farmId: item['farm_id'] as String? ?? '',
      temperatureC: (item['temperature_c'] as num?)?.toDouble(),
      humidityPct: (item['humidity_pct'] as num?)?.toDouble(),
      soilMoisturePct: (item['soil_moisture_pct'] as num?)?.toDouble(),
      lightLux: (item['light_lux'] as num?)?.toDouble(),
      recordedAt: parseUtcOr(item['recorded_at'], now),
      receivedAt: parseUtcOr(item['received_at'], now),
    );
  }

  static SensorReadingsCompanion _readingCompanion(Map<String, dynamic> item) {
    final row = readingFromJson(item);
    return SensorReadingsCompanion.insert(
      id: Value(row.id),
      deviceId: row.deviceId,
      deviceName: Value(row.deviceName),
      farmId: row.farmId,
      temperatureC: Value(row.temperatureC),
      humidityPct: Value(row.humidityPct),
      soilMoisturePct: Value(row.soilMoisturePct),
      lightLux: Value(row.lightLux),
      recordedAt: row.recordedAt,
      receivedAt: row.receivedAt,
    );
  }

  // ---------------------------------------------------------------- WebSocket

  Uri websocketUri() {
    final normalized = api.baseUrl.endsWith('/') ? api.baseUrl.substring(0, api.baseUrl.length - 1) : api.baseUrl;
    final base = Uri.parse(normalized);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    final path = base.path.endsWith('/') ? base.path.substring(0, base.path.length - 1) : base.path;
    return base.replace(scheme: scheme, path: '$path/api/v1/iot/ws');
  }

  Future<String?> _freshAccessToken() async {
    var current = await tokens.read();
    if (current == null) return null;
    if (current.accessExpiresAt.isBefore(nowUtc().add(const Duration(seconds: 45)))) {
      final ok = await api.refreshNow();
      if (!ok) return null;
      current = await tokens.read();
    }
    return current?.accessToken;
  }

  Future<void> connectRealtime() async {
    _shouldReconnect = true;
    if (_status == IotRealtimeStatus.connected || _status == IotRealtimeStatus.connecting) return;
    await _openSocket();
  }

  void disconnectRealtime() {
    _shouldReconnect = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _channelSub?.cancel();
    _channelSub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _setStatus(IotRealtimeStatus.disconnected, null);
  }

  Future<void> _openSocket() async {
    if (_disposed || !_shouldReconnect) return;
    _reconnectTimer?.cancel();
    _setStatus(IotRealtimeStatus.connecting, null);
    String? token;
    try {
      token = await _freshAccessToken();
    } catch (e) {
      _setStatus(IotRealtimeStatus.error, 'Could not prepare a secure live connection.');
      _scheduleReconnect();
      return;
    }
    if (token == null) {
      _shouldReconnect = false;
      _setStatus(IotRealtimeStatus.error, 'Live updates require you to sign in again.');
      return;
    }
    try {
      final channel = _connector(websocketUri());
      _channel = channel;
      await channel.ready;
      if (!_shouldReconnect || _disposed) {
        await channel.sink.close();
        return;
      }
      // Authentication token is sent in the first message, never in the URL.
      channel.sink.add(jsonEncode({'type': 'auth', 'token': token}));
      _channelSub = channel.stream.listen(
        _onSocketMessage,
        onError: (_) => _onSocketError(),
        onDone: () => _onSocketDone(channel),
        cancelOnError: false,
      );
    } catch (e) {
      _onSocketError();
    }
  }

  void _onSocketMessage(dynamic raw) {
    try {
      final decoded = jsonDecode(raw as String);
      if (decoded is! Map<String, dynamic>) return;
      final type = decoded['type'];
      if (type == 'connected') {
        _statusMessage = null;
        _setStatus(IotRealtimeStatus.connected, null);
      } else if (type == 'reading') {
        final reading = decoded['reading'];
        if (reading is Map<String, dynamic>) {
          _handleLiveReading(reading).ignore();
        }
      }
    } catch (_) {
      // Ignore malformed frames; the connection stays open.
    }
  }

  Future<void> _handleLiveReading(Map<String, dynamic> json) async {
    try {
      final row = readingFromJson(json);
      await db.into(db.sensorReadings).insertOnConflictUpdate(_readingCompanion(json));
      if (!_liveReadings.isClosed) _liveReadings.add(row);
    } catch (_) {
      // Never let a bad reading break the socket listener.
    }
  }

  void _onSocketError() {
    if (_status == IotRealtimeStatus.connected) {
      _setStatus(IotRealtimeStatus.reconnecting, 'Live connection interrupted. Reconnecting…');
    } else if (_shouldReconnect) {
      _setStatus(IotRealtimeStatus.reconnecting, 'Cannot reach live updates. Retrying…');
    }
    _scheduleReconnect();
  }

  void _onSocketDone(WebSocketChannel channel) {
    if (!identical(_channel, channel)) return;
    _channel = null;
    _channelSub = null;
    if (!_shouldReconnect) {
      _setStatus(IotRealtimeStatus.disconnected, null);
      return;
    }
    _setStatus(IotRealtimeStatus.reconnecting, 'Live connection closed. Reconnecting…');
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_shouldReconnect || _disposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (_shouldReconnect && !_disposed) _openSocket();
    });
  }

  void _setStatus(IotRealtimeStatus status, String? message) {
    _status = status;
    _statusMessage = message;
    if (!_statusController.isClosed) _statusController.add(status);
  }

  Future<void> dispose() async {
    _disposed = true;
    disconnectRealtime();
    await _channelSub?.cancel();
    _reconnectTimer?.cancel();
    await _statusController.close();
    await _liveReadings.close();
  }
}
