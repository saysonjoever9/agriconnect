import 'dart:io';

import 'package:agriconnect_ai/core/storage/local_image_store.dart';
import 'package:agriconnect_ai/data/ai/model_manager.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/test_support.dart';

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LocalImageStore files;
  late List<http.Request> requests;

  final modelBytes = List<int>.generate(4096, (i) => (i * 31 + 7) % 256);
  final goodSha = sha256.convert(modelBytes).toString();

  Map<String, dynamic> manifestEntry({
    String id = 'plantvillage-38class',
    String sha = '',
    Object crops = const ['Tomato', 'Potato'],
  }) =>
      {
        'id': id,
        'name': 'PlantVillage Leaf Disease Classifier (38 classes)',
        'version': 'plantvillage-38class-1.0.0',
        'crops': crops,
        'size_bytes': modelBytes.length,
        'sha256': sha.isEmpty ? goodSha : sha,
        'license': 'Apache-2.0',
        'download_url': '/api/v1/models/$id/file',
      };

  setUp(() async {
    db = AppDatabase.memory();
    tempDir = await Directory.systemTemp.createTemp('agriconnect_model_');
    files = LocalImageStore(baseDir: tempDir);
    requests = [];
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  ModelManager build(Future<http.Response> Function(http.Request request) handler) {
    final api = apiWith((request) async {
      requests.add(request);
      return handler(request);
    });
    return ModelManager(db: db, api: api, files: files);
  }

  test('refreshManifest stores available models without downloading anything', () async {
    final manager = build((request) async {
      expect(request.url.path, '/api/v1/models/manifest');
      expect(request.headers['Authorization'], 'Bearer access-1');
      return jsonResponse({
        'models': [
          manifestEntry(),
          manifestEntry(id: 'other-model', crops: 'not-a-list'),
        ]
      });
    });
    await manager.refreshManifest();

    final models = await manager.getModels();
    expect(models, hasLength(2));
    final first = models.firstWhere((m) => m.id == 'plantvillage-38class');
    expect(first.name, contains('PlantVillage'));
    expect(first.version, 'plantvillage-38class-1.0.0');
    expect(first.cropsJson, '["Tomato","Potato"]');
    expect(first.sizeBytes, modelBytes.length);
    expect(first.sha256, goodSha);
    expect(first.license, 'Apache-2.0');
    expect(first.downloadUrl, '/api/v1/models/plantvillage-38class/file');
    expect(first.status, ModelStatuses.available);
    expect(first.localPath, isNull);
    expect(first.error, isNull);
    expect(await manager.downloadedModel(), isNull);
    final other = models.firstWhere((m) => m.id == 'other-model');
    expect(other.cropsJson, '[]');
    expect(await files.modelsDir().then((d) => d.listSync()), isEmpty);
  });

  test('downloadModel verifies SHA-256, reports progress, and stores the file', () async {
    var finalSha = goodSha;
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry(sha: finalSha)]
        });
      }
      if (request.url.path == '/api/v1/models/plantvillage-38class/file') {
        expect(request.method, 'GET');
        expect(request.headers['Authorization'], 'Bearer access-1');
        return http.Response.bytes(modelBytes, 200, headers: {'content-length': '${modelBytes.length}'});
      }
      return jsonResponse({'detail': 'not found'}, 404);
    });
    await manager.refreshManifest();

    final progress = <(int, int?)>[];
    final row = await manager.downloadModel('plantvillage-38class', onProgress: (r, t) => progress.add((r, t)));
    expect(row, isNotNull);
    expect(row!.status, ModelStatuses.downloaded);
    expect(row.error, isNull);
    expect(row.localPath, isNotNull);
    expect(row.downloadedAt, isNotNull);
    final saved = File(row.localPath!);
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsBytesSync(), modelBytes);
    expect(saved.path, endsWith('plantvillage-38class.tflite'));
    expect(File('${row.localPath!}.part').existsSync(), isFalse);
    expect(progress, isNotEmpty);
    expect(progress.last.$1, modelBytes.length);
    expect(progress.every((p) => p.$2 == null || p.$2 == modelBytes.length), isTrue);

    final reconciled = await manager.getReconciledModels();
    expect(reconciled.single.status, ModelStatuses.downloaded);
    expect((await manager.downloadedModel())!.id, 'plantvillage-38class');

    // A manifest refresh with the same digest keeps the downloaded file usable.
    await manager.refreshManifest();
    final again = await manager.getModel('plantvillage-38class');
    expect(again!.status, ModelStatuses.downloaded);
    expect(again.localPath, row.localPath);
    expect(again.sha256, goodSha);
  });

  test('downloadModel rejects a file whose digest does not match and deletes it', () async {
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry(sha: 'f' * 64)]
        });
      }
      return http.Response.bytes(modelBytes, 200);
    });
    await manager.refreshManifest();

    await expectLater(
      manager.downloadModel('plantvillage-38class'),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('integrity check'))),
    );
    final row = await manager.getModel('plantvillage-38class');
    expect(row!.status, ModelStatuses.failed);
    expect(row.error, contains('integrity check'));
    expect(row.localPath, isNull);
    final dir = await files.modelsDir();
    expect(dir.listSync(), isEmpty, reason: 'corrupt file and .part file must both be removed');
    expect(await manager.downloadedModel(), isNull);
  });

  test('downloadModel rejects a model that is not in the manifest', () async {
    final manager = build((_) async => fail('no request expected'));
    await expectLater(
      manager.downloadModel('missing'),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('manifest'))),
    );
    expect(requests, isEmpty);
  });

  test('server error during download marks the model failed with the server message', () async {
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry()]
        });
      }
      if (request.url.path.endsWith('/file')) {
        return jsonResponse({'detail': 'Model storage is not configured'}, 503);
      }
      return jsonResponse({'detail': 'bad request'}, 422);
    });
    await manager.refreshManifest();
    await expectLater(
      manager.downloadModel('plantvillage-38class'),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', 'Model storage is not configured')),
    );
    final row = await manager.getModel('plantvillage-38class');
    expect(row!.status, ModelStatuses.failed);
    expect(row.error, 'Model storage is not configured');
    expect(row.localPath, isNull);
  });

  test('a failed re-download keeps an existing verified download usable', () async {
    var failDownload = false;
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry()]
        });
      }
      if (failDownload) return jsonResponse({'detail': 'Service busy'}, 503);
      return http.Response.bytes(modelBytes, 200);
    });
    await manager.refreshManifest();
    final first = await manager.downloadModel('plantvillage-38class');
    expect(first!.status, ModelStatuses.downloaded);

    failDownload = true;
    await expectLater(manager.downloadModel('plantvillage-38class'), throwsA(isA<ModelDownloadException>()));
    final row = await manager.getModel('plantvillage-38class');
    expect(row!.status, ModelStatuses.downloaded, reason: 'previous copy remains valid');
    expect(row.localPath, first.localPath);
    expect(row.error, 'Service busy');
    expect(File(row.localPath!).existsSync(), isTrue);
  });

  test('deleteModel removes the file and returns the model to available', () async {
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry()]
        });
      }
      return http.Response.bytes(modelBytes, 200);
    });
    await manager.refreshManifest();
    final row = await manager.downloadModel('plantvillage-38class');
    final path = row!.localPath!;
    expect(File(path).existsSync(), isTrue);

    await manager.deleteModel('plantvillage-38class');
    expect(File(path).existsSync(), isFalse);
    final after = await manager.getModel('plantvillage-38class');
    expect(after!.status, ModelStatuses.available);
    expect(after.localPath, isNull);
    expect(after.downloadedAt, isNull);
    expect(after.error, isNull);

    // Deleting again or deleting an unknown id is harmless.
    await manager.deleteModel('plantvillage-38class');
    await manager.deleteModel('unknown');
  });

  test('reconcile resets downloaded rows whose file disappeared and reports why', () async {
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry(), manifestEntry(id: 'second-model')]
        });
      }
      return http.Response.bytes(modelBytes, 200);
    });
    await manager.refreshManifest();
    final first = await manager.downloadModel('plantvillage-38class');
    final second = await manager.downloadModel('second-model');
    expect(second!.status, ModelStatuses.downloaded);

    File(first!.localPath!).deleteSync();

    final reconciled = await manager.getReconciledModels();
    final byId = {for (final r in reconciled) r.id: r};
    expect(byId['plantvillage-38class']!.status, ModelStatuses.available);
    expect(byId['plantvillage-38class']!.localPath, isNull);
    expect(byId['plantvillage-38class']!.error, contains('removed from this device'));
    expect(byId['second-model']!.status, ModelStatuses.downloaded);
    expect(byId['second-model']!.localPath, second.localPath);
    final usable = await manager.downloadedModel();
    expect(usable!.id, 'second-model');
  });

  test('manifest refresh drops a downloaded model whose remote digest changed', () async {
    var sha = goodSha;
    final manager = build((request) async {
      if (request.url.path == '/api/v1/models/manifest') {
        return jsonResponse({
          'models': [manifestEntry(sha: sha)]
        });
      }
      return http.Response.bytes(modelBytes, 200);
    });
    await manager.refreshManifest();
    final row = await manager.downloadModel('plantvillage-38class');
    expect(row!.status, ModelStatuses.downloaded);

    sha = 'a' * 64;
    await manager.refreshManifest();
    final after = await manager.getModel('plantvillage-38class');
    expect(after!.status, ModelStatuses.available);
    expect(after.localPath, isNull);
    expect(after.sha256, sha);
  });

  test('watchModels emits database changes', () async {
    final manager = build((request) async => jsonResponse({
          'models': [manifestEntry()]
        }));
    final seen = <List<AiModelRow>>[];
    final sub = manager.watchModels().listen(seen.add);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await manager.refreshManifest();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await sub.cancel();
    expect(seen.last.single.id, 'plantvillage-38class');
  });
}
