import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/sync/sync_controller.dart';
import '../../providers.dart';
import '../theme/app_theme.dart';

/// Five-state connectivity/sync badge:
/// Online, Offline, Syncing…, Pending, Sync failed (with Retry).
class ConnectivityBadge extends StatelessWidget {
  const ConnectivityBadge({
    super.key,
    required this.state,
    this.pendingCount = 0,
    this.onRetry,
    this.compact = false,
    this.tooltip,
  });

  final SyncBadgeState state;
  final int pendingCount;
  final VoidCallback? onRetry;

  /// Compact mode is used inside app bars; the retry action becomes an icon.
  final bool compact;
  final String? tooltip;

  String get label {
    switch (state) {
      case SyncBadgeState.online:
        return 'Online';
      case SyncBadgeState.offline:
        return 'Offline';
      case SyncBadgeState.syncing:
        return 'Syncing…';
      case SyncBadgeState.pending:
        return pendingCount > 0 ? 'Pending ($pendingCount)' : 'Pending';
      case SyncBadgeState.syncFailed:
        return 'Sync failed';
    }
  }

  IconData get icon {
    switch (state) {
      case SyncBadgeState.online:
        return Icons.cloud_done_outlined;
      case SyncBadgeState.offline:
        return Icons.cloud_off_outlined;
      case SyncBadgeState.syncing:
        return Icons.sync;
      case SyncBadgeState.pending:
        return Icons.schedule_outlined;
      case SyncBadgeState.syncFailed:
        return Icons.error_outline;
    }
  }

  Color get foreground {
    switch (state) {
      case SyncBadgeState.online:
      case SyncBadgeState.syncing:
        return AppColors.green;
      case SyncBadgeState.offline:
        return AppColors.muted;
      case SyncBadgeState.pending:
        return AppColors.amber;
      case SyncBadgeState.syncFailed:
        return AppColors.red;
    }
  }

  Color get background {
    switch (state) {
      case SyncBadgeState.online:
      case SyncBadgeState.syncing:
        return AppColors.greenTint;
      case SyncBadgeState.offline:
        return AppColors.subtleFill;
      case SyncBadgeState.pending:
        return AppColors.amberTint;
      case SyncBadgeState.syncFailed:
        return AppColors.redTint;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 9, vertical: compact ? 4 : 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: foreground.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 14 : 15, color: foreground),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontFamily: 'Inter',
              fontSize: compact ? 11.5 : 12,
              fontWeight: FontWeight.w600,
              color: foreground,
              height: 1.2,
            ),
          ),
          if (state == SyncBadgeState.syncFailed && onRetry != null && !compact) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: onRetry,
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                child: Text(
                  'Retry',
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                    decoration: TextDecoration.underline,
                    decorationColor: foreground,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    Widget result = pill;
    if (state == SyncBadgeState.syncFailed && onRetry != null && compact) {
      result = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          pill,
          IconButton(
            onPressed: onRetry,
            tooltip: 'Retry sync',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 32),
            icon: Icon(Icons.refresh, size: 18, color: foreground),
          ),
        ],
      );
    }
    final text = tooltip;
    if (text != null && text.isNotEmpty) {
      return Tooltip(message: text, child: result);
    }
    return result;
  }
}

/// Badge wired to live connectivity and sync state.
class LiveConnectivityBadge extends ConsumerWidget {
  const LiveConnectivityBadge({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(syncControllerProvider);
    final state = controller.badgeState;
    return ConnectivityBadge(
      state: state,
      pendingCount: controller.counts.pendingTotal,
      compact: compact,
      tooltip: controller.badgeDetail,
      onRetry: state == SyncBadgeState.syncFailed
          ? () {
              controller.syncNow();
            }
          : null,
    );
  }
}
