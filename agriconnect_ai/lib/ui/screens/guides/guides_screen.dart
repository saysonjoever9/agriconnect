import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/policies/low_data_policy.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../providers.dart';

class GuidesScreen extends ConsumerStatefulWidget {
  const GuidesScreen({super.key});

  @override
  ConsumerState<GuidesScreen> createState() => _GuidesScreenState();
}

class _GuidesScreenState extends ConsumerState<GuidesScreen> {
  String? _category;
  bool _refreshing = false;
  bool _downloadingAll = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoRefreshCatalog());
  }

  Future<void> _autoRefreshCatalog() async {
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) return;
    final lowData = ref.read(lowDataModeProvider);
    try {
      final settings = ref.read(settingsRepositoryProvider);
      final last = await settings.getDateTime(SettingKeys.guidesCatalogAt);
      final maxAge = LowDataPolicy.guidesCatalogMaxAge(lowData);
      final stale = last == null || DateTime.now().toUtc().difference(last) > maxAge;
      if (!stale) return;
      await ref.read(contentRepositoryProvider).refreshGuidesCatalog();
      await settings.setDateTime(SettingKeys.guidesCatalogAt, DateTime.now().toUtc());
    } catch (_) {
      // Bundled and already-downloaded guides remain usable; the manual
      // refresh button surfaces any error.
    }
  }

  Future<void> _refreshCatalog() async {
    if (_refreshing) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      showAppSnack(
        context,
        'You are offline. Downloaded guides stay readable; connect to the internet to check for new guides.',
        error: true,
      );
      return;
    }
    final lowData = ref.read(lowDataModeProvider);
    if (lowData && sync.isMobile) {
      final proceed = await confirmDialog(
        context,
        title: 'Check for guide updates on mobile data?',
        message: 'Low Data Mode normally refreshes the guide catalog over Wi-Fi. Only guide titles and summaries are fetched; '
            'full guides download only when you open or save them.',
        confirmLabel: 'Check now',
      );
      if (!proceed || !mounted) return;
    }
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      final count = await ref.read(contentRepositoryProvider).refreshGuidesCatalog();
      await ref.read(settingsRepositoryProvider).setDateTime(SettingKeys.guidesCatalogAt, DateTime.now().toUtc());
      if (mounted) {
        showAppSnack(
          context,
          count == 0
              ? 'No guides are published on the server yet. Bundled guides are still available.'
              : 'Guide catalog updated ($count available). Downloaded guides remain readable offline.',
        );
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'The guide catalog could not be refreshed right now. Try again later.');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _downloadAll() async {
    if (_downloadingAll) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      showAppSnack(context, 'Internet is needed to download guides. Saved guides stay readable offline.', error: true);
      return;
    }
    final lowData = ref.read(lowDataModeProvider);
    if (lowData && sync.isMobile) {
      final proceed = await confirmDialog(
        context,
        title: 'Download all guides on mobile data?',
        message: 'Low Data Mode normally waits for Wi-Fi for bulk guide downloads. You can still download one guide at a time from its page.',
        confirmLabel: 'Download all',
      );
      if (!proceed || !mounted) return;
    }
    setState(() {
      _downloadingAll = true;
      _error = null;
    });
    try {
      final count = await ref.read(contentRepositoryProvider).downloadMissingGuides();
      if (mounted) {
        showAppSnack(context, count == 0 ? 'All available guides are already saved offline.' : 'Saved $count guide${count == 1 ? '' : 's'} for offline reading.');
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Some guides could not be downloaded. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _downloadingAll = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(guidesProvider);
    final sync = ref.watch(syncControllerProvider);

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Farming guides',
        actions: [
          IconButton(
            tooltip: 'Check for new guides',
            icon: _refreshing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _refreshing ? null : _refreshCatalog,
          ),
        ],
      ),
      body: async.when(
        loading: () => const LoadingView(message: 'Loading guides…'),
        error: (e, _) => ErrorRetryView(
          message: 'Guides could not be opened from this device.',
          onRetry: () => ref.invalidate(guidesProvider),
        ),
        data: (all) {
          final categories = all.map((g) => g.category).toSet().toList()..sort();
          final validCategory = categories.contains(_category) ? _category : null;
          final guides = validCategory == null ? all : all.where((g) => g.category == validCategory).toList();
          final downloaded = all.where((g) => g.isDownloaded && g.contentMd.isNotEmpty).length;
          final missing = all.where((g) => !g.isDownloaded || g.contentMd.isEmpty).length;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
            children: [
              const InlineNotice(
                tone: NoticeTone.info,
                title: 'Guides stay readable offline',
                message: 'Two starter guides and the disease references are included in the app. '
                    'Other guides are saved on this device when you download them.',
              ),
              const SizedBox(height: 10),
              Text(
                '$downloaded of ${all.length} guide${all.length == 1 ? '' : 's'} saved on this device · ${sync.isOnline ? 'Online' : 'Offline'}',
                style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                InlineNotice(tone: NoticeTone.error, title: 'Guide check did not finish', message: _error!),
              ],
              const SizedBox(height: 12),
              if (categories.length > 1) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('All'),
                      selected: validCategory == null,
                      onSelected: (_) => setState(() => _category = null),
                    ),
                    ...categories.map(
                      (c) => ChoiceChip(
                        label: Text(c),
                        selected: validCategory == c,
                        onSelected: (_) => setState(() => _category = c),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (missing > 0) ...[
                OutlinedButton.icon(
                  onPressed: (sync.isOnline && !_downloadingAll) ? _downloadAll : null,
                  icon: _downloadingAll
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.download_for_offline_outlined, size: 19),
                  label: Text(
                    _downloadingAll
                        ? 'Saving guides…'
                        : sync.isOnline
                            ? 'Save all guides offline ($missing)'
                            : 'Connect to download $missing guide${missing == 1 ? '' : 's'}',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (all.isEmpty)
                EmptyState(
                  icon: Icons.menu_book_outlined,
                  title: 'No guides available',
                  message: sync.isOnline
                      ? 'Starter guides load when you first open the app. Tap the refresh button to check the server for more guides.'
                      : 'Guides load when you first open the app. Connect to the internet to check for more.',
                  actionLabel: sync.isOnline && !_refreshing ? 'Check for guides' : null,
                  onAction: sync.isOnline && !_refreshing ? _refreshCatalog : null,
                )
              else
                ...guides.map(
                  (guide) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _GuideTile(guide: guide),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _GuideTile extends StatelessWidget {
  const _GuideTile({required this.guide});

  final GuideRow guide;

  @override
  Widget build(BuildContext context) {
    final saved = guide.isDownloaded && guide.contentMd.isNotEmpty;
    return AppCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => GuideDetailScreen(guideId: guide.id)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(color: AppColors.greenTint, borderRadius: BorderRadius.circular(9)),
                child: Icon(
                  saved ? Icons.menu_book_outlined : Icons.cloud_download_outlined,
                  color: AppColors.green,
                  size: 20,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      guide.title,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w700, height: 1.3),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${guide.category} · ${guide.readMinutes} min read',
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                    ),
                    if (guide.summary.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        guide.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.ink),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (!saved)
                          const Tag(label: 'Not saved · internet to download', color: AppColors.amber, background: AppColors.amberTint)
                        else if (guide.isBundled)
                          const Tag(label: 'Included · offline', color: AppColors.green, background: AppColors.greenTint)
                        else
                          const Tag(label: 'Saved · offline', color: AppColors.green, background: AppColors.greenTint),
                        if (guide.updatedAt.year > 2000)
                          Tag(label: 'Updated ${formatShortDate(guide.updatedAt)}'),
                      ],
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Icon(Icons.chevron_right, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class GuideDetailScreen extends ConsumerStatefulWidget {
  const GuideDetailScreen({super.key, required this.guideId});

  final String guideId;

  @override
  ConsumerState<GuideDetailScreen> createState() => _GuideDetailScreenState();
}

class _GuideDetailScreenState extends ConsumerState<GuideDetailScreen> {
  bool _downloading = false;
  String? _error;

  Future<void> _download() async {
    if (_downloading) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      showAppSnack(context, 'Internet is needed to download this guide. Connect and try again.', error: true);
      return;
    }
    setState(() {
      _downloading = true;
      _error = null;
    });
    try {
      await ref.read(contentRepositoryProvider).downloadGuide(widget.guideId);
      if (mounted) showAppSnack(context, 'Guide saved on this device for offline reading.');
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'This guide could not be downloaded. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(guidesProvider);
    final sync = ref.watch(syncControllerProvider);
    final all = async.valueOrNull ?? const <GuideRow>[];
    GuideRow? guide;
    for (final g in all) {
      if (g.id == widget.guideId) guide = g;
    }
    if (async.isLoading && guide == null) {
      return Scaffold(
        appBar: const AgriAppBar(title: 'Guide'),
        body: const LoadingView(message: 'Opening guide…'),
      );
    }
    if (guide == null) {
      return Scaffold(
        appBar: const AgriAppBar(title: 'Guide'),
        body: EmptyState(
          icon: Icons.menu_book_outlined,
          title: 'Guide not available',
          message: 'This guide is no longer in your library.',
          actionLabel: 'Go back',
          onAction: () => Navigator.of(context).pop(),
        ),
      );
    }
    final current = guide;
    final saved = current.isDownloaded && current.contentMd.isNotEmpty;
    return Scaffold(
      appBar: AgriAppBar(title: current.category),
      body: saved
          ? ListView(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 32),
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    const Tag(label: 'Readable offline', icon: Icons.offline_pin_outlined, color: AppColors.green, background: AppColors.greenTint),
                    if (current.isBundled) const Tag(label: 'Included with app'),
                    Tag(label: '${current.readMinutes} min read'),
                    Tag(label: 'Version ${current.version}'),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  current.title,
                  style: const TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    color: AppColors.ink,
                  ),
                ),
                if (current.summary.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    current.summary,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 15, height: 1.5, color: AppColors.muted),
                  ),
                ],
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 12),
                MarkdownBody(
                  data: current.contentMd,
                  selectable: true,
                  styleSheet: _markdownStyle(context),
                ),
                const SizedBox(height: 18),
                const InlineNotice(
                  tone: NoticeTone.info,
                  message: 'Guides give general farming guidance. For pesticide or fungicide use, confirm the problem locally, '
                      'use only products registered for that crop, and follow the label and pre-harvest interval.',
                ),
              ],
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 32),
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    const Tag(label: 'Needs internet to download', color: AppColors.amber, background: AppColors.amberTint),
                    Tag(label: '${current.readMinutes} min read'),
                    Tag(label: 'Version ${current.version}'),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  current.title,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 24, fontWeight: FontWeight.w700, height: 1.25),
                ),
                if (current.summary.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    current.summary,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 15, height: 1.5, color: AppColors.muted),
                  ),
                ],
                const SizedBox(height: 18),
                const InlineNotice(
                  tone: NoticeTone.info,
                  message: 'This guide has not been saved on this device yet. Download it once while online to read it offline.',
                ),
                if (current.isDownloaded && current.contentMd.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 10),
                    child: Text(
                      'A newer version is available. Download it to update your offline copy.',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 13, color: AppColors.muted),
                    ),
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  InlineNotice(tone: NoticeTone.error, title: 'Download did not finish', message: _error!),
                ],
                const SizedBox(height: 16),
                PrimaryButton(
                  label: !sync.isOnline
                      ? 'Connect to internet to download'
                      : (current.isDownloaded ? 'Download updated guide' : 'Download guide for offline reading'),
                  icon: Icons.download_for_offline_outlined,
                  loading: _downloading,
                  onPressed: sync.isOnline ? _download : null,
                ),
              ],
            ),
    );
  }

  static MarkdownStyleSheet _markdownStyle(BuildContext context) {
    return MarkdownStyleSheet(
      p: const TextStyle(fontFamily: 'Inter', fontSize: 15, height: 1.6, color: AppColors.ink),
      h1: const TextStyle(fontFamily: 'Inter', fontSize: 21, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.ink),
      h2: const TextStyle(fontFamily: 'Inter', fontSize: 18, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.ink),
      h3: const TextStyle(fontFamily: 'Inter', fontSize: 16, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.ink),
      listBullet: const TextStyle(fontFamily: 'Inter', fontSize: 15, height: 1.6, color: AppColors.ink),
      strong: const TextStyle(fontFamily: 'Inter', fontWeight: FontWeight.w700, color: AppColors.ink),
      em: const TextStyle(fontFamily: 'Inter', fontStyle: FontStyle.italic, color: AppColors.ink),
      blockquote: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.5, color: AppColors.muted),
      blockquoteDecoration: const BoxDecoration(
        color: AppColors.subtleFill,
        border: Border(left: BorderSide(color: AppColors.green, width: 3)),
      ),
      blockquotePadding: const EdgeInsets.all(10),
      code: const TextStyle(fontFamily: 'monospace', fontSize: 13.5, backgroundColor: AppColors.subtleFill),
      a: const TextStyle(fontFamily: 'Inter', color: AppColors.green, decoration: TextDecoration.underline),
      tableHead: const TextStyle(fontFamily: 'Inter', fontSize: 13, fontWeight: FontWeight.w700),
      tableBody: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.4),
      tableBorder: TableBorder.all(color: AppColors.line),
    );
  }
}
