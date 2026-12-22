import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/common.dart';
import '../../data/repositories/farm_repository.dart';
import '../../providers.dart';

/// Builds a short, private farm summary for assistant requests. It is only
/// attached when the farmer is online and Low Data Mode is off.
Future<String?> buildFarmContext(FarmRepository farms) async {
  try {
    final farmRows = await farms.getFarms();
    if (farmRows.isEmpty) return null;
    final crops = await farms.getCrops();
    final parts = <String>[];
    for (final farm in farmRows.take(4)) {
      final names = crops.where((c) => c.farmId == farm.id).map((c) => c.name).toSet().take(3).join(', ');
      final where = (farm.location == null || farm.location!.isEmpty) ? '' : ' in ${farm.location}';
      parts.add('${farm.name}$where${names.isEmpty ? '' : ' (crops: $names)'}');
    }
    final text = 'Farmer farms: ${parts.join('; ')}.';
    return text.length > 900 ? text.substring(0, 900) : text;
  } catch (_) {
    return null;
  }
}

/// Shared manual "Sync Now" handler. Re-checks connectivity inside the sync
/// controller. In Low Data Mode on mobile data, the farmer is asked before
/// large photo/cloud-analysis uploads are included.
Future<void> performSyncNow(BuildContext context, WidgetRef ref) async {
  final controller = ref.read(syncControllerProvider);
  final settings = ref.read(settingsRepositoryProvider);
  if (controller.syncing) {
    showAppSnack(context, 'A sync is already running.');
    return;
  }
  final lowData = await settings.lowDataMode;
  final backupImages = await settings.backupImages;
  if (!context.mounted) return;
  final onMobile = controller.isMobile;
  final needsLargeUpload = controller.counts.pendingCloudAnalyses > 0 ||
      (backupImages && controller.counts.pendingImages > 0);
  var forceUploads = false;
  if (lowData && onMobile && needsLargeUpload) {
    final proceed = await confirmDialog(
      context,
      title: 'Sync large items on mobile data?',
      message: 'Low Data Mode normally waits for Wi-Fi before uploading photos and '
          'running cloud leaf scans. You can still send the small text records only, or include '
          'the large uploads for this sync now.',
      confirmLabel: 'Include uploads',
      cancelLabel: 'Text records only',
    );
    forceUploads = proceed;
  }
  final result = await controller.syncNow(forceUploads: forceUploads);
  if (!context.mounted) return;
  if (result.completed) {
    showAppSnack(context, controller.lastSummary ?? 'Sync complete.');
  } else {
    showAppSnack(
      context,
      result.error ?? 'Sync could not be completed. Your changes are still saved on this device.',
      error: true,
    );
  }
}
