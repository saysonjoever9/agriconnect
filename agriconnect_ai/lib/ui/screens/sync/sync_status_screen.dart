import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connectivity_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../core/widgets/connectivity_badge.dart';
import '../../../data/local/app_database.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/sync/sync_controller.dart';
import '../../../providers.dart';
import '../../sync_actions.dart';

class SyncStatusScreen extends ConsumerWidget {
  const SyncStatusScreen({super.key});

  Future<void> _keepServer(
    BuildContext context,
    WidgetRef ref,
    SyncConflictRow conflict,
  ) async {
    try {
      await ref.read(conflictRepositoryProvider).keepServer(conflict.id);
      if (context.mounted) showAppSnack(context, 'Kept the server version. No changes were sent.');
    } catch (_) {
      if (context.mounted) showAppSnack(context, 'The conflict could not be resolved. Try again.', error: true);
    }
  }

  Future<void> _reapplyMine(
    BuildContext context,
    WidgetRef ref,
    SyncConflictRow conflict,
  ) async {
    try {
      final ok = await ref.read(conflictRepositoryProvider).reapplyMine(conflict.id);
      if (!context.mounted) return;
      if (!ok) {
        showAppSnack(
          context,
          'Your earlier version could not be re-applied. It may belong to a record or farm that was deleted. Keep the server version instead.',
          error: true,
        );
        return;
      }
      showAppSnack(context, 'Your version was re-applied as a newer edit and will sync now.');
      await performSyncNow(context, ref);
    } catch (_) {
      if (context.mounted) showAppSnack(context, 'Your version could not be re-applied. Try again.', error: true);
    }
  }

