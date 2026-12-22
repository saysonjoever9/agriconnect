import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

/// Local status values used by every syncable table.
class SyncStates {
  static const pending = 'pending';
  static const synced = 'synced';
  static const failed = 'failed';
}

class AnalysisStates {
  static const completed = 'completed';
  static const queuedCloud = 'queued_cloud';
  static const failed = 'failed';
}

class ImageUploadStates {
  static const pending = 'pending';
  static const uploaded = 'uploaded';
  static const disabled = 'disabled';
  static const missing = 'missing';
}

class ModelStatuses {
  static const available = 'available';
  static const downloading = 'downloading';
  static const downloaded = 'downloaded';
  static const failed = 'failed';
}

@DataClassName('FarmRow')
class Farms extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get location => text().nullable()();
  RealColumn get latitude => real().nullable()();
  RealColumn get longitude => real().nullable()();
  RealColumn get sizeHectares => real().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get syncState => text().withDefault(const Constant(SyncStates.pending))();
  TextColumn get syncError => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('CropRow')
class Crops extends Table {
  TextColumn get id => text()();
  TextColumn get farmId => text()();
  TextColumn get name => text()();
  TextColumn get variety => text().nullable()();
  RealColumn get areaHectares => real().nullable()();
  DateTimeColumn get plantedOn => dateTime().nullable()();
  DateTimeColumn get expectedHarvestOn => dateTime().nullable()();
  TextColumn get status => text().withDefault(const Constant('growing'))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get syncState => text().withDefault(const Constant(SyncStates.pending))();
  TextColumn get syncError => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('ActivityRow')
class Activities extends Table {
  TextColumn get id => text()();
  TextColumn get farmId => text()();
  TextColumn get cropId => text().nullable()();
  TextColumn get type => text()();
  TextColumn get title => text()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get performedAt => dateTime()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get syncState => text().withDefault(const Constant(SyncStates.pending))();
  TextColumn get syncError => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('ReminderRow')
class Reminders extends Table {
  TextColumn get id => text()();
  TextColumn get farmId => text().nullable()();
  TextColumn get title => text()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get dueAt => dateTime()();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();
  DateTimeColumn get completedAt => dateTime().nullable()();
  IntColumn get notificationId => integer().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get syncState => text().withDefault(const Constant(SyncStates.pending))();
  TextColumn get syncError => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('DetectionRow')
class Detections extends Table {
  TextColumn get id => text()();
  TextColumn get farmId => text().nullable()();
  TextColumn get cropSelected => text().nullable()();
  TextColumn get cropPredicted => text().nullable()();
  TextColumn get diseaseKey => text()();
  TextColumn get diseaseName => text()();
  RealColumn get confidence => real().withDefault(const Constant(0))();
  BoolColumn get uncertain => boolean().withDefault(const Constant(false))();
  TextColumn get source => text().withDefault(const Constant('on_device'))();
  TextColumn get modelVersion => text().nullable()();
  TextColumn get imagePath => text()();
  TextColumn get remoteImageUrl => text().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get capturedAt => dateTime()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get syncState => text().withDefault(const Constant(SyncStates.pending))();
  TextColumn get syncError => text().nullable()();
  TextColumn get analysisState => text().withDefault(const Constant(AnalysisStates.completed))();
  TextColumn get analysisError => text().nullable()();
  TextColumn get imageUploadState => text().withDefault(const Constant(ImageUploadStates.pending))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SyncQueueRow')
class SyncQueue extends Table {
  TextColumn get id => text()();
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();
  TextColumn get operation => text()();
  TextColumn get payload => text()();
  DateTimeColumn get payloadUpdatedAt => dateTime()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  DateTimeColumn get nextAttemptAt => dateTime().nullable()();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
        {entityType, entityId},
      ];
}

@DataClassName('SyncConflictRow')
class SyncConflicts extends Table {
  TextColumn get id => text()();
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();
  TextColumn get localPayload => text()();
  TextColumn get serverPayload => text()();
  DateTimeColumn get detectedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('WeatherSnapshotRow')
class WeatherSnapshots extends Table {
  TextColumn get id => text()();
  RealColumn get latitude => real()();
  RealColumn get longitude => real()();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();
  BoolColumn get stale => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('MarketPriceRow')
class MarketPrices extends Table {
  TextColumn get id => text()();
  TextColumn get crop => text()();
  TextColumn get variety => text().nullable()();
  TextColumn get region => text()();
  TextColumn get market => text()();
  TextColumn get unit => text()();
  RealColumn get priceMin => real()();
  RealColumn get priceMax => real()();
  RealColumn get priceAvg => real()();
  TextColumn get source => text()();
  TextColumn get sourceUrl => text().nullable()();
  DateTimeColumn get observedAt => dateTime()();
  DateTimeColumn get publishedAt => dateTime()();
  DateTimeColumn get cachedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('GuideRow')
class Guides extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get category => text()();
  TextColumn get summary => text()();
  TextColumn get contentMd => text().withDefault(const Constant(''))();
  IntColumn get readMinutes => integer().withDefault(const Constant(4))();
  IntColumn get version => integer().withDefault(const Constant(1))();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get isDownloaded => boolean().withDefault(const Constant(false))();
  BoolColumn get isBundled => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('DiseaseReferenceRow')
class DiseaseReferences extends Table {
  TextColumn get key => text()();
  TextColumn get crop => text()();
  TextColumn get diseaseName => text()();
  BoolColumn get healthy => boolean().withDefault(const Constant(false))();
  TextColumn get summary => text()();
  TextColumn get symptoms => text()();
  TextColumn get management => text()();
  TextColumn get prevention => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {key};
}

@DataClassName('SensorDeviceRow')
class SensorDevices extends Table {
  TextColumn get id => text()();
  TextColumn get farmId => text()();
  TextColumn get name => text()();
  DateTimeColumn get lastSeenAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SensorReadingRow')
class SensorReadings extends Table {
  IntColumn get id => integer()();
  TextColumn get deviceId => text()();
  TextColumn get deviceName => text().nullable()();
  TextColumn get farmId => text()();
  RealColumn get temperatureC => real().nullable()();
  RealColumn get humidityPct => real().nullable()();
  RealColumn get soilMoisturePct => real().nullable()();
  RealColumn get lightLux => real().nullable()();
  DateTimeColumn get recordedAt => dateTime()();
  DateTimeColumn get receivedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('ChatMessageRow')
class ChatMessages extends Table {
  TextColumn get id => text()();
  TextColumn get role => text()();
  TextColumn get content => text()();
  TextColumn get provider => text().nullable()();
  TextColumn get sourcesJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('NotificationRow')
class AppNotifications extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get body => text()();
  TextColumn get category => text().withDefault(const Constant('general'))();
  BoolColumn get read => boolean().withDefault(const Constant(false))();
  TextColumn get dataJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  BoolColumn get notifiedLocally => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AiModelRow')
class AiModels extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get version => text()();
  TextColumn get cropsJson => text()();
  IntColumn get sizeBytes => integer()();
  TextColumn get sha256 => text()();
  TextColumn get license => text()();
  TextColumn get downloadUrl => text()();
  TextColumn get localPath => text().nullable()();
  TextColumn get status => text().withDefault(const Constant(ModelStatuses.available))();
  TextColumn get error => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get downloadedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SettingRow')
class AppSettings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Farms,
    Crops,
    Activities,
    Reminders,
    Detections,
    SyncQueue,
    SyncConflicts,
    WeatherSnapshots,
    MarketPrices,
    Guides,
    DiseaseReferences,
    SensorDevices,
    SensorReadings,
    ChatMessages,
    AppNotifications,
    AiModels,
    AppSettings,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  AppDatabase.memory() : super(NativeDatabase.memory());

  @override
  int get schemaVersion => 1;

  static AppDatabase openDefault() {
    return AppDatabase(_openConnection());
  }

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, 'agriconnect.sqlite'));
      return NativeDatabase.createInBackground(file);
    });
  }
}
