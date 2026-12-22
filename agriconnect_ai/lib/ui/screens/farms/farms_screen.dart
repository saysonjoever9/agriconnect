import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import 'farm_detail_screen.dart';
import 'farm_form_screen.dart';

class FarmsScreen extends ConsumerWidget {
  const FarmsScreen({super.key});

  Future<void> _openForm(BuildContext context, WidgetRef ref, {FarmRow? existing}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => FarmFormScreen(existing: existing)),
    );
    if (saved == true && context.mounted) {
      showAppSnack(context, existing == null ? 'Farm saved on this device.' : 'Farm updated on this device.');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final farmsAsync = ref.watch(farmsProvider);
    final crops = ref.watch(cropsProvider(null)).valueOrNull ?? const [];

    return Scaffold(
      appBar: const AgriAppBar(title: 'Farms'),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(context, ref),
        backgroundColor: AppColors.green,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Add farm'),
      ),
      body: farmsAsync.when(
        loading: () => const LoadingView(message: 'Loading farms…'),
        error: (e, _) => ErrorRetryView(
          message: 'Your farms could not be opened. Try again.',
          onRetry: () => ref.invalidate(farmsProvider),
        ),
        data: (farms) {
          if (farms.isEmpty) {
            return EmptyState(
              icon: Icons.agriculture_outlined,
              title: 'No farms yet',
              message: 'Add your first farm to keep crops, field activities, reminders, and scans together. '
                  'Everything is saved on this device and works offline.',
              actionLabel: 'Add your first farm',
              onAction: () => _openForm(context, ref),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            itemCount: farms.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final farm = farms[index];
              final cropCount = crops.where((c) => c.farmId == farm.id).length;
              final details = <String>[
                if (farm.location != null && farm.location!.isNotEmpty) farm.location!,
                if (farm.sizeHectares != null) '${_formatNumber(farm.sizeHectares!)} ha',
                '$cropCount crop${cropCount == 1 ? '' : 's'}',
              ];
              return AppCard(
                padding: EdgeInsets.zero,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => FarmDetailScreen(farmId: farm.id)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: AppColors.greenTint,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.agriculture_outlined, color: AppColors.green),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                farm.name,
                                style: const TextStyle(
                                  fontFamily: 'Inter',
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                details.join(' · '),
                                style: const TextStyle(fontFamily: 'Inter', fontSize: 13, color: AppColors.muted),
                              ),
                              if (farm.syncState != 'synced') ...[
                                const SizedBox(height: 7),
                                SyncStateTag(syncState: farm.syncState, syncError: farm.syncError),
                              ],
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: AppColors.muted),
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

String _formatNumber(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return value.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

