import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/time_utils.dart';
import '../../../core/widgets/common.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../providers.dart';
import '../scan/model_manager_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _loadingStats = true;
  int _photoBytes = 0;
  int _modelBytes = 0;
  int _savedGuides = 0;
  int _totalGuides = 0;
  String _version = '—';

  @override
  void initState() {
    super.initState();
    _loadStats();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _version = '${info.version} (${info.buildNumber})');
    } catch (_) {
      // The version is informational only.
    }
  }

  Future<void> _loadStats() async {
    if (mounted) setState(() => _loadingStats = true);
    var photoBytes = 0;
    var modelBytes = 0;
    var saved = 0;
    var total = 0;
    try {
      final images = ref.read(localImageStoreProvider);
      photoBytes = await images.totalImageBytes();
      final modelDir = await images.modelsDir();
      if (await modelDir.exists()) {
        await for (final entity in modelDir.list()) {
          if (entity is File) modelBytes += await entity.length();
        }
      }
    } catch (_) {
      // Sizes are informational; a failure must not block settings.
    }
    try {
      final guides = await ref.read(contentRepositoryProvider).getGuides();
      total = guides.length;
      saved = guides.where((g) => g.isDownloaded && g.contentMd.isNotEmpty).length;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _photoBytes = photoBytes;
      _modelBytes = modelBytes;
      _savedGuides = saved;
      _totalGuides = total;
      _loadingStats = false;
    });
  }

  Future<void> _setPolicy(String? policy) async {
    if (policy == null) return;
    await ref.read(settingsRepositoryProvider).setSyncPolicy(policy);
    if (mounted) {
      showAppSnack(context, 'Automatic sync policy updated. Sync Now always works regardless of this setting.');
    }
  }

  Future<void> _requestNotificationPermission() async {
    final granted = await ref.read(localNotifierProvider).requestPermission();
    if (!mounted) return;
    showAppSnack(
      context,
      granted
          ? 'Notification permission granted. Reminders you schedule can now alert you.'
          : 'Notifications are not allowed. You can enable them for AgriConnect in your phone settings.',
      error: !granted,
    );
  }

  Future<void> _logout() async {
    final ok = await confirmDialog(
      context,
      title: 'Sign out and remove local data?',
      message: 'Signing out removes this account’s farm records, queued changes, saved photos, and downloaded model from this device. '
          'Anything that has not synced yet will be lost. Guides and disease references included with the app stay available.',
      confirmLabel: 'Sign out',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(authControllerProvider).logout();
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) showAppSnack(context, 'The link could not be opened.', error: true);
    }
  }

  void _showAttributions() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sources and licenses'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Weather',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                const Text(
                  'Weather data by Open-Meteo (CC BY 4.0). Forecasts are requested through the AgriConnect server and saved for offline reading.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5),
                ),
                TextButton(
                  onPressed: () => _openUrl('https://open-meteo.com/'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
                  child: const Text('open-meteo.com'),
                ),
                const Divider(height: 18),
                const Text(
                  'On-device leaf disease model (optional download)',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                const Text(
                  'PlantVillage 38-class leaf disease classifier, distributed via the obeshor/Plant-Diseases-Detector project under the Apache-2.0 license. '
                  'The model is not bundled in the app installer and is downloaded only after you ask for it. It does not cover rice, pests, or nutrient deficiencies.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5),
                ),
                TextButton(
                  onPressed: () => _openUrl('https://github.com/obeshor/Plant-Diseases-Detector'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
                  child: const Text('Model source and license'),
                ),
                const Divider(height: 18),
                const Text(
                  'Software',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                const Text(
                  'Built with Flutter and Dart (BSD-3-Clause), Riverpod (MIT), Drift and SQLite (MIT/Apache-2.0), '
                  'TensorFlow Lite (Apache-2.0), flutter_local_notifications (BSD-3-Clause), and other open-source packages. '
                  'The Inter typeface is used under the SIL Open Font License 1.1. Full dependency licenses are available from their publishers.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5),
                ),
                const Divider(height: 18),
                const Text(
                  'Market prices',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                const Text(
                  'AgriConnect does not operate a live market feed. Price entries are published by an operator from a named source; '
                  'the source and observation time are shown with every entry. Always confirm with your local market or buyer before selling.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5),
                ),
              ],
            ),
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

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final backupImages = ref.watch(backupImagesProvider);
    final policy = ref.watch(syncPolicyProvider);
    final sync = ref.watch(syncControllerProvider);
    final user = auth.user;

    return Scaffold(
      appBar: const AgriAppBar(title: 'Settings'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          const SectionHeader(title: 'Account'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DetailRow(label: 'Name', value: user?.fullName ?? '—'),
                DetailRow(label: 'Email', value: user?.email ?? '—'),
                if (user?.region != null && user!.region!.trim().isNotEmpty)
                  DetailRow(label: 'Region', value: user.region!),
                const SizedBox(height: 6),
                const Text(
                  'Your sign-in tokens are kept in the platform secure storage. Farm records are stored in a private app database on this device.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: auth.busy ? null : _logout,
                    icon: const Icon(Icons.logout, size: 18),
                    label: const Text('Sign out'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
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
                      showAppSnack(context, value ? 'Low Data Mode on.' : 'Low Data Mode off.');
                    }
                  },
                  title: const Text(
                    'Low Data Mode',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Smaller sync batches, fewer automatic checks, stronger photo compression, and no automatic model or large photo uploads on mobile data. '
                    'Manual actions you confirm still work.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                SwitchListTile(
                  value: backupImages,
                  onChanged: (value) async {
                    await ref.read(settingsRepositoryProvider).setBackupImages(value);
                    if (context.mounted) {
                      showAppSnack(context, value ? 'Photo backup on.' : 'Photo backup off.');
                    }
                  },
                  title: const Text(
                    'Back up scan photos',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Leaf scan records sync either way. When off, photos stay only on this device.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'Automatic sync'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppDropdown<String>(
                  label: 'When should automatic sync run?',
                  value: policy,
                  items: const [
                    DropdownMenuItem(
                      value: SyncPolicies.wifiAndMobile,
                      child: Text('Wi-Fi and mobile data'),
                    ),
                    DropdownMenuItem(
                      value: SyncPolicies.wifiOnly,
                      child: Text('Wi-Fi only'),
                    ),
                    DropdownMenuItem(
                      value: SyncPolicies.manual,
                      child: Text('Manual only (Sync Now)'),
                    ),
                  ],
                  onChanged: _setPolicy,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Manual Sync Now is always available, even with Wi-Fi only or Manual only. Automatic sync waits for a real internet and backend check.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
                const SizedBox(height: 8),
                Text(
                  sync.isOnline
                      ? 'Current connection: ${sync.isWifi ? 'Wi-Fi' : sync.isMobile ? 'mobile data' : 'online'}'
                      : 'Current connection: offline',
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'On-device model and storage'),
          AppCard(
            child: Column(
              children: [
                DetailRow(
                  label: 'Scan photos',
                  value: _loadingStats ? 'Calculating…' : formatBytes(_photoBytes),
                ),
                DetailRow(
                  label: 'Model files',
                  value: _loadingStats ? 'Calculating…' : formatBytes(_modelBytes),
                ),
                DetailRow(
                  label: 'Saved guides',
                  value: _loadingStats ? 'Calculating…' : '$_savedGuides of $_totalGuides',
                ),
                DetailRow(
                  label: 'Waiting to sync',
                  value: '${sync.counts.pendingTotal} item${sync.counts.pendingTotal == 1 ? '' : 's'}',
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => const ModelManagerScreen()),
                          );
                          if (mounted) await _loadStats();
                        },
                        icon: const Icon(Icons.memory_outlined, size: 18),
                        label: const Text('Manage model'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Recalculate storage',
                      onPressed: _loadingStats ? null : _loadStats,
                      icon: const Icon(Icons.refresh, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'The optional model is about 11 MB. Downloaded model files are checked against their published SHA-256 before use.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'Notifications'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Reminders use on-device alarms. New advisories found while the app is open or syncing also show a local notification. '
                  'Instant server push is not enabled in this build.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _requestNotificationPermission,
                  icon: const Icon(Icons.notifications_active_outlined, size: 18),
                  label: const Text('Allow notifications'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const SectionHeader(title: 'About'),
          AppCard(
            child: Column(
              children: [
                DetailRow(label: 'App version', value: _version),
                DetailRow(label: 'Server', value: sync.isOnline ? 'Reachable' : 'Not reachable now'),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _showAttributions,
                    icon: const Icon(Icons.info_outline, size: 18),
                    label: const Text('Sources, licenses, and attributions'),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'AgriConnect AI is an offline-first farm notebook. It does not replace an agronomist or local extension worker. '
                  'Disease results can be wrong or uncertain; confirm treatment decisions locally and follow product labels.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const InlineNotice(
            tone: NoticeTone.warning,
            title: 'Signing out removes local data',
            message: 'To protect your records on a shared device, signing out deletes this account’s local database, queued changes, '
                'saved photos, and downloaded model. Sync anything important before signing out.',
          ),
        ],
      ),
    );
  }
}
