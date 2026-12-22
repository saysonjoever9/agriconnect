import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import 'detection_result_screen.dart';
import 'disease_library_screen.dart';

class DetectionHistoryScreen extends ConsumerWidget {
  const DetectionHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(detectionsProvider);
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final farmNames = {for (final f in farms) f.id: f.name};

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Scan history',
        actions: [
          IconButton(
            tooltip: 'Disease references',
            icon: const Icon(Icons.menu_book_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const DiseaseLibraryScreen()),
            ),
          ),
        ],
      ),
      body: async.when(
        loading: () => const LoadingView(message: 'Loading scans…'),
        error: (e, _) => ErrorRetryView(
          message: 'Scan history could not be opened.',
          onRetry: () => ref.invalidate(detectionsProvider),
        ),
        data: (scans) {
          if (scans.isEmpty) {
            return const EmptyState(
              icon: Icons.document_scanner_outlined,
              title: 'No leaf scans yet',
              message: 'Scans you save — on-device or queued for the cloud — are kept here on this device and sync with your account.',
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
            itemCount: scans.length + 1,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              if (index == 0) {
                return const Padding(
                  padding: EdgeInsets.only(bottom: 4),
                  child: Text(
                    'Saved on this device first. Opens offline; queued cloud scans complete during sync.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                  ),
                );
              }
              final scan = scans[index - 1];
              return _ScanTile(scan: scan, farmName: scan.farmId == null ? null : farmNames[scan.farmId]);
            },
          );
        },
      ),
    );
  }
}

class _ScanTile extends StatelessWidget {
  const _ScanTile({required this.scan, this.farmName});

  final DetectionRow scan;
  final String? farmName;

  @override
  Widget build(BuildContext context) {
    final exists = scan.imagePath.isNotEmpty && File(scan.imagePath).existsSync();
    final completed = scan.analysisState == AnalysisStates.completed;
    final queued = scan.analysisState == AnalysisStates.queuedCloud;
    final failed = scan.analysisState == AnalysisStates.failed;
    final title = completed ? scan.diseaseName : (queued ? 'Cloud analysis queued' : 'Cloud analysis failed');
    final subtitle = <String>[
      friendlyCrop(scan.cropSelected),
      if (completed) scan.uncertain ? 'Uncertain' : '${(scan.confidence * 100).round()}% confidence',
      formatDateTime(scan.capturedAt),
      ?farmName,
    ].join(' · ');

    return AppCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => DetectionResultScreen(detectionId: scan.id)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 54,
                  height: 54,
                  color: AppColors.subtleFill,
                  child: exists
                      ? Image.file(
                          File(scan.imagePath),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const Icon(Icons.image_outlined, color: AppColors.muted),
                        )
                      : Icon(
                          completed ? Icons.eco_outlined : Icons.cloud_queue_outlined,
                          color: completed ? AppColors.green : AppColors.amber,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w600, height: 1.3),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (completed && scan.uncertain)
                          const Tag(label: 'Uncertain', color: AppColors.amber, background: AppColors.amberTint),
                        if (completed && scan.source == 'cloud')
                          const Tag(label: 'Cloud result', color: AppColors.green, background: AppColors.greenTint),
                        if (queued) const Tag(label: 'Waiting for sync', color: AppColors.amber, background: AppColors.amberTint),
                        if (failed) const Tag(label: 'Analysis failed', color: AppColors.red, background: AppColors.redTint),
                        if (scan.syncState != SyncStates.synced)
                          SyncStateTag(syncState: scan.syncState, syncError: scan.syncError),
                      ],
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Icon(Icons.chevron_right, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
