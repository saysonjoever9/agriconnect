import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/ai/prediction_logic.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import '../../sync_actions.dart';
import 'disease_library_screen.dart';

class DetectionResultScreen extends ConsumerWidget {
  const DetectionResultScreen({
    super.key,
    required this.detectionId,
    this.livePrediction,
  });

  final String detectionId;

  /// Present immediately after an on-device scan so the result page can also
  /// show the top three matches and the exact uncertainty reason (those extra
  /// fields are not persisted in the core scan record).
  final PredictionResult? livePrediction;

  Future<void> _editNotes(BuildContext context, WidgetRef ref, DetectionRow row) async {
    final controller = TextEditingController(text: row.notes ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Scan notes'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 4,
          maxLength: 1000,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'e.g. Lower leaves near the irrigation ditch',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Save note'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !context.mounted) return;
    try {
      await ref.read(detectionRepositoryProvider).updateNotes(row.id, value.trim().isEmpty ? null : value.trim());
      if (context.mounted) showAppSnack(context, 'Note saved on this device.');
    } catch (_) {
      if (context.mounted) showAppSnack(context, 'The note could not be saved. Try again.', error: true);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, DetectionRow row) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete this scan?',
      message: 'The scan result, its notes, and the saved photo on this device will be removed. '
          'If it was already synced, the deletion will be sent to your account later.',
      confirmLabel: 'Delete scan',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(detectionRepositoryProvider).deleteDetection(row.id);
    navigator.pop();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Scan deleted.')));
  }

  Future<void> _retryCloud(BuildContext context, WidgetRef ref, DetectionRow row) async {
    final detections = ref.read(detectionRepositoryProvider);
    if (!await detections.imageExists(row.imagePath)) {
      if (context.mounted) {
        showAppSnack(
          context,
          'The local photo is missing, so this scan cannot be sent for cloud analysis.',
          error: true,
        );
      }
      return;
    }
    await detections.retryCloudAnalysis(row.id);
    if (!context.mounted) return;
    await performSyncNow(context, ref);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(detectionProvider(detectionId));
    final row = async.valueOrNull;
    if (async.isLoading && row == null) {
      return Scaffold(
        appBar: const AgriAppBar(title: 'Scan result'),
        body: const LoadingView(message: 'Opening scan…'),
      );
    }
    if (row == null || row.deleted) {
      return Scaffold(
        appBar: const AgriAppBar(title: 'Scan result'),
        body: EmptyState(
          icon: Icons.document_scanner_outlined,
          title: 'Scan not available',
          message: 'This scan may have been deleted.',
          actionLabel: 'Go back',
          onAction: () => Navigator.of(context).pop(),
        ),
      );
    }
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final backupImages = ref.watch(backupImagesProvider);
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    String? farmName;
    for (final f in farms) {
      if (f.id == row.farmId) farmName = f.name;
    }
    final completed = row.analysisState == AnalysisStates.completed;
    final queued = row.analysisState == AnalysisStates.queuedCloud;
    final failed = row.analysisState == AnalysisStates.failed;
    final uncertain = completed && (row.uncertain || row.diseaseKey == 'uncertain');
    final healthy = completed && !uncertain && _looksHealthy(row);
    final localExists = row.imagePath.isNotEmpty && File(row.imagePath).existsSync();
    final top3 = livePrediction?.top3 ?? const <ClassScore>[];

    return Scaffold(
      appBar: AgriAppBar(
        title: completed ? 'Scan result' : 'Cloud scan',
        actions: [
          IconButton(
            tooltip: 'Edit notes',
            icon: const Icon(Icons.edit_note_outlined),
            onPressed: () => _editNotes(context, ref, row),
          ),
          PopupMenuButton<String>(
            tooltip: 'More actions',
            onSelected: (value) {
              if (value == 'delete') _delete(context, ref, row);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline, size: 19, color: AppColors.red),
                    SizedBox(width: 8),
                    Text('Delete scan', style: TextStyle(color: AppColors.red)),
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
          _ScanPhoto(
            localPath: localExists ? row.imagePath : null,
            remoteUrl: row.remoteImageUrl,
            allowRemote: !lowData,
          ),
          if (completed) ...[
            const SizedBox(height: 16),
            _ResultHeader(row: row, uncertain: uncertain, healthy: healthy, live: livePrediction),
            if (uncertain) ...[
              const SizedBox(height: 12),
              InlineNotice(
                tone: NoticeTone.warning,
                title: 'Uncertain result',
                message: livePrediction?.uncertainReason ??
                    'The model could not confidently identify a disease from this photo. This can happen when the photo is '
                        'unclear, two conditions look alike, or the leaf does not match the selected crop. It does not mean the plant is healthy.',
              ),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Try a sharp, well-lit photo of a single affected leaf and check that the selected crop is correct. '
                  'If symptoms are spreading, ask your municipal agriculture office or local plant clinic.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5, color: AppColors.muted),
                ),
              ),
            ],
          ],
          if (queued) ...[
            const SizedBox(height: 14),
            InlineNotice(
              tone: NoticeTone.warning,
              title: 'Cloud analysis queued',
              message: row.analysisError != null
                  ? 'The last attempt did not finish: ${row.analysisError!} The scan is saved on this device and will be retried during sync.'
                  : 'This scan is saved on this device. It will be analyzed when you are online and your sync and data settings allow the upload.',
            ),
            const SizedBox(height: 10),
            PrimaryButton(
              label: sync.syncing ? 'Syncing…' : 'Sync now',
              icon: Icons.sync,
              loading: sync.syncing,
              onPressed: () => performSyncNow(context, ref),
            ),
            const SizedBox(height: 6),
            Text(
              sync.isOnline
                  ? 'AgriConnect services are reachable. Sync will send the photo for analysis.'
                  : 'You are offline right now. The photo and scan stay safe on this device until you reconnect.',
              style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
            ),
          ],
          if (failed) ...[
            const SizedBox(height: 14),
            InlineNotice(
              tone: NoticeTone.error,
              title: 'Cloud analysis could not be completed',
              message: row.analysisError ?? 'The service could not analyze this photo.',
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: localExists && row.cropSelected != null && !sync.syncing
                  ? () => _retryCloud(context, ref, row)
                  : null,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Try cloud analysis again'),
            ),
            if (!localExists)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'The original photo is no longer on this device, so this scan cannot be retried.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                ),
              ),
          ],
          if (completed && top3.isNotEmpty) ...[
            const SizedBox(height: 16),
            const SectionHeader(title: 'Top model matches'),
            AppCard(
              child: Column(
                children: [
                  for (var i = 0; i < top3.length; i++) ...[
                    if (i > 0) const Divider(height: 18),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                top3[i].diseaseName,
                                style: const TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                              Text(
                                top3[i].crop,
                                style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${(top3[i].confidence * 100).toStringAsFixed(1)}%',
                          style: const TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'The top three matches from this scan are shown for transparency. A result is only named when confidence is at least 60% and clearly ahead of the second match.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 12, height: 1.45, color: AppColors.muted),
              ),
            ),
          ],
          const SizedBox(height: 18),
          const SectionHeader(title: 'Scan details'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Saved on this device',
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                    SyncStateTag(syncState: row.syncState, syncError: row.syncError),
                  ],
                ),
                const Divider(height: 20),
                DetailRow(label: 'Selected crop', value: friendlyCrop(row.cropSelected)),
                if (completed && row.cropPredicted != null) DetailRow(label: 'Model matched', value: friendlyCrop(row.cropPredicted)),
                DetailRow(
                  label: 'Analyzed by',
                  value: row.source == 'on_device' ? 'On this device (offline model)' : 'AgriConnect cloud service',
                ),
                if (row.modelVersion != null) DetailRow(label: 'Model version', value: row.modelVersion!),
                DetailRow(label: 'Captured', value: formatDateTime(row.capturedAt)),
                if (farmName != null) DetailRow(label: 'Farm', value: farmName),
                DetailRow(
                  label: 'Photo backup',
                  value: _photoBackupLabel(row, backupImages, localExists),
                ),
                if (row.notes != null && row.notes!.isNotEmpty) ...[
                  const Divider(height: 20),
                  const Text(
                    'Notes',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.muted),
                  ),
                  const SizedBox(height: 4),
                  Text(row.notes!, style: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.5)),
                ],
                if (row.syncError != null && row.syncState == SyncStates.failed) ...[
                  const SizedBox(height: 10),
                  InlineNotice(
                    tone: NoticeTone.error,
                    title: 'Could not sync this scan',
                    message: row.syncError!,
                    actionLabel: 'Open sync details',
                    onAction: () {
                      performSyncNow(context, ref);
                    },
                  ),
                ],
              ],
            ),
          ),
          if (completed && !uncertain && row.diseaseKey.isNotEmpty && row.diseaseKey != 'uncertain') ...[
            const SizedBox(height: 18),
            const SectionHeader(title: 'Offline disease reference'),
            _ReferencePreview(referenceKey: row.diseaseKey),
          ],
          const SizedBox(height: 18),
          const InlineNotice(
            tone: NoticeTone.info,
            message: 'This app is a screening aid and not a laboratory diagnosis. Confirm before spending on treatments, '
                'and follow product labels and local agriculture advice.',
          ),
        ],
      ),
    );
  }

  static bool _looksHealthy(DetectionRow row) =>
      row.diseaseKey.endsWith('_healthy') || row.diseaseName.startsWith('No disease detected');

  static String _photoBackupLabel(DetectionRow row, bool backupImages, bool localExists) {
    switch (row.imageUploadState) {
      case ImageUploadStates.uploaded:
        return 'Backed up to your account';
      case ImageUploadStates.pending:
        if (!backupImages) return 'Photo backup is turned off. The photo stays on this device.';
        return 'Pending — will upload during sync';
      case ImageUploadStates.disabled:
        return 'Photo backup is turned off. The photo stays on this device.';
      case ImageUploadStates.missing:
        return localExists
            ? 'Previous upload failed; kept on this device'
            : 'Photo file is missing on this device';
      default:
        return 'Stored on this device';
    }
  }
}