  Future<void> _showConflict(
    BuildContext context,
    WidgetRef ref,
    SyncConflictRow conflict,
  ) async {
    final online = ref.read(syncControllerProvider).isOnline;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Review conflict'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_entityLabel(conflict.entityType)} · detected ${formatDateTime(conflict.detectedAt)}',
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Your device and the server both changed this record. The newer server version is already shown in the app. '
                  'Compare the differences below, then choose which version to keep. Keeping yours sends it as a new, newer edit.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5),
                ),
                const SizedBox(height: 12),
                if (!online) ...[
                  const InlineNotice(
                    tone: NoticeTone.warning,
                    message: 'You are offline. You can review this conflict now. Keeping your version queues it to sync when you reconnect.',
                  ),
                  const SizedBox(height: 10),
                ],
                _ConflictDiff(localRaw: conflict.localPayload, serverRaw: conflict.serverPayload),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Decide later'),
          ),
          OutlinedButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await _keepServer(context, ref, conflict);
            },
            child: const Text('Keep server'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await _reapplyMine(context, ref, conflict);
            },
            child: const Text('Re-apply mine'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(syncControllerProvider);
    final conflictsAsync = ref.watch(conflictsProvider);
    final policy = ref.watch(syncPolicyProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final backupImages = ref.watch(backupImagesProvider);
    final counts = controller.counts;
    final badge = controller.badgeState;
    final conflicts = conflictsAsync.valueOrNull ?? const <SyncConflictRow>[];

    return Scaffold(
      appBar: const AgriAppBar(title: 'Sync status'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConnectivityBadge(
                  state: badge,
                  pendingCount: counts.pendingTotal,
                  onRetry: badge == SyncBadgeState.syncFailed
                      ? () => performSyncNow(context, ref)
                      : null,
                ),
                const SizedBox(height: 10),
                Text(
                  controller.badgeDetail,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.5, color: AppColors.ink),
                ),
                const SizedBox(height: 6),
                Text(
                  'Last successful sync: ${formatRelative(controller.lastSyncAt)}'
                  '${controller.lastErrorAt != null && controller.lastError != null ? ' · Last error: ${formatRelative(controller.lastErrorAt)}' : ''}',
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
                if (controller.lastSummary != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Last result: ${controller.lastSummary!}',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                  ),
                ],
                const SizedBox(height: 12),
                PrimaryButton(
                  label: controller.syncing ? 'Syncing…' : 'Sync Now',
                  icon: Icons.sync,
                  loading: controller.syncing,
                  onPressed: () => performSyncNow(context, ref),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Sync Now first re-checks the internet and the AgriConnect service. Temporary failures are retried immediately; '
                  'changes are never overwritten with older data.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
                if (counts.failed > 0) ...[
                  const SizedBox(height: 12),
                  InlineNotice(
                    tone: NoticeTone.error,
                    title: '${counts.failed} record${counts.failed == 1 ? '' : 's'} marked failed',
                    message: 'Temporary network or server failures are retried automatically with increasing waits (1 min, 5 min, 15 min, then hourly) '
                        'and immediately with Sync Now. A record the server permanently rejected must be edited and saved again '
                        'after fixing the problem — it is never silently discarded from this device.',
                    actionLabel: controller.syncing ? null : 'Retry with Sync Now',
                    onAction: () => performSyncNow(context, ref),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          const SectionHeader(title: 'Waiting to sync'),
          AppCard(
            child: Column(
              children: [
                _CountRow(label: 'Records queued (farms, crops, activities, reminders, scans)', value: counts.queueCount),
                const Divider(height: 16),
                _CountRow(label: 'Cloud leaf analyses queued', value: counts.pendingCloudAnalyses),
                const Divider(height: 16),
                _CountRow(label: 'Photos waiting for backup', value: counts.pendingImages),
                const Divider(height: 16),
                _CountRow(label: 'Assistant questions queued', value: counts.queuedAssistant),
                const Divider(height: 16),
                _CountRow(label: 'Failed records', value: counts.failed, error: counts.failed > 0),
                const Divider(height: 16),
                _CountRow(label: 'Conflicts needing review', value: conflicts.length, warning: conflicts.isNotEmpty),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const SectionHeader(title: 'Connection & data settings'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DetailRow(label: 'Transport', value: _transportLabel(controller)),
                DetailRow(label: 'Auto sync policy', value: _policyLabel(policy)),
                DetailRow(
                  label: 'Low Data Mode',
                  value: lowData ? 'On — large uploads wait for Wi-Fi unless you confirm' : 'Off',
                ),
                DetailRow(
                  label: 'Photo backup',
                  value: backupImages ? 'On — backed-up photos upload during sync' : 'Off — photos stay on this device',
                ),
                const SizedBox(height: 6),
                const Text(
                  'Low Data Mode uses smaller sync batches, fewer days of weather forecast, longer cache times, and stronger photo compression. '
                  'It does not stop you from using manual buttons you explicitly confirm.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          SectionHeader(title: 'Conflicts (${conflicts.length})'),
          if (conflictsAsync.isLoading && conflicts.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: LoadingView(message: 'Checking conflicts…'),
            )
          else if (conflicts.isEmpty)
            const AppCard(
              color: AppColors.subtleFill,
              child: Text(
                'No conflicts. If the same record is edited here and on another device, the newer edit wins and the older version is kept here for you to review instead of being silently lost.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
              ),
            )
          else
            ...conflicts.map(
              (conflict) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppCard(
                  padding: const EdgeInsets.all(14),
                  borderColor: AppColors.amber.withValues(alpha: 0.45),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(Icons.call_split_outlined, size: 19, color: AppColors.amber),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${_entityLabel(conflict.entityType)} changed in two places',
                                  style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w700, height: 1.35),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Detected ${formatDateTime(conflict.detectedAt)} · ${_friendlyName(conflict)}',
                                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'The newer server copy is currently shown in the app. Review the differences to choose which version to keep.',
                        style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.muted),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => _showConflict(context, ref, conflict),
                              child: const Text('Review differences'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: () => _keepServer(context, ref, conflict),
                            child: const Text('Keep server'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: () => _reapplyMine(context, ref, conflict),
                          child: const Text('Re-apply mine'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _transportLabel(SyncController controller) {
    final snap = controller.connectivity;
    if (snap == null) return 'Checking…';
    final transport = controller.isWifi
        ? 'Wi-Fi'
        : controller.isMobile
            ? 'Mobile data'
            : 'No network transport';
    final destination = controller.isOnline
        ? 'AgriConnect service reachable'
        : snap.status == InternetStatus.backendUnavailable
            ? 'Internet works, AgriConnect service unreachable'
            : 'Offline';
    return '$transport · $destination';
  }

  static String _policyLabel(String policy) {
    switch (policy) {
      case SyncPolicies.wifiOnly:
        return 'Wi-Fi only (automatic sync waits for Wi-Fi)';
      case SyncPolicies.manual:
        return 'Manual only (use Sync Now)';
      default:
        return 'Wi-Fi and mobile data';
    }
  }

  static String _entityLabel(String type) {
    switch (type) {
      case 'farm':
        return 'Farm';
      case 'crop':
        return 'Crop';
      case 'activity':
        return 'Activity';
      case 'reminder':
        return 'Reminder';
      case 'detection':
        return 'Leaf scan';
      default:
        return type.isEmpty ? 'Record' : '${type[0].toUpperCase()}${type.substring(1)}';
    }
  }

  static String _friendlyName(SyncConflictRow conflict) {
    final local = _decode(conflict.localPayload);
    final server = _decode(conflict.serverPayload);
    final name = local?['name'] ?? server?['name'] ?? local?['title'] ?? server?['title'];
    if (name is String && name.trim().isNotEmpty) return name.trim();
    final id = conflict.entityId;
    return id.length > 8 ? 'ID ${id.substring(0, 8)}…' : 'ID $id';
  }

  static Map<String, dynamic>? _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? decoded.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }
}

class _CountRow extends StatelessWidget {
  const _CountRow({required this.label, required this.value, this.error = false, this.warning = false});

  final String label;
  final int value;
  final bool error;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.4)),
        ),
        const SizedBox(width: 10),
        Text(
          '$value',
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
            color: error
                ? AppColors.red
                : warning
                    ? AppColors.amber
                    : value > 0
                        ? AppColors.ink
                        : AppColors.muted,
          ),
        ),
      ],
    );
  }
}

class _ConflictDiff extends StatelessWidget {
  const _ConflictDiff({required this.localRaw, required this.serverRaw});

  final String localRaw;
  final String serverRaw;

  static Map<String, dynamic>? _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? decoded.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  static String _pretty(dynamic value) {
    if (value == null) return '— (empty)';
    if (value is bool) return value ? 'Yes' : 'No';
    if (value is String) return value.isEmpty ? '— (empty)' : value;
    if (value is num) return value.toString();
    try {
      return const JsonEncoder.withIndent('  ').convert(value);
    } catch (_) {
      return value.toString();
    }
  }

  static String _label(String key) {
    final spaced = key.replaceAll('_', ' ').trim();
    if (spaced.isEmpty) return key;
    return spaced[0].toUpperCase() + spaced.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final local = _decode(localRaw);
    final server = _decode(serverRaw);
    if (local == null || server == null) {
      return AppCard(
        color: AppColors.subtleFill,
        child: Text(
          'The saved versions could not be shown field-by-field. Keep the server version (already applied on this device) '
          'or re-apply your earlier version.',
          style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.muted),
        ),
      );
    }
    final keys = <String>{...local.keys, ...server.keys}.toList();
    const priority = ['name', 'title', 'status', 'notes', 'location', 'due_at', 'performed_at', 'deleted'];
    keys.sort((a, b) {
      final pa = priority.indexOf(a);
      final pb = priority.indexOf(b);
      if (pa != -1 || pb != -1) {
        if (pa == -1) return 1;
        if (pb == -1) return -1;
        return pa.compareTo(pb);
      }
      return a.compareTo(b);
    });
    final diffs = keys.where((k) => jsonEncode(local[k]) != jsonEncode(server[k])).toList();
    final same = keys.where((k) => jsonEncode(local[k]) == jsonEncode(server[k])).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          diffs.isEmpty
              ? 'The visible fields are identical; only version metadata may differ.'
              : '${diffs.length} field${diffs.length == 1 ? '' : 's'} differ · $same identical field${same == 1 ? '' : 's'} hidden',
          style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.muted),
        ),
        const SizedBox(height: 8),
        ...diffs.map(
          (key) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.subtleFill,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppColors.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _label(key),
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.ink),
                  ),
                  const SizedBox(height: 6),
                  _DiffValue(label: 'Your version', value: _pretty(local[key]), color: AppColors.amber),
                  const SizedBox(height: 5),
                  _DiffValue(label: 'Server version', value: _pretty(server[key]), color: AppColors.green),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DiffValue extends StatelessWidget {
  const _DiffValue({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 98,
          child: Text(
            label,
            style: TextStyle(fontFamily: 'Inter', fontSize: 12, fontWeight: FontWeight.w600, color: color),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.ink),
          ),
        ),
      ],
    );
  }
}
