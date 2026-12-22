import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/policies/low_data_policy.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../providers.dart';

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh(force: false, quiet: true));
  }

  Future<void> _refresh({required bool force, bool quiet = false}) async {
    if (_refreshing) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      if (!quiet && mounted) {
        setState(() => _error = 'You are offline. Saved alerts stay readable; connect to check for new ones.');
      }
      return;
    }
    final lowData = ref.read(lowDataModeProvider);
    final settings = ref.read(settingsRepositoryProvider);
    final checkedAt = await settings.getDateTime(SettingKeys.notificationsCheckedAt);
    if (!mounted) return;
    final interval = LowDataPolicy.notificationsRefreshInterval(lowData);
    if (!force && checkedAt != null && DateTime.now().toUtc().difference(checkedAt) < interval) {
      return;
    }
    if (force && lowData && sync.isMobile) {
      final proceed = await confirmDialog(
        context,
        title: 'Check for alerts on mobile data?',
        message: 'Low Data Mode normally checks for new alerts every 6 hours and over Wi-Fi. '
            'A check only downloads alert text.',
        confirmLabel: 'Check now',
      );
      if (!proceed || !mounted) return;
    }
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      final added = await ref.read(notificationRepositoryProvider).refreshAndNotify(lowData: lowData, force: force);
      if (!quiet && mounted) {
        showAppSnack(
          context,
          added == 0 ? 'No new alerts.' : 'Saved $added new alert${added == 1 ? '' : 's'} for offline reading.',
        );
      }
    } on ApiException catch (e) {
      if (mounted && !quiet) setState(() => _error = e.message);
    } catch (_) {
      if (mounted && !quiet) setState(() => _error = 'Alerts could not be checked right now. Try again later.');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _open(NotificationRow row) async {
    final online = ref.read(syncControllerProvider).isOnline;
    if (!row.read) {
      try {
        await ref.read(notificationRepositoryProvider).markRead(row.id, online: online);
      } catch (_) {
        // The row is already marked read locally; the server update will be
        // retried during sync if it could not be queued.
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(row.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.body,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, height: 1.55),
              ),
              const SizedBox(height: 12),
              Text(
                '${row.category[0].toUpperCase()}${row.category.substring(1)} · ${formatDateTime(row.createdAt)}',
                style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _markAllRead() async {
    final online = ref.read(syncControllerProvider).isOnline;
    try {
      await ref.read(notificationRepositoryProvider).markAllRead(online: online);
      if (mounted) {
        showAppSnack(context, online ? 'All alerts marked as read.' : 'All alerts marked as read on this device. The update will sync when you are online.');
      }
    } catch (_) {
      if (mounted) showAppSnack(context, 'Alerts could not be marked as read. Try again.', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(notificationsProvider);
    final unread = ref.watch(unreadNotificationsProvider).valueOrNull ?? 0;
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Alerts',
        actions: [
          if (unread > 0)
            IconButton(
              tooltip: 'Mark all as read',
              icon: const Icon(Icons.done_all),
              onPressed: _markAllRead,
            ),
          IconButton(
            tooltip: 'Check for new alerts',
            icon: _refreshing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _refreshing ? null : () => _refresh(force: true),
          ),
        ],
      ),
      body: async.when(
        loading: () => const LoadingView(message: 'Loading alerts…'),
        error: (e, _) => ErrorRetryView(
          message: 'Saved alerts could not be opened.',
          onRetry: () => ref.invalidate(notificationsProvider),
        ),
        data: (items) {
          return RefreshIndicator(
            onRefresh: () => _refresh(force: true),
            color: AppColors.green,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              children: [
                const InlineNotice(
                  tone: NoticeTone.info,
                  title: 'How alerts reach you',
                  message: 'Advisories are downloaded into this inbox for offline reading. While the app is open or syncing, '
                      'new items trigger a local device notification. Instant server push (FCM) is not enabled in this build, '
                      'so new alerts are found on the next check or sync.',
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        items.isEmpty
                            ? (sync.isOnline ? 'No alerts saved yet.' : 'No alerts saved yet. Connect to check for advisories.')
                            : '${items.length} alert${items.length == 1 ? '' : 's'} · $unread unread · saved offline',
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                    ),
                    if (lowData) const Tag(label: 'Low Data: 6h check'),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  InlineNotice(tone: NoticeTone.error, title: 'Could not check alerts', message: _error!),
                ],
                if (!sync.isOnline) ...[
                  const SizedBox(height: 10),
                  const InlineNotice(
                    tone: NoticeTone.warning,
                    title: 'You are offline',
                    message: 'Reading and marking alerts works offline. Read receipts and new alerts sync when you reconnect.',
                  ),
                ],
                if (unread > 0) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _markAllRead,
                      icon: const Icon(Icons.done_all, size: 17),
                      label: const Text('Mark all as read'),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                if (items.isEmpty)
                  EmptyState(
                    icon: Icons.notifications_none_outlined,
                    title: 'No alerts yet',
                    message: sync.isOnline
                        ? 'AgriConnect advisories appear here after they are published and checked. Pull down or tap refresh to check now.'
                        : 'Saved advisories appear here. Connect to the internet to check for new alerts.',
                    actionLabel: sync.isOnline && !_refreshing ? 'Check now' : null,
                    onAction: sync.isOnline && !_refreshing ? () => _refresh(force: true) : null,
                  )
                else
                  ...items.map(
                    (row) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _AlertTile(row: row, onTap: () => _open(row)),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AlertTile extends StatelessWidget {
  const _AlertTile({required this.row, required this.onTap});

  final NotificationRow row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      color: row.read ? Colors.white : AppColors.greenTint.withValues(alpha: 0.55),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: row.read ? AppColors.line : AppColors.green,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.title,
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 14.5,
                        fontWeight: row.read ? FontWeight.w500 : FontWeight.w700,
                        height: 1.35,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      row.body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.muted),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${row.category[0].toUpperCase()}${row.category.substring(1)} · ${formatRelative(row.createdAt)}'
                      '${row.read ? '' : ' · Unread'}',
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right, color: AppColors.muted, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}
