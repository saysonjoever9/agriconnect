import 'dart:convert';

import 'package:agriconnect_ai/core/network/api_exception.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/notification_repository.dart';
import 'package:agriconnect_ai/data/repositories/settings_repository.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';

import 'support/test_support.dart';

Map<String, dynamic> notificationJson(
  String id, {
  required DateTime createdAt,
  String title = 'Heavy rain advisory',
  bool read = false,
}) =>
    {
      'id': id,
      'title': title,
      'body': 'Drain low-lying fields before evening.',
      'category': 'weather',
      'read': read,
      'data': {'crop': 'Rice'},
      'created_at': createdAt.toIso8601String(),
    };

void main() {
  late AppDatabase db;
  late SettingsRepository settings;
  late RecordingNotifier notifier;

  setUp(() async {
    db = AppDatabase.memory();
    settings = SettingsRepository(db);
    await settings.ensureDefaults();
    notifier = RecordingNotifier();
  });

  tearDown(() async {
    await db.close();
  });

  test('first refresh is a silent baseline: cached, no device notifications, no since cursor', () async {
    final queries = <Map<String, String>>[];
    final api = apiWith((request) async {
      queries.add(request.url.queryParameters);
      return jsonResponse([
        notificationJson('n2', createdAt: DateTime.utc(2026, 6, 2), title: 'Second'),
        notificationJson('n1', createdAt: DateTime.utc(2026, 6, 1), title: 'First', read: true),
      ]);
    });
    final repo = NotificationRepository(db, api, settings, notifier);

    final added = await repo.refreshAndNotify(lowData: false);
    expect(added, 0);
    expect(queries.single, isEmpty, reason: 'baseline has no since parameter');
    expect(notifier.shown, isEmpty);
    final rows = await repo.getNotifications();
    expect(rows, hasLength(2));
    expect(rows.first.id, 'n2');
    expect(rows.first.read, isFalse);
    expect(rows.first.notifiedLocally, isTrue);
    expect(rows.last.read, isTrue);
    expect(rows.last.category, 'weather');
    expect(rows.last.dataJson, jsonEncode({'crop': 'Rice'}));
    expect(await settings.getDateTime(SettingKeys.notificationsLastAt), DateTime.utc(2026, 6,2));
    expect(await repo.lastCheckedAt(), isNotNull);
    api.dispose();
  });

  test('later refresh sends since=lastAt and notifies only for genuinely new items', () async {
    final queries = <Map<String, String>>[];
    final t1 = DateTime.utc(2026, 6, 1, 8);
    final t2 = DateTime.utc(2026, 6, 2, 8);
    final t3 = DateTime.utc(2026, 6, 3, 8);
    final api = apiWith((request) async {
      queries.add(request.url.queryParameters);
      if (queries.length == 1) {
        return jsonResponse([notificationJson('n1', createdAt: t1)]);
      }
      return jsonResponse([
        notificationJson('n1', createdAt: t1, read: true),
        notificationJson('n2', createdAt: t3, title: 'New alert'),
      ]);
    });
    final repo = NotificationRepository(db, api, settings, notifier);
    await repo.refreshAndNotify(lowData: false);
    await db.into(db.appNotifications).insert(
          AppNotificationsCompanion.insert(
            id: 'local-read',
            title: 'Read locally',
            body: '',
            read: const Value(true),
            createdAt: t2,
          ),
        );

    final added = await repo.refreshAndNotify(lowData: false, force: true);
    expect(added, 1);
    expect(queries[1]['since'], '2026-06-01T08:00:00.000Z');
    expect(notifier.shown, ['New alert: Drain low-lying fields before evening.']);
    final rows = await repo.getNotifications();
    final byId = {for (final r in rows) r.id: r};
    expect(byId['n2']!.notifiedLocally, isTrue);
    expect(byId['n2']!.read, isFalse);
    expect(byId['n1']!.read, isTrue, reason: 'server read flag is pulled in');
    expect(byId['local-read']!.read, isTrue);

    // Server must never un-read an item that was read on this device.
    final api2 = apiWith((request) async => jsonResponse([
          notificationJson('local-read', createdAt: t2, read: false),
        ]));
    final repo2 = NotificationRepository(db, api2, settings, notifier);
    final added2 = await repo2.refreshAndNotify(lowData: false, force: true);
    expect(added2, 0);
    final localRead = await (db.select(db.appNotifications)..where((t) => t.id.equals('local-read'))).getSingle();
    expect(localRead.read, isTrue);
    // The newest timestamp never moves backwards.
    expect(await settings.getDateTime(SettingKeys.notificationsLastAt), t3);
    api2.dispose();
    api.dispose();
  });

  test('refresh interval is honoured and stretched in Low Data Mode', () async {
    var calls = 0;
    final api = apiWith((request) async {
      calls++;
      return jsonResponse(<dynamic>[]);
    });
    final repo = NotificationRepository(db, api, settings, notifier);
    await repo.refreshAndNotify(lowData: false);
    expect(calls, 1);
    expect(await repo.refreshAndNotify(lowData: false), 0);
    expect(calls, 1, reason: 'freshly checked within 5 minutes');

    // 10 minutes later: normal mode refreshes, Low Data Mode (6h) does not.
    await settings.setDateTime(
      SettingKeys.notificationsCheckedAt,
      DateTime.now().toUtc().subtract(const Duration(minutes: 10)),
    );
    expect(await repo.refreshAndNotify(lowData: true), 0);
    expect(calls, 1);
    await repo.refreshAndNotify(lowData: false);
    expect(calls, 2);

    // force bypasses the interval even in Low Data Mode.
    await repo.refreshAndNotify(lowData: true, force: true);
    expect(calls, 3);
    api.dispose();
  });

  test('network failure during refresh propagates and does not advance the cursor', () async {
    final api = apiWith((request) async => jsonResponse({'detail': 'Unavailable'}, 503));
    final repo = NotificationRepository(db, api, settings, notifier);
    await expectLater(repo.refreshAndNotify(lowData: false), throwsA(isA<ApiException>()));
    expect(await settings.get(SettingKeys.notificationsCheckedAt), isNull);
    expect(await settings.get(SettingKeys.notificationsLastAt), isNull);
    api.dispose();
  });

  test('markRead online updates locally, calls the endpoint, and queues nothing', () async {
    final requests = <String>[];
    final api = apiWith((request) async {
      requests.add('${request.method} ${request.url.path}');
      return jsonResponse(<String, dynamic>{'ok': true});
    });
    final repo = NotificationRepository(db, api, settings, notifier);
    await db.into(db.appNotifications).insert(
          AppNotificationsCompanion.insert(
            id: 'n 1',
            title: 'T',
            body: 'B',
            createdAt: DateTime.utc(2026, 6, 1),
          ),
        );
    await repo.markRead('n 1', online: true);
    final row = await db.select(db.appNotifications).getSingle();
    expect(row.read, isTrue);
    expect(requests, ['POST /api/v1/notifications/n%201/read']);
    expect(await settings.get(SettingKeys.pendingNotificationReads), isNull);
    api.dispose();
  });

  test('markRead offline or on server failure queues the read id once and flushPendingReads drains it', () async {
    var fail = true;
    final requests = <String>[];
    final api = apiWith((request) async {
      requests.add(request.url.path);
      if (fail) return jsonResponse({'detail': 'Temporarily unavailable'}, 503);
      return jsonResponse(<String, dynamic>{});
    });
    final repo = NotificationRepository(db, api, settings, notifier);
    for (final id in ['n1', 'n2']) {
      await db.into(db.appNotifications).insert(
            AppNotificationsCompanion.insert(
              id: id,
              title: id,
              body: '',
              createdAt: DateTime.utc(2026, 6, 1),
            ),
          );
    }

    await repo.markRead('n1', online: false);
    await repo.markRead('n1', online: false);
    await repo.markRead('n2', online: true); // server 503 -> falls back to pending
    final pending = jsonDecode((await settings.get(SettingKeys.pendingNotificationReads))!) as List<dynamic>;
    expect(pending, ['n1', 'n2']);
    expect(requests, ['/api/v1/notifications/n2/read']);

    // Still failing: ids remain queued and the flush signals pending work.
    await expectLater(repo.flushPendingReads(), throwsA(isA<ApiException>().having((e) => e.isNetwork, 'isNetwork', true)));
    expect(jsonDecode((await settings.get(SettingKeys.pendingNotificationReads))!) as List<dynamic>, ['n1', 'n2']);

    fail = false;
    requests.clear();
    await repo.flushPendingReads();
    expect(requests, ['/api/v1/notifications/n1/read', '/api/v1/notifications/n2/read']);
    expect(await settings.get(SettingKeys.pendingNotificationReads), isNull);
    // Draining an empty queue is a no-op.
    requests.clear();
    await repo.flushPendingReads();
    expect(requests, isEmpty);
    api.dispose();
  });

  test('flushPendingReads drops 404s, keeps retryable failures, and throws while work remains', () async {
    final api = apiWith((request) async {
      if (request.url.path.endsWith('/gone/read')) return jsonResponse({'detail': 'Not found'}, 404);
      if (request.url.path.endsWith('/ok/read')) return jsonResponse(<String, dynamic>{});
      return jsonResponse({'detail': 'Busy'}, 503);
    });
    final repo = NotificationRepository(db, api, settings, notifier);
    await settings.set(SettingKeys.pendingNotificationReads, jsonEncode(['gone', 'ok', 'busy']));
    await expectLater(repo.flushPendingReads(), throwsA(isA<ApiException>()));
    expect(jsonDecode((await settings.get(SettingKeys.pendingNotificationReads))!) as List<dynamic>, ['busy']);
    api.dispose();
  });

  test('malformed pending read JSON is cleared safely', () async {
    final api = apiWith((request) async => jsonResponse({}));
    final repo = NotificationRepository(db, api, settings, notifier);
    await settings.set(SettingKeys.pendingNotificationReads, '{not-json');
    await repo.flushPendingReads();
    expect(await settings.get(SettingKeys.pendingNotificationReads), isNull);
    api.dispose();
  });

  test('markAllRead offline marks every unread row and queues their ids; online uses read-all', () async {
    final requests = <String>[];
    var failReadAll = false;
    final api = apiWith((request) async {
      requests.add('${request.method} ${request.url.path}');
      if (failReadAll) return jsonResponse({'detail': 'Busy'}, 503);
      return jsonResponse(<String, dynamic>{});
    });
    final repo = NotificationRepository(db, api, settings, notifier);
    for (final id in ['a', 'b', 'c']) {
      await db.into(db.appNotifications).insert(
            AppNotificationsCompanion.insert(
              id: id,
              title: id,
              body: '',
              read: Value(id == 'c'),
              createdAt: DateTime.utc(2026, 6, 1),
            ),
          );
    }

    await repo.markAllRead(online: false);
    expect(requests, isEmpty);
    expect((await repo.getNotifications()).every((n) => n.read), isTrue);
    final pending = jsonDecode((await settings.get(SettingKeys.pendingNotificationReads))!) as List<dynamic>;
    expect(pending.toSet(), {'a', 'b'}, reason: 'already-read rows are not queued');

    await settings.set(SettingKeys.pendingNotificationReads, null);
    await repo.db.update(repo.db.appNotifications).write(const AppNotificationsCompanion(read: Value(false)));
    failReadAll = true;
    await repo.markAllRead(online: true);
    expect(requests, ['POST /api/v1/notifications/read-all']);
    final queuedAfterFailure = jsonDecode((await settings.get(SettingKeys.pendingNotificationReads))!) as List<dynamic>;
    expect(queuedAfterFailure.toSet(), {'a', 'b', 'c'}, reason: 'failure queues every row that was unread');

    await settings.set(SettingKeys.pendingNotificationReads, null);
    failReadAll = false;
    requests.clear();
    await repo.markAllRead(online: true);
    expect(requests, ['POST /api/v1/notifications/read-all']);
    expect(await settings.get(SettingKeys.pendingNotificationReads), isNull);
    api.dispose();
  });

  test('watchUnreadCount tracks unread changes', () async {
    final api = apiWith((request) async => jsonResponse({}));
    final repo = NotificationRepository(db, api, settings, notifier);
    final seen = <int>[];
    final sub = repo.watchUnreadCount().listen(seen.add);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await db.into(db.appNotifications).insert(
          AppNotificationsCompanion.insert(id: 'x', title: 'x', body: '', createdAt: DateTime.utc(2026)),
        );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await repo.markRead('x', online: false);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await sub.cancel();
    expect(seen, contains(1));
    expect(seen.last, 0);
    api.dispose();
  });
}
