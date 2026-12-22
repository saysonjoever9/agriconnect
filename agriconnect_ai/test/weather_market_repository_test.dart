import 'dart:convert';

import 'package:agriconnect_ai/core/network/api_exception.dart';
import 'package:agriconnect_ai/core/utils/time_utils.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/market_repository.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:agriconnect_ai/data/repositories/weather_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/test_support.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settings;

  setUp(() async {
    db = AppDatabase.memory();
    settings = SettingsRepository(db);
    await settings.ensureDefaults();
  });

  tearDown(() async {
    await db.close();
  });

  group('WeatherRepository', () {
    Future<void> seedSnapshot({
      required double lat,
      required double lon,
      required int days,
      required DateTime fetchedAt,
      bool stale = false,
      Map<String, dynamic>? payload,
    }) async {
      await db.into(db.weatherSnapshots).insertOnConflictUpdate(
            WeatherSnapshotRow(
              id: WeatherRepository.cacheKey(lat, lon, days),
              latitude: lat,
              longitude: lon,
              payload: jsonEncode(payload ?? {'temperature_max': [31.0], 'summary': 'Cached forecast'}),
              fetchedAt: fetchedAt,
              stale: stale,
            ),
          );
    }

    test('cacheKey rounds coordinates and includes the day count', () {
      expect(WeatherRepository.cacheKey(14.123, 121.456, 7), '14.12,121.46,d7');
      expect(WeatherRepository.cacheKey(14.126, 121.454, 3), '14.13,121.45,d3');
    });

    test('a fresh cached forecast is returned without any network request', () async {
      var calls = 0;
      final api = apiWith((request) async {
        calls++;
        return jsonResponse({});
      });
      final repo = WeatherRepository(db, api);
      final fetchedAt = DateTime.now().toUtc().subtract(const Duration(minutes: 2));
      await seedSnapshot(lat: 15.5, lon: 120.9, days: 7, fetchedAt: fetchedAt);

      final result = await repo.fetchWeather(latitude: 15.5, longitude: 120.9, days: 7, lowData: false);
      expect(calls, 0);
      expect(result.fromCache, isTrue);
      expect(result.stale, isFalse);
      expect(result.fetchedAt, fetchedAt);
      expect(result.data['summary'], 'Cached forecast');
      expect(result.note, isNull);
      api.dispose();
    });

    test('an expired cache triggers a real GET /weather with coordinates and caches the response', () async {
      final requests = <Uri>[];
      Map<String, dynamic>? authHeader;
      final api = apiWith((request) async {
        requests.add(request.url);
        authHeader = request.headers;
        return jsonResponse({
          'latitude': 15.5,
          'longitude': 120.9,
          'current': {'temperature_2m': 29.4},
          'daily': {'temperature_2m_max': [32.0, 31.5]},
          'fetched_at': '2026-06-01T02:00:00Z',
          'stale': false,
          'cached': false,
        });
      });
      final repo = WeatherRepository(db, api);
      await seedSnapshot(
        lat: 15.5,
        lon: 120.9,
        days: 7,
        fetchedAt: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
      );

      final result = await repo.fetchWeather(latitude: 15.5, longitude: 120.9, days: 7, lowData: false);
      expect(requests, hasLength(1));
      expect(requests.single.path, '/api/v1/weather');
      expect(requests.single.queryParameters, {
        'latitude': '15.5000',
        'longitude': '120.9000',
        'days': '7',
      });
      expect(authHeader!['Authorization'], 'Bearer access-1');
      expect(result.fromCache, isFalse);
      expect(result.stale, isFalse);
      expect(result.fetchedAt, DateTime.utc(2026, 6, 1, 2));
      expect(result.data['current']['temperature_2m'], 29.4);
      expect(result.note, isNull);

      final cached = await repo.getCached(15.5, 120.9, 7);
      expect(cached, isNotNull);
      expect(cached!.fetchedAt, DateTime.utc(2026, 6, 1, 2));
      expect(cached.stale, isFalse);
      expect(jsonDecode(cached.payload)['current']['temperature_2m'], 29.4);
      final latest = await repo.latest();
      expect(latest!.id, cached.id);
      api.dispose();
    });

    test('Low Data Mode keeps a cache up to 3 hours that normal mode would refresh', () async {
      var calls = 0;
      final api = apiWith((request) async {
        calls++;
        return jsonResponse({
          'fetched_at': nowUtc().toIso8601String(),
          'stale': false,
          'cached': false,
        });
      });
      final repo = WeatherRepository(db, api);
      await seedSnapshot(
        lat: 14.0,
        lon: 121.0,
        days: 7,
        fetchedAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
      );

      final cached = await repo.fetchWeather(latitude: 14.0, longitude: 121.0, days: 7, lowData: true);
      expect(calls, 0);
      expect(cached.fromCache, isTrue);
      expect(cached.stale, isFalse);

      final refreshed = await repo.fetchWeather(latitude: 14.0, longitude: 121.0, days: 7, lowData: false);
      expect(calls, 1);
      expect(refreshed.fromCache, isFalse);
      api.dispose();
    });

    test('forceRefresh bypasses a fresh cache', () async {
      var calls = 0;
      final api = apiWith((request) async {
        calls++;
        return jsonResponse({'fetched_at': nowUtc().toIso8601String(), 'stale': false, 'cached': false});
      });
      final repo = WeatherRepository(db, api);
      await seedSnapshot(lat: 14.0, lon: 121.0, days: 7, fetchedAt: DateTime.now().toUtc());
      final result = await repo.fetchWeather(
        latitude: 14.0,
        longitude: 121.0,
        days: 7,
        lowData: true,
        forceRefresh: true,
      );
      expect(calls, 1);
      expect(result.fromCache, isFalse);
      api.dispose();
    });

    test('network failure falls back to the cached forecast and marks it stale with a note', () async {
      final api = apiWith((request) async => throw http.ClientException('socket closed'));
      final repo = WeatherRepository(db, api);
      final fetchedAt = DateTime.now().toUtc().subtract(const Duration(hours: 5));
      await seedSnapshot(lat: 15.5, lon: 120.9, days: 7, fetchedAt: fetchedAt);

      final result = await repo.fetchWeather(latitude: 15.5, longitude: 120.9, days: 7, lowData: false);
      expect(result.fromCache, isTrue);
      expect(result.stale, isTrue);
      expect(result.fetchedAt, fetchedAt);
      expect(result.data['summary'], 'Cached forecast');
      expect(result.note, contains('Could not reach the weather service'));
      api.dispose();
    });

    test('server error without a cache propagates as a retryable ApiException', () async {
      final api = apiWith((request) async => jsonResponse({'detail': 'Upstream unavailable'}, 503));
      final repo = WeatherRepository(db, api);
      await expectLater(
        repo.fetchWeather(latitude: 15.5, longitude: 120.9, days: 7, lowData: false),
        throwsA(isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 503)
            .having((e) => e.retryable, 'retryable', isTrue)),
      );
      api.dispose();
    });

    test('a 4xx error with a cached forecast surfaces the server message', () async {
      final api = apiWith((request) async => jsonResponse({'detail': 'Invalid coordinates'}, 422));
      final repo = WeatherRepository(db, api);
      await seedSnapshot(
        lat: 99.0,
        lon: 200.0,
        days: 7,
        fetchedAt: DateTime.now().toUtc().subtract(const Duration(hours: 5)),
      );
      final result = await repo.fetchWeather(latitude: 99.0, longitude: 200.0, days: 7, lowData: false);
      expect(result.stale, isTrue);
      expect(result.fromCache, isTrue);
      expect(result.note, 'Invalid coordinates');
      api.dispose();
    });

    test('a server-marked stale payload is stored and explained', () async {
      final api = apiWith((request) async => jsonResponse({
            'fetched_at': '2026-06-01T01:00:00Z',
            'stale': true,
            'cached': true,
            'summary': 'Server stale forecast',
          }));
      final repo = WeatherRepository(db, api);
      final result = await repo.fetchWeather(latitude: 15.5, longitude: 120.9, days: 7, lowData: false);
      expect(result.stale, isTrue);
      expect(result.fromCache, isTrue);
      expect(result.fetchedAt, DateTime.utc(2026, 6, 1, 1));
      expect(result.note, contains('temporarily unavailable'));
      final cached = await repo.getCached(15.5, 120.9, 7);
      expect(cached!.stale, isTrue);
      api.dispose();
    });
  });

  group('MarketRepository', () {
    Map<String, dynamic> priceJson(String id, {String crop = 'Rice', double avg = 52.5}) => {
          'id': id,
          'crop': crop,
          'variety': 'Long grain',
          'region': 'Nueva Ecija',
          'market': 'Guimba Public Market',
          'unit': 'kg',
          'price_min': 50.0,
          'price_max': 56.0,
          'price_avg': avg,
          'source': 'Operator verified survey',
          'source_url': 'https://example.test/survey',
          'observed_at': '2026-06-01T06:00:00+08:00',
          'published_at': '2026-06-01T08:00:00+08:00',
        };

    test('refresh replaces the cache with operator-imported prices and records the sync time', () async {
      final requests = <Uri>[];
      final api = apiWith((request) async {
        requests.add(request.url);
        return jsonResponse([priceJson('p1'), priceJson('p2', crop: 'Tomato', avg: 80.25)]);
      });
      final repo = MarketRepository(db, api, settings);
      await db.into(db.marketPrices).insert(
            MarketPricesCompanion.insert(
              id: 'stale-row',
              crop: 'Old',
              region: 'Old',
              market: 'Old',
              unit: 'kg',
              priceMin: 1,
              priceMax: 2,
              priceAvg: 1.5,
              source: 'Old',
              observedAt: DateTime.utc(2025),
              publishedAt: DateTime.utc(2025),
              cachedAt: DateTime.utc(2025),
            ),
          );

      final count = await repo.refresh();
      expect(count, 2);
      expect(requests.single.path, '/api/v1/market/prices');
      expect(requests.single.queryParameters['limit'], '500');

      final rows = await repo.getPrices();
      expect(rows.map((r) => r.id).toSet(), {'p1', 'p2'});
      final rice = rows.firstWhere((r) => r.id == 'p1');
      expect(rice.crop, 'Rice');
      expect(rice.priceMin, 50.0);
      expect(rice.priceMax, 56.0);
      expect(rice.priceAvg, 52.5);
      expect(rice.source, 'Operator verified survey');
      expect(rice.sourceUrl, 'https://example.test/survey');
      expect(rice.observedAt, DateTime.utc(2026, 5, 31, 22));
      expect(rice.publishedAt, DateTime.utc(2026, 6, 1, 0));
      expect(await repo.lastSyncedAt(), isNotNull);
      api.dispose();
    });

    test('an empty server list clears the cache honestly (no invented prices)', () async {
      final api = apiWith((request) async => jsonResponse(<dynamic>[]));
      final repo = MarketRepository(db, api, settings);
      await db.into(db.marketPrices).insert(
            MarketPricesCompanion.insert(
              id: 'p-old',
              crop: 'Rice',
              region: 'R',
              market: 'M',
              unit: 'kg',
              priceMin: 1,
              priceMax: 2,
              priceAvg: 1.5,
              source: 'S',
              observedAt: DateTime.utc(2026),
              publishedAt: DateTime.utc(2026),
              cachedAt: DateTime.utc(2026),
            ),
          );
      final count = await repo.refresh();
      expect(count, 0);
      expect(await repo.getPrices(), isEmpty);
      expect(await repo.lastSyncedAt(), isNotNull);
      api.dispose();
    });

    test('refreshIfStale fetches when empty, skips a fresh cache, and force always refreshes', () async {
      var calls = 0;
      final api = apiWith((request) async {
        calls++;
        return jsonResponse([priceJson('p$calls')]);
      });
      final repo = MarketRepository(db, api, settings);

      expect(await repo.refreshIfStale(lowData: false), 1);
      expect(calls, 1);
      expect(await repo.refreshIfStale(lowData: false), isNull);
      expect(calls, 1);
      expect(await repo.refreshIfStale(lowData: false, force: true), 1);
      expect(calls, 2);
      api.dispose();
    });

    test('Low Data Mode respects the longer market cache lifetime', () async {
      var calls = 0;
      final api = apiWith((request) async {
        calls++;
        return jsonResponse([priceJson('p1')]);
      });
      final repo = MarketRepository(db, api, settings);
      await repo.refresh();
      expect(calls, 1);
      // Pretend the last sync was 5 hours ago.
      await settings.setDateTime(
        SettingKeys.marketLastSyncAt,
        DateTime.now().toUtc().subtract(const Duration(hours: 5)),
      );

      expect(await repo.refreshIfStale(lowData: true), isNull);
      expect(calls, 1);
      expect(await repo.refreshIfStale(lowData: false), 1);
      expect(calls, 2);
      api.dispose();
    });

    test('a failed refresh keeps the previously cached prices', () async {
      var fail = false;
      final api = apiWith((request) async {
        if (fail) return jsonResponse({'detail': 'Temporarily unavailable'}, 503);
        return jsonResponse([priceJson('p1')]);
      });
      final repo = MarketRepository(db, api, settings);
      await repo.refresh();
      fail = true;
      await expectLater(repo.refresh(), throwsA(isA<ApiException>()));
      final rows = await repo.getPrices();
      expect(rows.single.id, 'p1');
      api.dispose();
    });
  });
}
