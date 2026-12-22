import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Local notification abstraction so reminders and inbox alerts can be tested
/// without platform channels.
abstract class LocalNotifier {
  Future<void> initialize();
  Future<bool> requestPermission();
  Future<void> show({required int id, required String title, required String body, String? payload});
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  });
  Future<void> cancel(int id);
  Future<void> cancelAll();
}

int newNotificationId() => DateTime.now().microsecondsSinceEpoch.remainder(0x7fffffff);

const _reminderChannel = AndroidNotificationDetails(
  'agriconnect_reminders',
  'Farm reminders',
  channelDescription: 'Reminders you scheduled for farm activities',
  importance: Importance.high,
  priority: Priority.high,
);

const _alertsChannel = AndroidNotificationDetails(
  'agriconnect_alerts',
  'AgriConnect alerts',
  channelDescription: 'Advisories and announcements from AgriConnect',
  importance: Importance.defaultImportance,
  priority: Priority.defaultPriority,
);

const _iosDetails = DarwinNotificationDetails();

const _reminderDetails = NotificationDetails(android: _reminderChannel, iOS: _iosDetails);
const _alertDetails = NotificationDetails(android: _alertsChannel, iOS: _iosDetails);

class FlutterLocalNotifier implements LocalNotifier {
  FlutterLocalNotifier([FlutterLocalNotificationsPlugin? plugin])
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    try {
      final name = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(name));
    } catch (_) {
      // Fall back to Philippine time if the platform timezone is unavailable.
      try {
        tz.setLocalLocation(tz.getLocation('Asia/Manila'));
      } catch (_) {}
    }
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    try {
      await _plugin.initialize(settings);
      _initialized = true;
    } catch (e) {
      debugPrint('Local notifications could not be initialized: $e');
    }
  }

  @override
  Future<bool> requestPermission() async {
    await initialize();
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        final granted = await android.requestNotificationsPermission();
        return granted ?? false;
      }
      final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        final granted = await ios.requestPermissions(alert: true, badge: true, sound: true);
        return granted ?? false;
      }
      return true;
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
      return false;
    }
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    String? payload,
    bool reminder = false,
  }) async {
    await initialize();
    if (!_initialized) return;
    try {
      await _plugin.show(id, title, body, reminder ? _reminderDetails : _alertDetails, payload: payload);
    } catch (e) {
      debugPrint('Could not show notification: $e');
    }
  }

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    await initialize();
    if (!_initialized) return;
    final when = scheduledAt.toUtc();
    if (!when.isAfter(DateTime.now().toUtc())) return;
    try {
      await _plugin.zonedSchedule(
        id,
        title,
        body,
        tz.TZDateTime.from(when, tz.local),
        _reminderDetails,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: payload,
      );
    } catch (e) {
      debugPrint('Could not schedule reminder: $e');
    }
  }

  @override
  Future<void> cancel(int id) async {
    try {
      await _plugin.cancel(id);
    } catch (_) {
      // Cancelling a non-existent alarm is harmless.
    }
  }

  @override
  Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }
}

/// Test/untrusted-environment implementation. Never displays notifications.
class NoopNotifier implements LocalNotifier {
  final List<String> shown = [];

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> show({required int id, required String title, required String body, String? payload}) async {
    shown.add('$title: $body');
  }

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {}

  @override
  Future<void> cancel(int id) async {}

  @override
  Future<void> cancelAll() async {}
}
