import 'dart:io';

import 'package:agriconnect_ai/core/network/api_client.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/content_repository.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'support/test_support.dart';

Map<String, dynamic> guideJson(
  String id, {
  String title = 'Guide',
  int version = 1,
  String? contentMd,
}) =>
    {
      'id': id,
      'title': title,
      'category': 'Irrigation',
      'summary': 'Summary of $id',
      'content_md': ?contentMd,
      'read_minutes': 5,
      'version': version,
      'updated_at': '2026-06-01T08:00:00Z',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  ApiClient? api;

  ApiClient useApi(MockClientHandler handler) {
    api = apiWith(handler);
    return api!;
  }

  setUp(() {
    db = AppDatabase.memory();
  });

  tearDown(() async {
    api?.dispose();
    api = null;
    await db.close();
  });

  test('bundled model metadata loads from assets and matches the documented model', () async {
    final repo = ContentRepository(db, useApi((_) async => jsonResponse({})));
    final first = await repo.modelMetadata();
    final second = await repo.modelMetadata();
    expect(identical(first, second), isTrue);
    expect(first.id, 'plantvillage-38class');
    expect(first.classes, hasLength(38));
    expect(first.crops, hasLength(14));
    expect(first.confidenceThreshold, 0.60);
    expect(first.marginThreshold, 0.15);
    expect(first.normalizeCrop('tomato'), 'Tomato');
    expect(first.normalizeCrop('Rice'), isNull);
    expect(first.classByIndex(0)!.index, 0);
    expect(first.classByKey(first.classes.last.key)!.index, 37);
    expect(first.classByIndex(99), isNull);
  });

  test('seedBundledContent seeds offline disease references and two starter guides', () async {
    final repo = ContentRepository(db, useApi((_) async => jsonResponse({})));
    await repo.seedBundledContent();

    final refs = await repo.getDiseaseReferences();
    expect(refs, hasLength(38));
    expect(refs.map((r) => r.crop).toSet(), hasLength(14));
    expect(refs.every((r) => r.summary.isNotEmpty), isTrue);
    expect(refs.every((r) => r.symptoms.startsWith('[')), isTrue);
    final tomato = await repo.getDiseaseReference(refs.firstWhere((r) => r.crop == 'Tomato').key);
    expect(tomato, isNotNull);

    final guides = await repo.getGuides();
    expect(guides.map((g) => g.id).toSet(), {'water-smart-rice', 'tomato-leaf-disease-basics'});
    for (final guide in guides) {
      expect(guide.isDownloaded, isTrue);
      expect(guide.isBundled, isTrue);
      expect(guide.contentMd, isNotEmpty);
      expect(guide.version, 1);
    }

    // Seeding again is idempotent.
    await repo.seedBundledContent();
    expect(await repo.getDiseaseReferences(), hasLength(38));
    expect(await repo.getGuides(), hasLength(2));
  });

  test('seedBundledContent does not overwrite an already downloaded non-bundled guide', () async {
    final repo = ContentRepository(db, useApi((_) async => jsonResponse({})));
    await repo.seedBundledContent();
    await db.into(db.guides).insertOnConflictUpdate(
          GuidesCompanion.insert(
            id: 'water-smart-rice',
            title: 'Server updated version',
            category: 'Water',
            summary: 'Fetched from server',
            contentMd: const Value('Server body text'),
            version: const Value(2),
            updatedAt: DateTime.utc(2026, 6, 1),
            isDownloaded: const Value(true),
            isBundled: const Value(false),
          ),
        );

    await repo.seedBundledContent();
    final guide = await repo.getGuide('water-smart-rice');
    expect(guide!.title, 'Server updated version');
    expect(guide.version, 2);
    expect(guide.contentMd, 'Server body text');
    expect(guide.isBundled, isFalse);
  });

  test('refreshGuidesCatalog adds remote guides as not downloaded and marks stale downloaded copies', () async {
    final repo = ContentRepository(
      db,
      useApi((request) async {
        expect(request.url.path, '/api/v1/content/guides');
        return jsonResponse([
          // Same version as the bundled guide -> stays downloaded.
          guideJson('water-smart-rice', title: 'Water-smart rice irrigation', version: 1),
          // Newer than the bundled guide -> stale until re-downloaded.
          guideJson('tomato-leaf-disease-basics', title: 'Tomato leaf diseases (rev 2)', version: 2),
          // Brand new remote guide -> not downloaded.
          guideJson('new-guide', title: 'Compost basics', version: 1),
        ]);
      }),
    );
    await repo.seedBundledContent();

    final count = await repo.refreshGuidesCatalog();
    expect(count, 3);

    final water = (await repo.getGuide('water-smart-rice'))!;
    expect(water.isDownloaded, isTrue);
    expect(water.isBundled, isTrue);
    expect(water.contentMd, isNotEmpty);

    final tomato = (await repo.getGuide('tomato-leaf-disease-basics'))!;
    expect(tomato.version, 2);
    expect(tomato.title, 'Tomato leaf diseases (rev 2)');
    expect(tomato.isDownloaded, isFalse, reason: 'offline copy is stale after a newer server revision');
    expect(tomato.isBundled, isTrue);

    final fresh = (await repo.getGuide('new-guide'))!;
    expect(fresh.isDownloaded, isFalse);
    expect(fresh.isBundled, isFalse);
    expect(fresh.contentMd, isEmpty);
    expect(fresh.updatedAt, DateTime.utc(2026, 6, 1, 8));
  });

  test('downloadMissingGuides fetches only stale or missing articles and preserves bundled markers', () async {
    final requested = <String>[];
    final repo = ContentRepository(
      db,
      useApi((request) async {
        if (request.url.path == '/api/v1/content/guides') {
          return jsonResponse([
            guideJson('water-smart-rice', version: 1),
            guideJson('tomato-leaf-disease-basics', version: 2),
            guideJson('new-guide', title: 'Compost basics'),
          ]);
        }
        final id = request.url.pathSegments.last;
        requested.add(id);
        return jsonResponse(
          guideJson(
            id,
            title: 'Body of $id',
            version: id == 'tomato-leaf-disease-basics' ? 2 : 1,
            contentMd: '# $id\nSteps.',
          ),
        );
      }),
    );
    await repo.seedBundledContent();
    await repo.refreshGuidesCatalog();

    final downloaded = await repo.downloadMissingGuides();
    expect(downloaded, 2, reason: 'the up-to-date bundled guide is skipped');
    expect(requested.toSet(), {'tomato-leaf-disease-basics', 'new-guide'});

    final tomato = (await repo.getGuide('tomato-leaf-disease-basics'))!;
    expect(tomato.isDownloaded, isTrue);
    expect(tomato.contentMd, '# tomato-leaf-disease-basics\nSteps.');
    expect(tomato.isBundled, isTrue, reason: 'keeps the bundled marker after update');

    final fresh = (await repo.getGuide('new-guide'))!;
    expect(fresh.isDownloaded, isTrue);
    expect(fresh.isBundled, isFalse);
    expect(fresh.contentMd, contains('Steps.'));

    // Nothing left to download.
    requested.clear();
    expect(await repo.downloadMissingGuides(), 0);
    expect(requested, isEmpty);
  });

  test('downloadGuide handles a previously unknown guide id', () async {
    final repo = ContentRepository(
      db,
      useApi((_) async => jsonResponse(guideJson('surprise', title: 'Surprise guide', contentMd: 'Text'))),
    );
    final guide = await repo.downloadGuide('surprise');
    expect(guide.id, 'surprise');
    expect(guide.isDownloaded, isTrue);
    expect(guide.isBundled, isFalse);
    expect((await repo.getGuide('surprise'))!.contentMd, 'Text');
  });

  test('seeded content persists in a file database across a restart with no network', () async {
    final dir = await Directory.systemTemp.createTemp('agriconnect_content_');
    final file = File('${dir.path}${Platform.pathSeparator}content.sqlite');
    try {
      var disk = AppDatabase(NativeDatabase(file));
      var diskApi = apiWith((_) async => jsonResponse({}));
      await ContentRepository(disk, diskApi).seedBundledContent();
      await disk.close();
      diskApi.dispose();

      disk = AppDatabase(NativeDatabase(file));
      diskApi = apiWith((_) async => fail('offline restart must not call the network'));
      final repo = ContentRepository(disk, diskApi);
      expect(await repo.getDiseaseReferences(), hasLength(38));
      final guides = await repo.getGuides();
      expect(guides, hasLength(2));
      expect(guides.every((g) => g.contentMd.isNotEmpty), isTrue);
      await disk.close();
      diskApi.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
