import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../core/widgets/connectivity_badge.dart';
import '../../../data/sync/sync_controller.dart';
import '../../../providers.dart';
import '../../sync_actions.dart';
import '../activities/activities_screen.dart';
import '../guides/guides_screen.dart';
import '../iot/iot_screen.dart';
import '../market/market_screen.dart';
import '../notifications/notifications_screen.dart';
import '../reminders/reminders_screen.dart';
import '../scan/detection_result_screen.dart';
import '../scan/detection_history_screen.dart';
import '../sync/sync_status_screen.dart';
import '../weather/weather_screen.dart';

class HomeDashboard extends ConsumerWidget {
  const HomeDashboard({super.key, required this.onOpenTab});

  final ValueChanged<int> onOpenTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final farms = ref.watch(farmsProvider).valueOrNull ?? const [];
    final crops = ref.watch(cropsProvider(null)).valueOrNull ?? const [];
    final detections = ref.watch(detectionsProvider).valueOrNull ?? const [];
    final reminders = ref.watch(remindersProvider).valueOrNull ?? const [];
    final unread = ref.watch(unreadNotificationsProvider).valueOrNull ?? 0;
    final conflicts = ref.watch(conflictsProvider).valueOrNull ?? const [];
    final firstName = (auth.user?.fullName.trim().split(RegExp(r'\s+')).first ?? 'Farmer');
    final openReminders = reminders.where((r) => !r.completed).length;

