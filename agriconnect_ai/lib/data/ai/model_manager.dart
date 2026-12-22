import 'dart:io';

import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/storage/local_image_store.dart';
import '../../core/utils/hash_utils.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';

class ModelDownloadException implements Exception {
  ModelDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Handles the optional on-device disease model: manifest, verified download,
/// status tracking, and removal. The ~11.5 MB model is never bundled in the
/// APK and is only fetched after an explicit user action.
class ModelManager {
  ModelManager({required this.db, required this.api, required this.files});

  final AppDatabase db;
  final ApiClient api;
  final LocalImageStore files;

  Stream<List<AiModelRow>> watchModels() => db.select(db.aiModels).watch();

  Future<List<AiModelRow>> getModels() => db.select(db.aiModels).get();

  Future<AiModelRow?> getModel(String id) async =>
      (db.select(db.aiModels)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> _reconcileFile(AiModelRow row) async {
    if (row.localPath == null || row.status != ModelStatuses.downloaded) return;
    if (!await File(row.localPath!).exists()) {
      await (db.update(db.aiModels)..where((t) => t.id.equals(row.id))).write(
        const AiModelsCompanion(
          localPath: Value(null),
          status: Value(ModelStatuses.available),
          downloadedAt: Value(null),
          error: Value('The downloaded model file was removed from this device.'),
        ),
      );
    }
  }

  /// Checks which models are currently usable on this device.
  Future<List<AiModelRow>> getReconciledModels() async {
    final rows = await getModels();
    for (final row in rows) {
      await _reconcileFile(row);
    }
    return getModels();
  }

  Future<AiModelRow?> downloadedModel() async {
    final rows = await getReconciledModels();
    for (final row in rows) {
      if (row.status == ModelStatuses.downloaded && row.localPath != null) return row;
    }
    return null;
  }

  Future<void> refreshManifest() async {
    final data = await api.getJson('/models/manifest') as Map<String, dynamic>;
    final models = (data['models'] as List<dynamic>).cast<Map<String, dynamic>>();
    for (final item in models) {
      final id = item['id'] as String;
      final existing = await getModel(id);
      final now = nowUtc();
      final localPath = existing?.localPath;
      final hasUsableFile = localPath != null && await File(localPath).exists();
      final shaMatches = existing?.sha256 == item['sha256'];
      final status = (hasUsableFile && shaMatches)
          ? ModelStatuses.downloaded
          : (existing?.status == ModelStatuses.downloading && existing?.sha256 == item['sha256']
              ? ModelStatuses.downloading
              : ModelStatuses.available);
      final row = AiModelsCompanion(
        id: Value(id),
        name: Value(item['name'] as String),
        version: Value(item['version'] as String),
        cropsJson: Value(_jsonList(item['crops'])),
        sizeBytes: Value((item['size_bytes'] as num?)?.toInt() ?? 0),
        sha256: Value(item['sha256'] as String? ?? ''),
        license: Value(item['license'] as String? ?? ''),
        downloadUrl: Value(item['download_url'] as String? ?? ''),
        localPath: Value(hasUsableFile && shaMatches ? localPath : null),
        status: Value(status),
        error: Value(status == ModelStatuses.available ? existing?.error : null),
        updatedAt: Value(now),
        downloadedAt: Value(hasUsableFile && shaMatches ? existing?.downloadedAt ?? now : null),
      );
      if (existing == null) {
        await db.into(db.aiModels).insert(row);
      } else {
        await (db.update(db.aiModels)..where((t) => t.id.equals(id))).write(row);
      }
    }
  }

  Future<AiModelRow?> downloadModel(
    String id, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final row = await getModel(id);
    if (row == null) {
      throw ModelDownloadException('Model is not listed in the manifest.');
    }
    final dir = await files.modelsDir();
    final destination = '${dir.path}${Platform.pathSeparator}$id.tflite';
    await (db.update(db.aiModels)..where((t) => t.id.equals(id))).write(
      AiModelsCompanion(
        status: const Value(ModelStatuses.downloading),
        error: const Value(null),
        updatedAt: Value(nowUtc()),
      ),
    );
    try {
      await api.downloadFile('/models/$id/file', destination, onProgress: onProgress);
      final digest = await sha256File(destination);
      if (row.sha256.isNotEmpty && digest != row.sha256) {
        final bad = File(destination);
        if (await bad.exists()) await bad.delete();
        throw ModelDownloadException(
          'Downloaded file failed its integrity check and was discarded.',
        );
      }
      final now = nowUtc();
      await (db.update(db.aiModels)..where((t) => t.id.equals(id))).write(
        AiModelsCompanion(
          localPath: Value(destination),
          status: const Value(ModelStatuses.downloaded),
          error: const Value(null),
          updatedAt: Value(now),
          downloadedAt: Value(now),
        ),
      );
      return await getModel(id);
    } on ModelDownloadException catch (e) {
      await _markFailed(id, e.message);
      rethrow;
    } on ApiException catch (e) {
      await _markFailed(id, e.message);
      throw ModelDownloadException(e.message);
    } catch (e) {
      await _markFailed(id, 'The download could not be completed.');
      throw ModelDownloadException('The download could not be completed.');
    }
  }

  Future<void> _markFailed(String id, String message) async {
    final current = await getModel(id);
    await (db.update(db.aiModels)..where((t) => t.id.equals(id))).write(
      AiModelsCompanion(
        // Keep a previously valid download usable if a re-download failed.
        status: Value(current?.localPath != null ? ModelStatuses.downloaded : ModelStatuses.failed),
        error: Value(message),
        updatedAt: Value(nowUtc()),
      ),
    );
  }

  Future<void> deleteModel(String id) async {
    final row = await getModel(id);
    if (row == null) return;
    if (row.localPath != null) {
      final f = File(row.localPath!);
      if (await f.exists()) await f.delete();
    }
    await (db.update(db.aiModels)..where((t) => t.id.equals(id))).write(
      AiModelsCompanion(
        localPath: const Value(null),
        status: const Value(ModelStatuses.available),
        error: const Value(null),
        updatedAt: Value(nowUtc()),
        downloadedAt: const Value(null),
      ),
    );
  }

  static String _jsonList(dynamic value) {
    if (value is List) return '["${value.join('","')}"]';
    return '[]';
  }
}
