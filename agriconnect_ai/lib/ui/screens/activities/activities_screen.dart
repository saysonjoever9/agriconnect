import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import 'activity_form_screen.dart';
import 'activity_meta.dart';

class ActivitiesScreen extends ConsumerWidget {
  const ActivitiesScreen({super.key});

  Future<void> _openForm(
    BuildContext context,
    WidgetRef ref, {
    ActivityRow? existing,
  }) async {
    final farms = ref.read(farmsProvider).valueOrNull ?? const <FarmRow>[];
    if (farms.isEmpty) {
      showAppSnack(context, 'Add a farm first, then log activities.', error: true);
      return;
    }
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ActivityFormScreen(existing: existing)),
    );
    if (saved == true && context.mounted) {
      showAppSnack(context, existing == null ? 'Activity saved on this device.' : 'Activity updated on this device.');
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, ActivityRow activity) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete this activity?',
      message: '“${activity.title}” will be removed from this device and the deletion will sync later.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await ref.read(farmRepositoryProvider).deleteActivity(activity.id);
    if (context.mounted) showAppSnack(context, 'Activity deleted.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activitiesAsync = ref.watch(activitiesProvider(null));
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final farmNames = {for (final f in farms) f.id: f.name};
    final crops = ref.watch(cropsProvider(null)).valueOrNull ?? const <CropRow>[];
    final cropNames = {for (final c in crops) c.id: c.name};

    return Scaffold(
      appBar: const AgriAppBar(title: 'Farm activities'),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(context, ref),
        backgroundColor: AppColors.green,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Log activity'),
      ),
      body: activitiesAsync.when(
        loading: () => const LoadingView(message: 'Loading activities…'),
        error: (e, _) => ErrorRetryView(
          message: 'Activities could not be opened. Try again.',
          onRetry: () => ref.invalidate(activitiesProvider(null)),
        ),
        data: (activities) {
          if (activities.isEmpty) {
            return EmptyState(
              icon: Icons.edit_calendar_outlined,
              title: 'No activities logged yet',
              message: 'Keep a simple record of watering, fertilizing, scouting, and harvest work. '
                  'Entries are saved offline and sync when you are online.',
              actionLabel: 'Log first activity',
              onAction: () => _openForm(context, ref),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            itemCount: activities.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final activity = activities[index];
              final farmName = farmNames[activity.farmId];
              final cropName = activity.cropId == null ? null : cropNames[activity.cropId];
              return AppCard(
                padding: EdgeInsets.zero,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openForm(context, ref, existing: activity),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: AppColors.greenTint,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(activityTypeIcon(activity.type), size: 19, color: AppColors.green),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                activity.title,
                                style: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                [
                                  activityTypeLabel(activity.type),
                                  ?farmName,
                                  ?cropName,
                                  formatDateTime(activity.performedAt),
                                ].join(' · '),
                                style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                              ),
                              if (activity.notes != null && activity.notes!.isNotEmpty) ...[
                                const SizedBox(height: 5),
                                Text(
                                  activity.notes!,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.ink),
                                ),
                              ],
                              if (activity.syncState != 'synced') ...[
                                const SizedBox(height: 7),
                                SyncStateTag(syncState: activity.syncState, syncError: activity.syncError),
                              ],
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Delete activity',
                          icon: const Icon(Icons.delete_outline, size: 20, color: AppColors.muted),
                          onPressed: () => _delete(context, ref, activity),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
