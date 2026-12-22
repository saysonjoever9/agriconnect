import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';

class WeatherResult {
  const WeatherResult({
    required this.data,
    required this.fetchedAt,
    required this.fromCache,
    required this.stale,
    this.note,
  });

  final Map<String, dynamic> data;
  final DateTime fetchedAt;
  final bool fromCache;
  final bool stale;
  final String? note;
}

/// Caches weather forecasts locally so the last forecast (with its
/// last-updated time) remains readable offline. Refreshing respects Low Data
/// Mode cache lifetimes; when the network fails a cached forecast is shown and
/// explicitly marked stale.
class WeatherRepository {
  WeatherRepository(this.db, this.api);

  final AppDatabase db;
  final ApiClient api;

  static String cacheKey(double latitude, double longitude, int days) =>
      '${latitude.toStringAsFixed(2)},${longitude.toStringAsFixed(2)},d$days';

  Stream<WeatherSnapshotRow?> watchLatest() {
    return (db.select(db.weatherSnapshots)
          ..orderBy([(t) => OrderingTerm.desc(t.fetchedAt)])
          ..limit(1))
        .watchSingleOrNull();
  }

  Future<WeatherSnapshotRow?> latest() {
    return (db.select(db.weatherSnapshots)
          ..orderBy([(t) => OrderingTerm.desc(t.fetchedAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<WeatherSnapshotRow?> getCached(double latitude, double longitude, int days) {
    return (db.select(db.weatherSnapshots)
          ..where((t) => t.id.equals(cacheKey(latitude, longitude, days))))
        .getSingleOrNull();
  }

  static Map<String, dynamic> decode(WeatherSnapshotRow row) {
    try {
      return jsonDecode(row.payload) as Map<String, dynamic>;
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  Future<WeatherResult> fetchWeather({
    required double latitude,
    required double longitude,
    int days = 7,
    required bool lowData,
    bool forceRefresh = false,
  }) async {
    final key = cacheKey(latitude, longitude, days);
    final cached = await getCached(latitude, longitude, days);
    final now = nowUtc();
    if (!forceRefresh &&
        cached != null &&
        now.difference(cached.fetchedAt) < LowDataPolicy.weatherMaxAge(lowData)) {
      return WeatherResult(
        data: decode(cached),
        fetchedAt: cached.fetchedAt,
        fromCache: true,
        stale: cached.stale,
      );
    }

    try {
      final response = await api.getJson(
        '/weather',
        query: {'latitude': latitude.toStringAsFixed(4), 'longitude': longitude.toStringAsFixed(4), 'days': days},
        timeout: const Duration(seconds: 25),
      ) as Map<String, dynamic>;
      final fetchedAt = parseUtcOr(response['fetched_at'], now);
      final isStale = response['stale'] as bool? ?? false;
      final row = WeatherSnapshotRow(
        id: key,
        latitude: latitude,
        longitude: longitude,
        payload: jsonEncode(response),
        fetchedAt: fetchedAt,
        stale: isStale,
      );
      await db.into(db.weatherSnapshots).insertOnConflictUpdate(row);
      return WeatherResult(
        data: response,
        fetchedAt: fetchedAt,
        fromCache: response['cached'] as bool? ?? false,
        stale: isStale,
        note: isStale ? 'The weather service is temporarily unavailable. Showing the last saved forecast.' : null,
      );
    } on ApiException catch (e) {
      if (cached != null) {
        return WeatherResult(
          data: decode(cached),
          fetchedAt: cached.fetchedAt,
          fromCache: true,
          stale: true,
          note: e.isNetwork || (e.statusCode ?? 0) >= 500
              ? 'Could not reach the weather service. Showing the last saved forecast.'
              : e.message,
        );
      }
      rethrow;
    }
  }
}
