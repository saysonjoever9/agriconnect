import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/policies/low_data_policy.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/utils/time_utils.dart';
import '../../../core/widgets/common.dart';
import '../../../data/ai/model_manager.dart';
import '../../../data/ai/model_metadata.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';

class ModelManagerScreen extends ConsumerStatefulWidget {
  const ModelManagerScreen({super.key});

  @override
  ConsumerState<ModelManagerScreen> createState() => _ModelManagerScreenState();
}

class _ModelManagerScreenState extends ConsumerState<ModelManagerScreen> {
  ModelMetadata? _metadata;
  bool _loading = false;
  String? _error;
  String? _downloadingId;
  int? _received;
  int? _total;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initial());
  }

  Future<void> _initial() async {
    try {
      final metadata = await ref.read(contentRepositoryProvider).modelMetadata();
      if (mounted) setState(() => _metadata = metadata);
    } catch (_) {
      if (mounted) setState(() => _error = 'The bundled model description could not be loaded.');
    }
    final rows = ref.read(modelsProvider).valueOrNull ?? const <AiModelRow>[];
    if (rows.isEmpty && ref.read(syncControllerProvider).isOnline) {
      await _refreshManifest();
    }
  }

  Future<void> _refreshManifest() async {
    if (_loading) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      setState(() => _error = 'Connect to the internet to check for the on-device model.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await ref.read(modelManagerProvider).refreshManifest();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'The model list could not be checked right now. Try again later.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _download(AiModelRow model) async {
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      showAppSnack(context, 'Internet is needed to download the on-device model.', error: true);
      return;
    }
    final lowData = ref.read(lowDataModeProvider);
    if (!LowDataPolicy.allowModelDownload(lowData: lowData, onWifi: sync.isWifi)) {
      final proceed = await confirmDialog(
        context,
        title: 'Download ${formatBytes(model.sizeBytes)} on mobile data?',
        message: 'Low Data Mode normally waits for Wi-Fi before downloading the on-device model. '
            'If you continue now, the download can use a large amount of mobile data.',
        confirmLabel: 'Download on mobile data',
      );
      if (!proceed || !mounted) return;
    }
    setState(() {
      _downloadingId = model.id;
      _received = 0;
      _total = model.sizeBytes > 0 ? model.sizeBytes : null;
      _error = null;
    });
    try {
      await ref.read(modelManagerProvider).downloadModel(
        model.id,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            _total = (total != null && total > 0) ? total : _total;
          });
        },
      );
      if (mounted) showAppSnack(context, 'On-device model downloaded and verified. It now works without internet.');
    } on ModelDownloadException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    } catch (_) {
      if (mounted) showAppSnack(context, 'The model download could not be completed. Try again while online.', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _downloadingId = null;
          _received = null;
          _total = null;
        });
      }
    }
  }

  Future<void> _delete(AiModelRow model) async {
    final ok = await confirmDialog(
      context,
      title: 'Remove on-device model?',
      message: 'The downloaded model file (${formatBytes(model.sizeBytes)}) will be removed from this device. '
          'You can download it again later. Cloud leaf analysis is not affected.',
      confirmLabel: 'Remove model',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(modelManagerProvider).deleteModel(model.id);
      if (mounted) showAppSnack(context, 'On-device model removed.');
    } catch (_) {
      if (mounted) showAppSnack(context, 'The model file could not be removed. Try again.', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final modelsAsync = ref.watch(modelsProvider);
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final metadata = _metadata;
    final busy = _downloadingId != null;

    return Scaffold(
      appBar: AgriAppBar(
        title: 'On-device model',
        actions: [
          IconButton(
            tooltip: 'Check model list',
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _loading || busy ? null : _refreshManifest,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          const InlineNotice(
            tone: NoticeTone.info,
            title: 'Optional download, not bundled in the app',
            message: 'The on-device disease model is about 11 MB and is not included in the app installer. '
                'Download it once, then analyze leaf photos without internet. Cloud analysis remains available when online.',
          ),
          const SizedBox(height: 14),
          if (lowData) ...[
            const InlineNotice(
              tone: NoticeTone.info,
              title: 'Low Data Mode',
              message: 'Model downloads are not automatic. In Low Data Mode the download waits for Wi-Fi unless you confirm using mobile data.',
            ),
            const SizedBox(height: 14),
          ],
          if (_error != null) ...[
            InlineNotice(
              tone: NoticeTone.error,
              title: 'Model list',
              message: _error!,
              actionLabel: sync.isOnline && !_loading ? 'Try again' : null,
              onAction: sync.isOnline && !_loading ? _refreshManifest : null,
            ),
            const SizedBox(height: 14),
          ],
          if (metadata != null) ...[
            const SectionHeader(title: 'What this model can and cannot do'),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    metadata.name,
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 15.5, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Covers ${metadata.crops.length} crops: ${metadata.crops.join(', ')}. '
                    'It recognizes ${metadata.classes.length} leaf conditions, including healthy leaves.',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'It does not cover rice, other crops outside this list, pests, nutrient deficiency, or soil problems. '
                    'When confidence is below 60%, the top match is not clearly ahead, or the leaf does not match the selected crop, the result is marked uncertain instead of naming a disease.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5, color: AppColors.muted),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'On-device thresholds: confidence ≥ ${(metadata.confidenceThreshold * 100).round()}%, top-vs-second margin ≥ ${(metadata.marginThreshold * 100).round()} points. Input ${metadata.inputSize} × ${metadata.inputSize} RGB.',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
          ],
          const SectionHeader(title: 'Available model files'),
          modelsAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: LoadingView(message: 'Checking saved models…'),
            ),
            error: (e, _) => ErrorRetryView(
              message: 'Saved model information could not be opened.',
              onRetry: () => ref.invalidate(modelsProvider),
            ),
            data: (rows) {
              if (rows.isEmpty) {
                return EmptyState(
                  icon: Icons.memory_outlined,
                  title: 'Model list not loaded yet',
                  message: sync.isOnline
                      ? 'Tap below to check which on-device model the AgriConnect server offers. Nothing downloads until you choose it.'
                      : 'Connect to the internet once to load the model description. After downloading, scanning works offline.',
                  actionLabel: sync.isOnline && !_loading ? 'Check model list' : null,
                  onAction: sync.isOnline && !_loading ? _refreshManifest : null,
                );
              }
              return Column(
                children: rows
                    .map(
                      (model) => Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _ModelCard(
                          model: model,
                          downloading: _downloadingId == model.id,
                          anyDownloading: busy,
                          received: _downloadingId == model.id ? _received : null,
                          total: _downloadingId == model.id ? _total : null,
                          online: sync.isOnline,
                          onDownload: () => _download(model),
                          onDelete: () => _delete(model),
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
          const SizedBox(height: 8),
          const InlineNotice(
            tone: NoticeTone.info,
            title: 'Integrity and license',
            message: 'Every downloaded model is checked against the server-published SHA-256 digest before use. '
                'Model name, version, license, and source are listed on each model card and in the app’s third-party notices.',
          ),
        ],
      ),
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.model,
    required this.downloading,
    required this.anyDownloading,
    required this.received,
    required this.total,
    required this.online,
    required this.onDownload,
    required this.onDelete,
  });

  final AiModelRow model;
  final bool downloading;
  final bool anyDownloading;
  final int? received;
  final int? total;
  final bool online;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isReady = model.status == ModelStatuses.downloaded && model.localPath != null;
    final failed = model.status == ModelStatuses.failed;
    final progress = (total != null && total! > 0 && received != null) ? (received! / total!).clamp(0.0, 1.0) : null;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: AppColors.greenTint, borderRadius: BorderRadius.circular(10)),
                child: const Icon(Icons.memory_outlined, color: AppColors.green, size: 21),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model.name,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 15.5, fontWeight: FontWeight.w700, height: 1.3),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Version ${model.version} · ${formatBytes(model.sizeBytes)}',
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Tag(
                label: isReady
                    ? 'Downloaded'
                    : downloading
                        ? 'Downloading'
                        : failed
                            ? 'Download failed'
                            : 'Not downloaded',
                color: isReady
                    ? AppColors.green
                    : failed
                        ? AppColors.red
                        : downloading
                            ? AppColors.amber
                            : AppColors.muted,
                background: isReady
                    ? AppColors.greenTint
                    : failed
                        ? AppColors.redTint
                        : downloading
                            ? AppColors.amberTint
                            : AppColors.subtleFill,
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 10),
          DetailRow(label: 'License', value: model.license.isEmpty ? 'Not listed' : model.license),
          DetailRow(label: 'SHA-256', value: model.sha256.isEmpty ? 'Not listed' : model.sha256),
          if (model.downloadedAt != null && isReady)
            DetailRow(label: 'Downloaded', value: formatDateTime(model.downloadedAt)),
          if (model.error != null && model.error!.isNotEmpty) ...[
            const SizedBox(height: 6),
            InlineNotice(tone: NoticeTone.error, message: model.error!),
          ],
          if (downloading) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: progress, minHeight: 6, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 6),
            Text(
              total != null && received != null
                  ? '${formatBytes(received!)} of ${formatBytes(total!)} downloaded'
                  : 'Downloading…',
              style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
            ),
          ],
          const SizedBox(height: 12),
          if (isReady)
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Ready for offline scans on this device.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 13, color: AppColors.green, fontWeight: FontWeight.w600),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: anyDownloading ? null : onDelete,
                  icon: const Icon(Icons.delete_outline, size: 17),
                  label: const Text('Remove'),
                ),
              ],
            )
          else
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: anyDownloading || !online ? null : onDownload,
                icon: downloading
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.download_outlined, size: 18),
                label: Text(
                  downloading
                      ? 'Downloading…'
                      : online
                          ? (failed ? 'Try download again' : 'Download model (${formatBytes(model.sizeBytes)})')
                          : 'Connect to internet to download',
                ),
              ),
            ),
        ],
      ),
    );
  }
}