class _ScanPhoto extends StatelessWidget {
  const _ScanPhoto({required this.localPath, required this.remoteUrl, required this.allowRemote});

  final String? localPath;
  final String? remoteUrl;
  final bool allowRemote;

  @override
  Widget build(BuildContext context) {
    Widget content;
    if (localPath != null) {
      content = Image.file(
        File(localPath!),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const _PhotoPlaceholder(
          message: 'Photo preview could not be loaded from this device.',
        ),
      );
    } else if (remoteUrl != null && allowRemote) {
      content = Image.network(
        remoteUrl!,
        fit: BoxFit.cover,
        loadingBuilder: (context, child, progress) => progress == null
            ? child
            : const SizedBox(height: 190, child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
        errorBuilder: (_, _, _) => const _PhotoPlaceholder(
          message: 'The backed-up photo could not be loaded. Check your connection.',
        ),
      );
    } else if (remoteUrl != null && !allowRemote) {
      content = const _PhotoPlaceholder(
        message: 'Low Data Mode is on. The photo is backed up to your account and is not downloaded automatically.',
        icon: Icons.image_outlined,
      );
    } else {
      content = const _PhotoPlaceholder(
        message: 'No photo is stored on this device for this scan.',
        icon: Icons.image_not_supported_outlined,
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 220,
        width: double.infinity,
        color: AppColors.subtleFill,
        child: content,
      ),
    );
  }
}

class _PhotoPlaceholder extends StatelessWidget {
  const _PhotoPlaceholder({required this.message, this.icon = Icons.image_outlined});

  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: AppColors.muted),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _ResultHeader extends StatelessWidget {
  const _ResultHeader({
    required this.row,
    required this.uncertain,
    required this.healthy,
    required this.live,
  });

  final DetectionRow row;
  final bool uncertain;
  final bool healthy;
  final PredictionResult? live;

  @override
  Widget build(BuildContext context) {
    final confidence = (row.confidence * 100).round();
    final color = uncertain ? AppColors.amber : (healthy ? AppColors.green : AppColors.ink);
    final bg = uncertain ? AppColors.amberTint : (healthy ? AppColors.greenTint : Colors.white);
    final border = uncertain
        ? AppColors.amber.withValues(alpha: 0.3)
        : (healthy ? AppColors.green.withValues(alpha: 0.25) : AppColors.line);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12), border: Border.all(color: border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  row.diseaseName,
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (uncertain)
                const Tag(label: 'Needs confirmation', color: AppColors.amber, background: AppColors.amberTint)
              else if (healthy)
                const Tag(label: 'No disease class detected', color: AppColors.green, background: AppColors.greenTint)
              else
                const Tag(label: 'Possible disease match', color: AppColors.amber, background: AppColors.amberTint),
              Tag(label: 'Model confidence $confidence%'),
              if (row.cropPredicted != null) Tag(label: friendlyCrop(row.cropPredicted)),
            ],
          ),
          if (healthy) ...[
            const SizedBox(height: 10),
            const Text(
              'No disease class was strong enough to name. This is not proof that the plant is disease-free — keep scouting and compare with the reference guide.',
              style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.ink),
            ),
          ],
        ],
      ),
    );
  }
}

class _ReferencePreview extends ConsumerWidget {
  const _ReferencePreview({required this.referenceKey});

  final String referenceKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<DiseaseReferenceRow?>(
      future: ref.read(contentRepositoryProvider).getDiseaseReference(referenceKey),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const AppCard(child: Text('Looking up the offline reference…'));
        }
        final item = snapshot.data;
        if (item == null) {
          return const AppCard(
            child: Text(
              'No offline reference entry is available for this result. Ask your local agriculture office for guidance.',
              style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
            ),
          );
        }
        return AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.diseaseName,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 5),
              Text(
                item.summary,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DiseaseReferenceDetailScreen(referenceKey: item.key),
                    ),
                  ),
                  icon: const Icon(Icons.menu_book_outlined, size: 17),
                  label: const Text('Read symptoms and management'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
