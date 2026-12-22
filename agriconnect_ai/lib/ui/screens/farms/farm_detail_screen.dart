import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import '../activities/activity_form_screen.dart';
import '../activities/activity_meta.dart';
import 'crop_form_screen.dart';
import 'farm_form_screen.dart';

class FarmDetailScreen extends ConsumerWidget {
  const FarmDetailScreen({super.key, required this.farmId});

  final String farmId;

  Future<void> _deleteFarm(BuildContext context, WidgetRef ref, FarmRow farm) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete ${farm.name}?',
      message: 'This removes the farm and its crops, activities, and reminders from this device. '
          'The deletion will also be synced to your account when you are online.',
      confirmLabel: 'Delete farm',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await ref.read(farmRepositoryProvider).deleteFarm(farm.id);
    if (context.mounted) {
      Navigator.of(context).pop();
      showAppSnack(context, 'Farm deleted.');
    }
  }

  Future<void> _deleteCrop(BuildContext context, WidgetRef ref, CropRow crop) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete ${crop.name}?',
      message: 'The crop will be removed from this farm and the deletion will sync when you are online.',
      confirmLabel: 'Delete crop',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await ref.read(farmRepositoryProvider).deleteCrop(crop.id);
    if (context.mounted) showAppSnack(context, 'Crop deleted.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    FarmRow? farm;
    for (final f in farms) {
      if (f.id == farmId) farm = f;
    }
    if (farm == null) {
      return Scaffold(
        appBar: const AgriAppBar(title: 'Farm'),
        body: EmptyState(
          icon: Icons.agriculture_outlined,
          title: 'Farm not available',
          message: 'It may have been deleted on this device.',
          actionLabel: 'Go back',
          onAction: () => Navigator.of(context).pop(),
        ),
      );
    }
    final currentFarm = farm;
    final crops = ref.watch(cropsProvider(farmId)).valueOrNull ?? const <CropRow>[];
    final activities = ref.watch(activitiesProvider(farmId)).valueOrNull ?? const <ActivityRow>[];

    return Scaffold(
      appBar: AgriAppBar(
        title: currentFarm.name,
        actions: [
          IconButton(
            tooltip: 'Edit farm',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final saved = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => FarmFormScreen(existing: currentFarm)),
              );
              if (saved == true && context.mounted) {
                showAppSnack(context, 'Farm updated on this device.');
              }
            },
          ),
          PopupMenuButton<String>(
            tooltip: 'More actions',
            onSelected: (value) {
              if (value == 'delete') _deleteFarm(context, ref, currentFarm);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline, size: 19, color: AppColors.red),
                    SizedBox(width: 8),
                    Text('Delete farm', style: TextStyle(color: AppColors.red)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        currentFarm.name,
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                    ),
                    SyncStateTag(syncState: currentFarm.syncState, syncError: currentFarm.syncError),
                  ],
                ),
                const SizedBox(height: 10),
                DetailRow(label: 'Location', value: currentFarm.location ?? 'Not set'),
                DetailRow(
                  label: 'Size',
                  value: currentFarm.sizeHectares == null ? 'Not set' : '${currentFarm.sizeHectares} ha',
                ),
                DetailRow(
                  label: 'Coordinates',
                  value: currentFarm.latitude != null && currentFarm.longitude != null
                      ? '${currentFarm.latitude!.toStringAsFixed(4)}, ${currentFarm.longitude!.toStringAsFixed(4)}'
                      : 'Not set',
                ),
                if (currentFarm.notes != null && currentFarm.notes!.isNotEmpty) ...[
                  const Divider(height: 22),
                  Text(
                    'Notes',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.muted),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    currentFarm.notes!,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.5),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 22),
          SectionHeader(
            title: 'Crops (${crops.length})',
            actionLabel: 'Add crop',
            onAction: () async {
              final saved = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => CropFormScreen(farmId: currentFarm.id)),
              );
              if (saved == true && context.mounted) showAppSnack(context, 'Crop saved on this device.');
            },
          ),
          if (crops.isEmpty)
            const AppCard(
              color: AppColors.subtleFill,
              child: Text(
                'No crops recorded for this farm yet. Add a crop to track its stage, planting date, and harvest.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
              ),
            )
          else
            ...crops.map(
              (crop) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  padding: EdgeInsets.zero,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () async {
                      final saved = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(builder: (_) => CropFormScreen(farmId: currentFarm.id, existing: crop)),
                      );
                      if (saved == true && context.mounted) showAppSnack(context, 'Crop updated on this device.');
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(13),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(Icons.grass_outlined, size: 20, color: AppColors.green),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  crop.variety == null || crop.variety!.isEmpty
                                      ? crop.name
                                      : '${crop.name} · ${crop.variety}',
                                  style: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  [
                                    crop.status[0].toUpperCase() + crop.status.substring(1),
                                    if (crop.areaHectares != null) '${crop.areaHectares} ha',
                                    if (crop.plantedOn != null) 'Planted ${formatDate(crop.plantedOn)}',
                                    if (crop.expectedHarvestOn != null) 'Harvest ${formatDate(crop.expectedHarvestOn)}',
                                  ].join(' · '),
                                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                                ),
                                if (crop.syncState != 'synced') ...[
                                  const SizedBox(height: 6),
                                  SyncStateTag(syncState: crop.syncState, syncError: crop.syncError),
                                ],
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Delete crop',
                            icon: const Icon(Icons.delete_outline, size: 20, color: AppColors.muted),
                            onPressed: () => _deleteCrop(context, ref, crop),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 18),
          SectionHeader(
            title: 'Farm activities (${activities.length})',
            actionLabel: 'Add activity',
            onAction: () async {
              final saved = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => ActivityFormScreen(initialFarmId: currentFarm.id)),
              );
              if (saved == true && context.mounted) showAppSnack(context, 'Activity saved on this device.');
            },
          ),
          if (activities.isEmpty)
            const AppCard(
              color: AppColors.subtleFill,
              child: Text(
                'No activities logged for this farm yet. Record watering, fertilizing, scouting, or harvest work here.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
              ),
            )
          else
            ...activities.take(8).map(
                  (activity) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      padding: EdgeInsets.zero,
                      child: ListTile(
                        leading: Icon(activityTypeIcon(activity.type)),
                        title: Text(activity.title),
                        subtitle: Text(
                          '${activityTypeLabel(activity.type)} · ${formatDateTime(activity.performedAt)}',
                        ),
                        trailing: const Icon(Icons.chevron_right, color: AppColors.muted),
                        onTap: () async {
                          final saved = await Navigator.of(context).push<bool>(
                            MaterialPageRoute(
                              builder: (_) => ActivityFormScreen(
                                initialFarmId: currentFarm.id,
                                existing: activity,
                              ),
                            ),
                          );
                          if (saved == true && context.mounted) showAppSnack(context, 'Activity updated on this device.');
                        },
                      ),
                    ),
                  ),
                ),
        ],
      ),
    );
  }
}
