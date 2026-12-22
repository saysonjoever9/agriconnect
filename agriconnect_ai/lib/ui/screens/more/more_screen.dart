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
import '../scan/detection_history_screen.dart';
import '../scan/disease_library_screen.dart';
import '../scan/model_manager_screen.dart';
import '../settings/settings_screen.dart';
import '../sync/sync_status_screen.dart';
import '../weather/weather_screen.dart';

class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  void _push(BuildContext context, Widget screen) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final backupImages = ref.watch(backupImagesProvider);
    final user = auth.user;
    final counts = sync.counts;

    return Scaffold(
      appBar: const AgriAppBar(title: 'More'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          AppCard(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: AppColors.greenTint, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    user?.initials ?? 'A',
                    style: const TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: AppColors.greenDark,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        user?.fullName ?? 'Farmer',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        user?.email ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                      if (user?.region != null && user!.region!.trim().isNotEmpty)
                        Text(
                          user.region!,
                          style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Account settings',
                  onPressed: () => _push(context, const SettingsScreen()),
                  icon: const Icon(Icons.settings_outlined),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConnectivityBadge(
                  state: sync.badgeState,
                  pendingCount: counts.pendingTotal,
                  onRetry: sync.badgeState == SyncBadgeState.syncFailed
                      ? () => performSyncNow(context, ref)
                      : null,
                ),
                const SizedBox(height: 8),
                Text(
                  sync.badgeDetail,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.45),
                ),
                const SizedBox(height: 4),
                Text(
                  'Last synced ${formatRelative(sync.lastSyncAt)}'
                  '${counts.pendingTotal > 0 ? ' · ${counts.pendingTotal} waiting' : ''}'
                  '${counts.failed > 0 ? ' · ${counts.failed} failed' : ''}',
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: sync.syncing ? null : () => performSyncNow(context, ref),
                        icon: sync.syncing
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.sync, size: 18),
                        label: Text(sync.syncing ? 'Syncing…' : 'Sync now'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () => _push(context, const SyncStatusScreen()),
                      child: const Text('Details'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const SectionHeader(title: 'Data saving'),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                SwitchListTile(
                  value: lowData,
                  onChanged: (value) async {
                    await ref.read(settingsRepositoryProvider).setLowDataMode(value);
                    if (context.mounted) {
                      showAppSnack(
                        context,
                        value
                            ? 'Low Data Mode on: smaller sync batches, longer caches, and large uploads wait for Wi-Fi.'
                            : 'Low Data Mode off.',
                      );
                    }
                  },
                  title: const Text(
                    'Low Data Mode',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Text first, compressed photos, fewer automatic requests.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                SwitchListTile(
                  value: backupImages,
                  onChanged: (value) async {
                    await ref.read(settingsRepositoryProvider).setBackupImages(value);
                    if (context.mounted) {
                      showAppSnack(
                        context,
                        value
                            ? 'Photo backup on: scan photos upload during sync when allowed.'
                            : 'Photo backup off: scan photos stay on this device only.',
                      );
                    }
                  },
                  title: const Text(
                    'Back up scan photos',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Records sync either way. Turning this off keeps leaf photos on this device.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'Farm records'),
          _MenuGroup(
            children: [
              _MenuItem(
                icon: Icons.edit_calendar_outlined,
                title: 'Activities',
                subtitle: 'Planting, fertilizing, harvest, and other field work',
                onTap: () => _push(context, const ActivitiesScreen()),
              ),
              _MenuItem(
                icon: Icons.alarm_outlined,
                title: 'Reminders',
                subtitle: 'On-device alarms for upcoming farm tasks',
                onTap: () => _push(context, const RemindersScreen()),
              ),
              _MenuItem(
                icon: Icons.document_scanner_outlined,
                title: 'Scan history',
                subtitle: 'Saved leaf scans, including queued cloud analyses',
                onTap: () => _push(context, const DetectionHistoryScreen()),
              ),
              _MenuItem(
                icon: Icons.menu_book_outlined,
                title: 'Farming guides',
                subtitle: 'Bundled and downloaded guides, readable offline',
                onTap: () => _push(context, const GuidesScreen()),
              ),
              _MenuItem(
                icon: Icons.coronavirus_outlined,
                title: 'Disease library',
                subtitle: 'Offline reference for the conditions the model covers',
                onTap: () => _push(context, const DiseaseLibraryScreen()),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'Services'),
          _MenuGroup(
            children: [
              _MenuItem(
                icon: Icons.wb_cloudy_outlined,
                title: 'Weather',
                subtitle: 'Live forecast when online, last saved forecast offline',
                onTap: () => _push(context, const WeatherScreen()),
              ),
              _MenuItem(
                icon: Icons.storefront_outlined,
                title: 'Market prices',
                subtitle: 'Operator-published prices with their source and date',
                onTap: () => _push(context, const MarketScreen()),
              ),
              _MenuItem(
                icon: Icons.sensors_outlined,
                title: 'Farm sensors',
                subtitle: 'Registered IoT devices and saved readings',
                onTap: () => _push(context, const IotScreen()),
              ),
              _MenuItem(
                icon: Icons.notifications_none_outlined,
                title: 'Alerts inbox',
                subtitle: 'Advisories saved for offline reading',
                onTap: () => _push(context, const NotificationsScreen()),
              ),
              _MenuItem(
                icon: Icons.memory_outlined,
                title: 'On-device model',
                subtitle: 'Download or remove the offline leaf disease model',
                onTap: () => _push(context, const ModelManagerScreen()),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'App'),
          _MenuGroup(
            children: [
              _MenuItem(
                icon: Icons.settings_outlined,
                title: 'Settings',
                subtitle: 'Account, sync policy, storage, and sign out',
                onTap: () => _push(context, const SettingsScreen()),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const InlineNotice(
            tone: NoticeTone.info,
            title: 'Internet-only features',
            message: 'Cloud leaf analysis, assistant replies, live weather, new market prices, live sensor updates, '
                'account sign-in, and syncing need internet. Farm records, saved guides, disease references, '
                'saved weather, and saved sensor readings work offline.',
          ),
        ],
      ),
    );
  }
}

class _MenuGroup extends StatelessWidget {
  const _MenuGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1) const Divider(height: 1, indent: 54, endIndent: 14),
          ],
        ],
      ),
    );
  }
}

class _MenuItem extends StatelessWidget {
  const _MenuItem({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Icon(icon, size: 21, color: AppColors.green),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 20, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}