    return Scaffold(
      appBar: AgriAppBar(
        title: 'AgriConnect AI',
        actions: [
          IconButton(
            tooltip: 'Alerts',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const NotificationsScreen()),
            ),
            icon: Badge(
              isLabelVisible: unread > 0,
              backgroundColor: AppColors.green,
              label: Text(unread > 99 ? '99+' : '$unread'),
              child: const Icon(Icons.notifications_none_outlined),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          Text(
            'Hello, $firstName',
            style: const TextStyle(
              fontFamily: 'Inter',
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'Your offline-first farm notebook and crop helper.',
            style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, color: AppColors.muted),
          ),
          const SizedBox(height: 16),
          _SyncOverviewCard(controller: sync),
          if (conflicts.isNotEmpty) ...[
            const SizedBox(height: 12),
            InlineNotice(
              tone: NoticeTone.warning,
              title: '${conflicts.length} sync conflict${conflicts.length == 1 ? '' : 's'} to review',
              message: 'A newer copy of some records was saved on another device. '
                  'Your earlier edit was kept so you can choose which version to keep.',
              actionLabel: 'Review conflicts',
              onAction: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SyncStatusScreen()),
              ),
            ),
          ],
          if (unread > 0) ...[
            const SizedBox(height: 12),
            InlineNotice(
              tone: NoticeTone.info,
              title: '$unread unread alert${unread == 1 ? '' : 's'}',
              message: 'Advisories from AgriConnect are stored on this device for reading offline.',
              actionLabel: 'Open alerts',
              onAction: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const NotificationsScreen()),
              ),
            ),
          ],
          if (lowData && !sync.syncing) ...[
            const SizedBox(height: 12),
            const InlineNotice(
              tone: NoticeTone.info,
              title: 'Low Data Mode is on',
              message: 'Photos are compressed more, caches last longer, and automatic large uploads wait for Wi-Fi.',
            ),
          ],
          const SizedBox(height: 22),
          const SectionHeader(title: 'Quick actions'),
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.45,
            children: [
              _QuickAction(
                icon: Icons.document_scanner_outlined,
                label: 'Scan leaf',
                onTap: () => onOpenTab(2),
              ),
              _QuickAction(
                icon: Icons.forum_outlined,
                label: 'Assistant',
                onTap: () => onOpenTab(3),
              ),
              _QuickAction(
                icon: Icons.agriculture_outlined,
                label: 'Farms',
                onTap: () => onOpenTab(1),
              ),
              _QuickAction(
                icon: Icons.wb_cloudy_outlined,
                label: 'Weather',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const WeatherScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.storefront_outlined,
                label: 'Market prices',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const MarketScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.alarm_outlined,
                label: 'Reminders',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const RemindersScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.edit_calendar_outlined,
                label: 'Activities',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const ActivitiesScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.menu_book_outlined,
                label: 'Guides',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const GuidesScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.sensors_outlined,
                label: 'IoT sensors',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const IotScreen()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          const SectionHeader(title: 'At a glance'),
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  value: '${farms.length}',
                  label: farms.length == 1 ? 'Farm' : 'Farms',
                  detail: '${crops.length} crop${crops.length == 1 ? '' : 's'}',
                  icon: Icons.agriculture_outlined,
                  onTap: () => onOpenTab(1),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  value: '${detections.length}',
                  label: detections.length == 1 ? 'Leaf scan' : 'Leaf scans',
                  detail: 'Saved on device',
                  icon: Icons.document_scanner_outlined,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const DetectionHistoryScreen()),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  value: '$openReminders',
                  label: 'Open',
                  detail: openReminders == 1 ? 'Reminder' : 'Reminders',
                  icon: Icons.alarm_outlined,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const RemindersScreen()),
                  ),
                ),
              ),
            ],
          ),
          if (detections.isNotEmpty) ...[
            const SizedBox(height: 22),
            SectionHeader(
              title: 'Recent scans',
              actionLabel: 'See all',
              onAction: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const DetectionHistoryScreen()),
              ),
            ),
            ...detections.take(2).map(
                  (d) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      padding: EdgeInsets.zero,
                      child: ListTile(
                        leading: const Icon(Icons.eco_outlined),
                        title: Text(d.diseaseName),
                        subtitle: Text(
                          '${friendlyCrop(d.cropSelected)} · ${formatRelative(d.capturedAt)}'
                          '${d.uncertain ? ' · Uncertain' : ' · ${(d.confidence * 100).round()}% confidence'}',
                        ),
                        trailing: const Icon(Icons.chevron_right, color: AppColors.muted),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => DetectionResultScreen(detectionId: d.id),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
          ],
          const SizedBox(height: 20),
          const AppCard(
            color: AppColors.subtleFill,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.offline_bolt_outlined, size: 19, color: AppColors.green),
                SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Farm records, saved guides, disease references, weather, and sensor readings stay readable without a signal. '
                    'Cloud scans, assistant replies, live weather, live sensor updates, and market prices need internet.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.5, color: AppColors.muted),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncOverviewCard extends ConsumerWidget {
  const _SyncOverviewCard({required this.controller});

  final SyncController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = controller.badgeState;
    final counts = controller.counts;
    final conflictCount = counts.conflicts;
    final sync = controller;
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: ConnectivityBadge(
                  state: state,
                  pendingCount: counts.pendingTotal,
                  onRetry: state == SyncBadgeState.syncFailed ? () => performSyncNow(context, ref) : null,
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: sync.syncing ? null : () => performSyncNow(context, ref),
                icon: sync.syncing
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync, size: 17),
                label: Text(sync.syncing ? 'Syncing…' : 'Sync now'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            controller.badgeDetail,
            style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.45, color: AppColors.ink),
          ),
          const SizedBox(height: 6),
          Text(
            'Last synced: ${formatRelative(controller.lastSyncAt)}',
            style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
          ),
          if (counts.pendingTotal > 0 || conflictCount > 0 || counts.failed > 0) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (counts.queueCount > 0) _CountChip('${counts.queueCount} record${counts.queueCount == 1 ? '' : 's'}'),
                if (counts.pendingCloudAnalyses > 0) _CountChip('${counts.pendingCloudAnalyses} cloud scan${counts.pendingCloudAnalyses == 1 ? '' : 's'}'),
                if (counts.pendingImages > 0) _CountChip('${counts.pendingImages} photo${counts.pendingImages == 1 ? '' : 's'}'),
                if (counts.queuedAssistant > 0) _CountChip('${counts.queuedAssistant} question${counts.queuedAssistant == 1 ? '' : 's'}'),
                if (counts.failed > 0) _CountChip('${counts.failed} failed', color: AppColors.red, background: AppColors.redTint),
                if (conflictCount > 0) _CountChip('$conflictCount conflict${conflictCount == 1 ? '' : 's'}', color: AppColors.amber, background: AppColors.amberTint),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SyncStatusScreen()),
                ),
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 4)),
                child: const Text('Open sync details'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip(this.label, {this.color, this.background});
  final String label;
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? AppColors.muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background ?? AppColors.subtleFill,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.line),
      ),
      child: Text(
        label,
        style: TextStyle(fontFamily: 'Inter', fontSize: 11.5, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.line),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: AppColors.greenTint,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, color: AppColors.green, size: 19),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.value,
    required this.label,
    required this.detail,
    required this.icon,
    required this.onTap,
  });

  final String value;
  final String label;
  final String detail;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.line),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: AppColors.green),
              const SizedBox(height: 8),
              Text(
                value,
                style: const TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.ink),
              ),
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
