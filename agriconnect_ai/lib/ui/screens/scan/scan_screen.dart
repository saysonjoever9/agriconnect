import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/storage/local_image_store.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/time_utils.dart';
import '../../../core/widgets/common.dart';
import '../../../data/ai/model_metadata.dart';
import '../../../data/ai/prediction_logic.dart';
import '../../../data/ai/tflite_classifier.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import 'detection_history_screen.dart';
import 'detection_result_screen.dart';
import 'disease_library_screen.dart';
import 'model_manager_screen.dart';

class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({super.key});

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  final ImagePicker _picker = ImagePicker();
  ModelMetadata? _metadata;
  String? _metadataError;
  String? _crop;
  String? _farmId;
  String? _imagePath;
  SavedImage? _imageInfo;
  bool _busy = false;
  String? _busyLabel;

  @override
  void initState() {
    super.initState();
    _loadMetadata();
  }

  Future<void> _loadMetadata() async {
    try {
      final metadata = await ref.read(contentRepositoryProvider).modelMetadata();
      if (!mounted) return;
      setState(() => _metadata = metadata);
    } catch (_) {
      if (!mounted) return;
      setState(() => _metadataError = 'The bundled model description could not be loaded.');
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    if (_busy) return;
    try {
      final picked = await _picker.pickImage(source: source);
      if (picked == null) return;
      setState(() {
        _busy = true;
        _busyLabel = 'Preparing photo…';
      });
      final bytes = await picked.readAsBytes();
      final lowData = ref.read(lowDataModeProvider);
      final saved = await ref.read(localImageStoreProvider).saveCapturedImage(bytes, lowData: lowData);
      final previous = _imagePath;
      if (!mounted) {
        // Screen went away while processing; clean up the orphaned file.
        await ref.read(localImageStoreProvider).deleteImage(saved.path);
        return;
      }
      setState(() {
        _imagePath = saved.path;
        _imageInfo = saved;
        _busy = false;
        _busyLabel = null;
      });
      // An unsaved rejected photo is replaced; files attached to saved scans are
      // never deleted here.
      if (previous != null && previous != saved.path) {
        await ref.read(localImageStoreProvider).deleteImage(previous);
      }
    } on PlatformException catch (e) {
      _resetBusy();
      if (!mounted) return;
      final denied = e.code.contains('camera_access_denied') || e.code.contains('photo_access_denied');
      showAppSnack(
        context,
        denied
            ? 'Camera or photo access was denied. Allow access in system settings and try again.'
            : 'The photo could not be opened. Try again.',
        error: true,
      );
    } on InvalidCapturedImageException catch (e) {
      _resetBusy();
      if (!mounted) return;
      showAppSnack(context, e.message, error: true);
    } catch (_) {
      _resetBusy();
      if (!mounted) return;
      showAppSnack(context, 'The photo could not be saved on this device. Check available storage and try again.', error: true);
    }
  }

  void _resetBusy() {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busyLabel = null;
    });
  }

  AiModelRow? _readyModel(List<AiModelRow> models, ModelMetadata metadata) {
    for (final model in models) {
      if (model.id == metadata.id && model.status == ModelStatuses.downloaded && model.localPath != null) {
        return model;
      }
    }
    return null;
  }

  Future<void> _openModelManager() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ModelManagerScreen()),
    );
  }

  Future<void> _analyzeOnDevice() async {
    final metadata = _metadata;
    if (_busy || metadata == null || _crop == null || _imagePath == null) return;
    final imagePath = _imagePath!;
    final crop = _crop!;
    setState(() {
      _busy = true;
      _busyLabel = 'Analyzing on this device…';
    });
    PredictionResult? prediction;
    String? failure;
    String? detectionId;
    var openModels = false;
    try {
      final manager = ref.read(modelManagerProvider);
      final model = await manager.downloadedModel();
      if (model == null || model.localPath == null) {
        failure = 'Download the on-device model before scanning offline.';
        openModels = true;
      } else {
        final classifier = ref.read(diseaseClassifierProvider);
        prediction = await classifier.classify(
          modelPath: model.localPath!,
          imagePath: imagePath,
          cropSelected: crop,
          metadata: metadata,
          modelVersion: model.version,
        );
        final backup = await ref.read(settingsRepositoryProvider).backupImages;
        detectionId = await ref.read(detectionRepositoryProvider).saveOnDeviceResult(
              result: prediction,
              imagePath: imagePath,
              farmId: _farmId,
              backupImage: backup,
            );
      }
    } on UnsupportedCropException catch (e) {
      failure = '${e.crop} is not supported by this model.';
    } on ModelInferenceException catch (e) {
      failure = e.message;
    } on ApiException catch (e) {
      failure = e.message;
    } catch (_) {
      failure = 'On-device analysis failed. Try again, or use cloud analysis when you are online.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busyLabel = null;
    });
    if (failure != null) {
      if (openModels) {
        showAppSnack(context, failure, error: true);
        await _openModelManager();
      } else {
        showAppSnack(context, failure, error: true);
      }
      return;
    }
    if (detectionId != null) {
      // The saved detection now owns the photo file; clear the form for the
      // next leaf without deleting it.
      setState(() {
        _imagePath = null;
        _imageInfo = null;
      });
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetectionResultScreen(
            detectionId: detectionId!,
            livePrediction: prediction,
          ),
        ),
      );
    }
  }

  Future<void> _analyzeInCloud() async {
    final metadata = _metadata;
    if (_busy || metadata == null || _crop == null || _imagePath == null) return;
    final sync = ref.read(syncControllerProvider);
    final lowData = ref.read(lowDataModeProvider);
    if (sync.isOnline && lowData && sync.isMobile) {
      final proceed = await confirmDialog(
        context,
        title: 'Use mobile data for cloud analysis?',
        message: 'Low Data Mode normally waits for Wi-Fi before uploading photos for cloud analysis. '
            'You can continue now using mobile data, or save the scan to finish later on Wi-Fi.',
        confirmLabel: 'Continue now',
        cancelLabel: 'Save for Wi-Fi',
      );
      if (!proceed) {
        // Queue the scan instead of uploading; sync will pick it up on Wi-Fi.
        if (!mounted) return;
        await _queueCloudOnly(uploadNow: false, lowData: lowData);
        return;
      }
    }
    await _queueCloudOnly(uploadNow: sync.isOnline, lowData: lowData);
  }

  Future<void> _queueCloudOnly({required bool uploadNow, required bool lowData}) async {
    final crop = _crop!;
    final imagePath = _imagePath!;
    setState(() {
      _busy = true;
      _busyLabel = uploadNow ? 'Uploading photo for cloud analysis…' : 'Saving scan for cloud analysis…';
    });
    final detections = ref.read(detectionRepositoryProvider);
    String? detectionId;
    String? failure;
    try {
      detectionId = await detections.queueCloudDetection(
        cropSelected: crop,
        imagePath: imagePath,
        farmId: _farmId,
      );
      if (uploadNow) {
        try {
          final result = await detections.analyzeInCloud(imagePath: imagePath, crop: crop);
          await detections.applyCloudResult(detectionId, result);
          final backup = await ref.read(settingsRepositoryProvider).backupImages;
          if (!backup) {
            await detections.markImageUnavailable(detectionId, ImageUploadStates.disabled);
          }
        } on ApiException catch (e) {
          if (e.isUnauthorized || e.isSessionExpired) {
            failure = e.message;
          } else if (e.isNetwork || e.retryable) {
            // Keep the scan queued for a later sync; explain on the result page.
            await detections.markAnalysisFailed(detectionId, e.message, retryable: true);
          } else {
            await detections.markAnalysisFailed(detectionId, e.message, retryable: false);
          }
        }
      }
    } catch (_) {
      failure = 'The scan could not be saved on this device. Check available storage and try again.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busyLabel = null;
    });
    if (failure != null) {
      showAppSnack(context, failure, error: true);
      return;
    }
    if (detectionId != null) {
      setState(() {
        _imagePath = null;
        _imageInfo = null;
      });
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetectionResultScreen(detectionId: detectionId!),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final metadata = _metadata;
    final models = ref.watch(modelsProvider).valueOrNull ?? const <AiModelRow>[];
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final validFarm = farms.any((f) => f.id == _farmId) ? _farmId : null;
    final readyModel = metadata == null ? null : _readyModel(models, metadata);
    final canScan = !_busy && _imagePath != null && _crop != null;

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Scan a leaf',
        actions: [
          IconButton(
            tooltip: 'Scan history',
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const DetectionHistoryScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Disease references',
            icon: const Icon(Icons.menu_book_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const DiseaseLibraryScreen()),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          const InlineNotice(
            tone: NoticeTone.info,
            title: 'Photograph one affected leaf',
            message: 'Use good light and keep the leaf sharp and centered. Scans are screening aids, not a laboratory diagnosis. '
                'The current model covers 14 crops only — it does not cover rice, pests, or soil problems.',
          ),
          const SizedBox(height: 18),
          if (_metadataError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: InlineNotice(tone: NoticeTone.error, message: _metadataError!),
            ),
          if (metadata == null && _metadataError == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: LoadingView(message: 'Preparing scanner…'),
            )
          else if (metadata != null) ...[
            const SectionHeader(title: '1. Crop and photo'),
            AppDropdown<String>(
              label: 'Which crop is this leaf from?',
              value: _crop,
              hint: 'Choose a supported crop',
              items: metadata.crops.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
              onChanged: _busy ? null : (v) => setState(() => _crop = v),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Only these 14 crops are supported by the disease model. For rice or other crops, use the Guides and Disease references.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
              ),
            ),
            const SizedBox(height: 14),
            AppDropdown<String>(
              label: 'Farm (optional)',
              value: validFarm,
              hint: 'No specific farm',
              items: [
                const DropdownMenuItem<String>(value: null, child: Text('No specific farm')),
                ...farms.map((f) => DropdownMenuItem(value: f.id, child: Text(f.name))),
              ],
              onChanged: _busy ? null : (v) => setState(() => _farmId = v),
            ),
            const SizedBox(height: 14),
            if (_imagePath == null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
                decoration: BoxDecoration(
                  color: AppColors.subtleFill,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.line),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.add_a_photo_outlined, size: 30, color: AppColors.muted),
                    const SizedBox(height: 8),
                    const Text(
                      'No leaf photo yet',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'Take a photo now or choose one from your gallery.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontFamily: 'Inter', fontSize: 13, color: AppColors.muted),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _busy ? null : () => _pickImage(ImageSource.camera),
                            icon: const Icon(Icons.photo_camera_outlined, size: 18),
                            label: const Text('Take photo'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : () => _pickImage(ImageSource.gallery),
                            icon: const Icon(Icons.photo_library_outlined, size: 18),
                            label: const Text('Gallery'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            else
              AppCard(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        File(_imagePath!),
                        height: 230,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          height: 180,
                          color: AppColors.subtleFill,
                          alignment: Alignment.center,
                          child: const Text('Photo preview is unavailable'),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_imageInfo != null)
                      Text(
                        '${_imageInfo!.width} × ${_imageInfo!.height} · ${formatBytes(_imageInfo!.bytes)}'
                        '${_imageInfo!.compressionRatio < 0.98 ? ' (compressed from ${formatBytes(_imageInfo!.originalBytes)})' : ''}'
                        '${lowData ? ' · Low Data Mode compression' : ''}',
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : () => _pickImage(ImageSource.camera),
                            icon: const Icon(Icons.photo_camera_outlined, size: 17),
                            label: const Text('Retake'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : () => _pickImage(ImageSource.gallery),
                            icon: const Icon(Icons.photo_library_outlined, size: 17),
                            label: const Text('Replace'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            if (_busy) ...[
              const SizedBox(height: 14),
              InlineNotice(
                tone: NoticeTone.info,
                title: _busyLabel ?? 'Working…',
                message: 'Keep the app open while this finishes.',
              ),
            ],
            const SizedBox(height: 22),
            const SectionHeader(title: '2. Choose how to analyze'),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.phone_android_outlined, size: 20, color: AppColors.green),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'On this device',
                          style: TextStyle(fontFamily: 'Inter', fontSize: 15.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Tag(
                        label: readyModel != null ? 'Model ready' : 'No model',
                        color: readyModel != null ? AppColors.green : AppColors.muted,
                        background: readyModel != null ? AppColors.greenTint : AppColors.subtleFill,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    readyModel != null
                        ? 'Works without internet using the downloaded ${readyModel.version} model (${formatBytes(readyModel.sizeBytes)}). The photo stays on this device unless photo backup is on.'
                        : 'Download the optional disease model once (about 11 MB), then analyze leaves offline. The model is not included in the app installer.',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.muted),
                  ),
                  const SizedBox(height: 12),
                  if (readyModel == null)
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _openModelManager,
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: const Text('Set up on-device model'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: canScan && _crop != null ? _analyzeOnDevice : null,
                      icon: const Icon(Icons.offline_bolt_outlined, size: 18),
                      label: const Text('Analyze on this device'),
                    ),
                  if (_crop == null && readyModel != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 7),
                      child: Text(
                        'Choose a crop and add a photo first.',
                        style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                    ),
                  if (readyModel != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _busy ? null : _openModelManager,
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 6)),
                        child: const Text('Manage on-device models'),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.cloud_outlined, size: 20, color: AppColors.green),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'AgriConnect cloud',
                          style: TextStyle(fontFamily: 'Inter', fontSize: 15.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Tag(
                        label: sync.isOnline ? 'Online' : 'Offline',
                        color: sync.isOnline ? AppColors.green : AppColors.muted,
                        background: sync.isOnline ? AppColors.greenTint : AppColors.subtleFill,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    sync.isOnline
                        ? 'Sends the photo to the AgriConnect service for analysis. If the connection drops, the scan is kept and finished during sync.'
                        : 'Internet is needed for cloud analysis. You can still save this scan now; it will be analyzed automatically during sync when you are online.',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.45, color: AppColors.muted),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: canScan ? _analyzeInCloud : null,
                    icon: Icon(sync.isOnline ? Icons.cloud_upload_outlined : Icons.schedule_send_outlined, size: 18),
                    label: Text(sync.isOnline ? 'Analyze in the cloud' : 'Save for cloud analysis later'),
                  ),
                  if (_crop == null || _imagePath == null)
                    const Padding(
                      padding: EdgeInsets.only(top: 7),
                      child: Text(
                        'Choose a crop and add a photo first.',
                        style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'The model can return an uncertain result when the photo is unclear, confidence is low, or the leaf does not match the selected crop. '
              'It gives no diagnosis for unsupported crops or for pests. Confirm important decisions with your local agriculture office.',
              style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.5, color: AppColors.muted),
            ),
          ],
        ],
      ),
    );
  }
}
