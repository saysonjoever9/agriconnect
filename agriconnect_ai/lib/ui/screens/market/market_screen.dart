import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';

class MarketScreen extends ConsumerStatefulWidget {
  const MarketScreen({super.key});

  @override
  ConsumerState<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends ConsumerState<MarketScreen> {
  final _search = TextEditingController();
  bool _loading = false;
  String? _error;
  DateTime? _lastSyncedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoRefresh());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadLastSync() async {
    final value = await ref.read(marketRepositoryProvider).lastSyncedAt();
    if (mounted) setState(() => _lastSyncedAt = value);
  }

  Future<void> _autoRefresh() async {
    await _loadLastSync();
    if (!mounted) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) return;
    final lowData = ref.read(lowDataModeProvider);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await ref.read(marketRepositoryProvider).refreshIfStale(lowData: lowData);
      await _loadLastSync();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Market prices could not be refreshed right now. Saved prices, if any, are still shown.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    if (_loading) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      setState(() => _error = null);
      showAppSnack(
        context,
        'You are offline. Saved prices stay readable; connect to the internet to refresh them.',
        error: true,
      );
      return;
    }
    final lowData = ref.read(lowDataModeProvider);
    if (lowData && sync.isMobile) {
      final proceed = await confirmDialog(
        context,
        title: 'Refresh prices on mobile data?',
        message: 'Low Data Mode normally refreshes market prices over Wi-Fi or after 24 hours. '
            'You can refresh now using mobile data.',
        confirmLabel: 'Refresh now',
      );
      if (!proceed || !mounted) return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final count = await ref.read(marketRepositoryProvider).refresh();
      await _loadLastSync();
      if (mounted) {
        showAppSnack(
          context,
          count == 0
              ? 'The service has no market prices published yet.'
              : 'Saved $count price ${count == 1 ? 'entry' : 'entries'} for offline reading.',
        );
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Market prices could not be refreshed right now. Try again later.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openSource(String? url) async {
    final raw = url?.trim();
    if (raw == null || raw.isEmpty) {
      showAppSnack(context, 'No source link was provided for this price entry.');
      return;
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      showAppSnack(context, 'The source link for this entry is not a valid web address.', error: true);
      return;
    }
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        showAppSnack(context, 'No browser could be opened for this link.', error: true);
      }
    } catch (_) {
      if (mounted) showAppSnack(context, 'The source link could not be opened.', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pricesAsync = ref.watch(marketPricesProvider);
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final query = _search.text.trim().toLowerCase();

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Market prices',
        actions: [
          IconButton(
            tooltip: 'Refresh prices',
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _loading ? null : _refresh,
          ),
        ],
      ),
      body: pricesAsync.when(
        loading: () => const LoadingView(message: 'Loading saved prices…'),
        error: (e, _) => ErrorRetryView(
          message: 'Saved market prices could not be opened.',
          onRetry: () => ref.invalidate(marketPricesProvider),
        ),
        data: (all) {
          final filtered = all.where((row) {
            if (query.isEmpty) return true;
            return row.crop.toLowerCase().contains(query) ||
                (row.variety ?? '').toLowerCase().contains(query) ||
                row.region.toLowerCase().contains(query) ||
                row.market.toLowerCase().contains(query);
          }).toList();
          return RefreshIndicator(
            onRefresh: _refresh,
            color: AppColors.green,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              children: [
                const InlineNotice(
                  tone: NoticeTone.info,
                  title: 'Operator-published prices',
                  message: 'Prices shown here are only entries an AgriConnect operator has imported from a named source. '
                      'AgriConnect does not have a live market feed and does not invent placeholder prices. '
                      'Always confirm with your local market or buyer before selling.',
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _lastSyncedAt == null
                            ? 'Not refreshed on this device yet'
                            : 'Prices last refreshed ${formatDateTime(_lastSyncedAt)}',
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                    ),
                    if (lowData) const Tag(label: 'Low Data: 24h cache'),
                  ],
                ),
                const SizedBox(height: 12),
                if (_error != null) ...[
                  InlineNotice(
                    tone: NoticeTone.error,
                    title: 'Refresh did not finish',
                    message: _error!,
                  ),
                  const SizedBox(height: 12),
                ],
                if (!sync.isOnline) ...[
                  const InlineNotice(
                    tone: NoticeTone.warning,
                    title: 'You are offline',
                    message: 'Showing prices saved on this device. Connect to the internet to check for newer entries.',
                  ),
                  const SizedBox(height: 12),
                ],
                if (all.isNotEmpty) ...[
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: 'Search crop, region, or market',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _search.clear();
                                setState(() {});
                              },
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${filtered.length} of ${all.length} price ${all.length == 1 ? 'entry' : 'entries'} · saved offline',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                  ),
                  const SizedBox(height: 10),
                ],
                if (_loading && all.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 26),
                    child: LoadingView(message: 'Checking for published prices…'),
                  )
                else if (all.isEmpty)
                  EmptyState(
                    icon: Icons.storefront_outlined,
                    title: 'No market prices published yet',
                    message: 'AgriConnect has not received any operator-imported price observations for your server yet. '
                        'Nothing is shown rather than making up prices. Once an operator imports verified prices, tap Refresh while online to save them for offline reading.',
                    actionLabel: _loading ? null : 'Check again',
                    onAction: sync.isOnline ? _refresh : null,
                  )
                else if (filtered.isEmpty)
                  EmptyState(
                    icon: Icons.search_off,
                    title: 'No matching prices',
                    message: 'No saved price entry matches “${_search.text.trim()}”. Try another crop, region, or market.',
                    actionLabel: 'Clear search',
                    onAction: () {
                      _search.clear();
                      setState(() {});
                    },
                  )
                else
                  ...filtered.map((row) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _PriceCard(row: row, onOpenSource: () => _openSource(row.sourceUrl)),
                      )),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PriceCard extends StatelessWidget {
  const _PriceCard({required this.row, required this.onOpenSource});

  final MarketPriceRow row;
  final VoidCallback onOpenSource;

  @override
  Widget build(BuildContext context) {
    final title = (row.variety == null || row.variety!.isEmpty)
        ? friendlyCrop(row.crop)
        : '${friendlyCrop(row.crop)} · ${row.variety}';
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 16, fontWeight: FontWeight.w700, height: 1.3),
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${formatPrice(row.priceAvg)} / ${row.unit}',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.green),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    'avg · ${formatPrice(row.priceMin)}–${formatPrice(row.priceMax)}',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12, color: AppColors.muted),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${row.market} · ${row.region}',
            style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w500, height: 1.4),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1),
          const SizedBox(height: 8),
          DetailRow(label: 'Observed', value: formatDateTime(row.observedAt)),
          DetailRow(label: 'Published', value: formatDateTime(row.publishedAt)),
          DetailRow(
            label: 'Source',
            valueWidget: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    row.source,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.45),
                  ),
                ),
                if (row.sourceUrl != null && row.sourceUrl!.trim().isNotEmpty)
                  TextButton(
                    onPressed: onOpenSource,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Open source'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Saved on this device ${formatRelative(row.cachedAt)}',
            style: const TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }
}
