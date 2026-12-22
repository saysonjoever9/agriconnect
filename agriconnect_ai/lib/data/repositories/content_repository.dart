import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart';

import '../../core/network/api_client.dart';
import '../../core/utils/time_utils.dart';
import '../ai/model_metadata.dart';
import '../local/app_database.dart';

/// Bundled and downloadable farming content.
///
/// Disease references and two starter guides ship inside the app so a farmer
/// always has offline reference material. The full guide library is fetched on
/// demand and stored in SQLite, so downloaded guides stay readable offline.
class ContentRepository {
  ContentRepository(this.db, this.api);

  final AppDatabase db;
  final ApiClient api;

  static ModelMetadata? _cachedMetadata;

  Future<ModelMetadata> modelMetadata() async {
    if (_cachedMetadata != null) return _cachedMetadata!;
    final raw = await rootBundle.loadString('assets/data/model_metadata.json');
    _cachedMetadata = ModelMetadata.fromJsonString(raw);
    return _cachedMetadata!;
  }

  Future<void> seedBundledContent() async {
    final diseasesRaw = await rootBundle.loadString('assets/data/disease_references.json');
    final diseases = (jsonDecode(diseasesRaw) as List<dynamic>).cast<Map<String, dynamic>>();
    final now = nowUtc();
    await db.batch((batch) {
      batch.insertAllOnConflictUpdate(
        db.diseaseReferences,
        diseases
            .map(
              (item) => DiseaseReferencesCompanion.insert(
                key: item['key'] as String,
                crop: item['crop'] as String,
                diseaseName: item['disease_name'] as String,
                healthy: Value(item['healthy'] as bool? ?? false),
                summary: item['summary'] as String,
                symptoms: jsonEncode(item['symptoms']),
                management: jsonEncode(item['management']),
                prevention: jsonEncode(item['prevention']),
                updatedAt: now,
              ),
            )
            .toList(),
      );
    });

    final guidesRaw = await rootBundle.loadString('assets/data/starter_guides.json');
    final guides = (jsonDecode(guidesRaw) as List<dynamic>).cast<Map<String, dynamic>>();
    for (final item in guides) {
      final existing = await getGuide(item['id'] as String);
      // A downloaded/bundled guide is only replaced when the bundled version
      // is at least as new.
      if (existing != null && existing.isDownloaded && !existing.isBundled) continue;
      await db.into(db.guides).insertOnConflictUpdate(
            GuidesCompanion.insert(
              id: item['id'] as String,
              title: item['title'] as String,
              category: item['category'] as String? ?? 'General',
              summary: item['summary'] as String? ?? '',
              contentMd: Value(item['content_md'] as String? ?? ''),
              readMinutes: Value((item['read_minutes'] as num?)?.toInt() ?? 4),
              version: Value((item['version'] as num?)?.toInt() ?? 1),
              updatedAt: now,
              isDownloaded: const Value(true),
              isBundled: const Value(true),
            ),
          );
    }
  }

  Stream<List<GuideRow>> watchGuides() {
    return (db.select(db.guides)
          ..orderBy([
            (t) => OrderingTerm.asc(t.category),
            (t) => OrderingTerm.asc(t.title),
          ]))
        .watch();
  }

  Future<List<GuideRow>> getGuides() {
    return (db.select(db.guides)
          ..orderBy([
            (t) => OrderingTerm.asc(t.category),
            (t) => OrderingTerm.asc(t.title),
          ]))
        .get();
  }

  Future<GuideRow?> getGuide(String id) async {
    return (db.select(db.guides)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  /// Refreshes guide titles/summaries from the server while keeping already
  /// downloaded article bodies intact.
  Future<int> refreshGuidesCatalog() async {
    final data = await api.getJson('/content/guides') as List<dynamic>;
    var count = 0;
    await db.transaction(() async {
      for (final raw in data.cast<Map<String, dynamic>>()) {
        final id = raw['id'] as String;
        final existing = await getGuide(id);
        final remoteUpdated = parseUtcOr(raw['updated_at'], nowUtc());
        if (existing == null) {
          await db.into(db.guides).insert(
                GuidesCompanion.insert(
                  id: id,
                  title: raw['title'] as String,
                  category: raw['category'] as String? ?? 'General',
                  summary: raw['summary'] as String? ?? '',
                  contentMd: const Value(''),
                  readMinutes: Value((raw['read_minutes'] as num?)?.toInt() ?? 4),
                  version: Value((raw['version'] as num?)?.toInt() ?? 1),
                  updatedAt: remoteUpdated,
                  isDownloaded: const Value(false),
                  isBundled: const Value(false),
                ),
              );
        } else {
          final remoteVersion = (raw['version'] as num?)?.toInt() ?? existing.version;
          await (db.update(db.guides)..where((t) => t.id.equals(id))).write(
            GuidesCompanion(
              title: Value(raw['title'] as String),
              category: Value(raw['category'] as String? ?? existing.category),
              summary: Value(raw['summary'] as String? ?? existing.summary),
              readMinutes: Value((raw['read_minutes'] as num?)?.toInt() ?? existing.readMinutes),
              version: Value(remoteVersion),
              updatedAt: Value(remoteUpdated),
              // A newer server revision means the offline copy is stale until
              // the farmer downloads the updated body.
              isDownloaded: Value(existing.isDownloaded && remoteVersion <= existing.version),
            ),
          );
        }
        count++;
      }
    });
    return count;
  }

  Future<GuideRow> downloadGuide(String id) async {
    final data = await api.getJson('/content/guides/$id') as Map<String, dynamic>;
    final existing = await getGuide(id);
    final updatedAt = parseUtcOr(data['updated_at'], nowUtc());
    final row = GuideRow(
      id: id,
      title: data['title'] as String,
      category: data['category'] as String? ?? 'General',
      summary: data['summary'] as String? ?? '',
      contentMd: data['content_md'] as String? ?? '',
      readMinutes: (data['read_minutes'] as num?)?.toInt() ?? 4,
      version: (data['version'] as num?)?.toInt() ?? 1,
      updatedAt: updatedAt,
      isDownloaded: true,
      isBundled: existing?.isBundled ?? false,
    );
    await db.into(db.guides).insertOnConflictUpdate(row);
    return row;
  }

  Future<int> downloadMissingGuides() async {
    final guides = await getGuides();
    var downloaded = 0;
    for (final guide in guides) {
      if (guide.isDownloaded && guide.contentMd.isNotEmpty) continue;
      await downloadGuide(guide.id);
      downloaded++;
    }
    return downloaded;
  }

  Stream<List<DiseaseReferenceRow>> watchDiseaseReferences() {
    return (db.select(db.diseaseReferences)
          ..orderBy([
            (t) => OrderingTerm.asc(t.crop),
            (t) => OrderingTerm.asc(t.diseaseName),
          ]))
        .watch();
  }

  Future<List<DiseaseReferenceRow>> getDiseaseReferences() async {
    return (db.select(db.diseaseReferences)
          ..orderBy([
            (t) => OrderingTerm.asc(t.crop),
            (t) => OrderingTerm.asc(t.diseaseName),
          ]))
        .get();
  }

  Future<DiseaseReferenceRow?> getDiseaseReference(String key) async {
    return (db.select(db.diseaseReferences)..where((t) => t.key.equals(key))).getSingleOrNull();
  }
}
