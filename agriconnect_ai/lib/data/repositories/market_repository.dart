import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import 'settings_repository.dart';

/// Market price cache. Prices are only ever what an operator explicitly
/// imported into the backend together with a source and observation time; the
/// app never generates placeholder prices. An empty cache shows an honest
/// empty state and the last successful sync time is stored separately.
class MarketRepository {
  MarketRepository(this.db, this.api, this.settings);

  final AppDatabase db;
  final ApiClient api;
  final SettingsRepository settings;

  Stream<List<MarketPriceRow>> watchPrices() {
    return (db.select(db.marketPrices)
          ..orderBy([
            (t) => OrderingTerm.desc(t.observedAt),
            (t) => OrderingTerm.asc(t.crop),
          ]))
        .watch();
  }

  Future<List<MarketPriceRow>> getPrices() {
    return (db.select(db.marketPrices)
          ..orderBy([
            (t) => OrderingTerm.desc(t.observedAt),
            (t) => OrderingTerm.asc(t.crop),
          ]))
        .get();
  }

  Future<DateTime?> lastSyncedAt() => settings.getDateTime(SettingKeys.marketLastSyncAt);

  /// Refresh prices when there is no cache or the cache is older than the
  /// policy allows. [force] is used by the explicit Refresh button.
  Future<int?> refreshIfStale({required bool lowData, bool force = false}) async {
    final last = await lastSyncedAt();
    final hasCache = (await getPrices()).isNotEmpty;
    final stale = last == null || nowUtc().difference(last) > LowDataPolicy.marketMaxAge(lowData);
    if (!force && !stale && hasCache) return null;
    return refresh();
  }

  Future<int> refresh() async {
    final data = await api.getJson('/market/prices', query: {'limit': 500}) as List<dynamic>;
    final now = nowUtc();
    final rows = data.cast<Map<String, dynamic>>().map((item) {
      return MarketPricesCompanion.insert(
        id: item['id'] as String,
        crop: item['crop'] as String,
        variety: Value(item['variety'] as String?),
        region: item['region'] as String,
        market: item['market'] as String,
        unit: item['unit'] as String? ?? 'kg',
        priceMin: (item['price_min'] as num).toDouble(),
        priceMax: (item['price_max'] as num).toDouble(),
        priceAvg: (item['price_avg'] as num).toDouble(),
        source: item['source'] as String,
        sourceUrl: Value(item['source_url'] as String?),
        observedAt: parseUtcOr(item['observed_at'], now),
        publishedAt: parseUtcOr(item['published_at'], now),
        cachedAt: now,
      );
    }).toList();
    await db.transaction(() async {
      await db.delete(db.marketPrices).go();
      await db.batch((batch) => batch.insertAll(db.marketPrices, rows));
      await settings.setDateTime(SettingKeys.marketLastSyncAt, now);
    });
    return rows.length;
  }
}
