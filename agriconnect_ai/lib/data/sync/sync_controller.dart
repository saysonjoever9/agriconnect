import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/network/connectivity_service.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/utils/time_utils.dart';
import '../repositories/settings_repository.dart';
import '../repositories/sync_counts_repository.dart';
import 'sync_engine.dart';

enum SyncBadgeState { online, offline, syncing, pending, syncFailed }

/// Coordinates connectivity probes, automatic sync triggers, manual Sync Now,
/// and the single source of truth for the connectivity badge.
class SyncController extends ChangeNotifier {
  SyncController({
    required this.connectivityService,
    required this.engine,
    required this.countsRepository,
    required this.settings,
  });

  final ConnectivityService connectivityService;
  final SyncEngine engine;
  final SyncCountsRepository countsRepository;
  final SettingsRepository settings;

  StreamSubscription<ConnectivitySnapshot>? _connectivitySub;
  StreamSubscription<SyncCounts>? _countsSub;

  ConnectivitySnapshot? _snapshot;
  SyncCounts _counts = SyncCounts.empty;
  SyncRunResult? _lastResult;
  bool _syncing = false;
  bool _started = false;
  bool _signedIn = false;
  bool _disposed = false;
  bool _rerun = false;
  DateTime? _lastSyncAt;
  DateTime? _lastErrorAt;
  DateTime? _lastAutoAttemptAt;
  String? _lastError;
  String? _lastSummary;

  ConnectivitySnapshot? get connectivity => _snapshot;
  SyncCounts get counts => _counts;
  SyncRunResult? get lastResult => _lastResult;
  bool get syncing => _syncing;
  bool get started => _started;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  DateTime? get lastErrorAt => _lastErrorAt;
  String? get lastSummary => _lastSummary;
  bool get isOnline => _snapshot?.isOnline ?? false;
  bool get isWifi => _snapshot?.isWifi ?? false;
  bool get isMobile => _snapshot?.isMobile ?? false;

  /// True when the internet is reachable but the AgriConnect service is not.
  bool get snapshotIsBackendDown => _snapshot?.status == InternetStatus.backendUnavailable;

  SyncBadgeState get badgeState {
    if (_syncing) return SyncBadgeState.syncing;
    if (_snapshot == null || !_snapshot!.isOnline) return SyncBadgeState.offline;
    if (_counts.failed > 0 || _lastError != null) return SyncBadgeState.syncFailed;
    if (_counts.pendingTotal > 0) return SyncBadgeState.pending;
    return SyncBadgeState.online;
  }

  String get badgeDetail {
    if (_syncing) return 'Syncing your records with AgriConnect…';
    final snap = _snapshot;
    if (snap == null) return 'Checking connection…';
    if (!snap.isOnline) {
      return snap.detail ??
          (snap.status == InternetStatus.backendUnavailable
              ? 'Internet is available, but AgriConnect services cannot be reached.'
              : 'No internet connection. Your records are saved on this device.');
    }
    switch (badgeState) {
      case SyncBadgeState.syncFailed:
        return _lastError ?? 'Some changes could not be synced. Open Sync status to retry.';
      case SyncBadgeState.pending:
        return '${_counts.pendingTotal} change${_counts.pendingTotal == 1 ? '' : 's'} waiting to sync.';
      case SyncBadgeState.online:
        if (snap.isWifi) return 'Connected via Wi-Fi.';
        if (snap.isMobile) return 'Connected via mobile data.';
        return 'Connected.';
      default:
        return '';
    }
  }

  void setSignedIn(bool value) {
    if (_signedIn == value) return;
    _signedIn = value;
    if (!value) {
      _lastSyncAt = null;
      _lastError = null;
      _lastErrorAt = null;
      _lastSummary = null;
      _lastResult = null;
      _lastAutoAttemptAt = null;
      _counts = SyncCounts.empty;
      _rerun = false;
      _notify();
      return;
    }
    _lastError = null;
    _lastErrorAt = null;
    _lastAutoAttemptAt = null;
    _rerun = false;
    unawaited(_loadPersisted());
  }

  Future<void> _loadPersisted() async {
    try {
      final lastSync = await settings.getDateTime(SettingKeys.lastSyncAt);
      final summary = await settings.get(SettingKeys.lastSyncSummary);
      final error = await settings.get(SettingKeys.lastSyncError);
      final errorAt = await settings.getDateTime(SettingKeys.lastSyncErrorAt);
      if (!_signedIn || _disposed) return;
      _lastSyncAt = lastSync;
      _lastSummary = summary;
      _lastError = error;
      _lastErrorAt = errorAt;
      _notify();
      if (isOnline) unawaited(_autoSyncIfDue());
    } catch (_) {}
  }

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    _countsSub = countsRepository.watch().listen((counts) {
      if (_disposed) return;
      _counts = counts;
      _notify();
      _onCountsChanged();
    });
    _connectivitySub = connectivityService.stream.listen(_onConnectivity);
    await connectivityService.start();
  }

  void _onConnectivity(ConnectivitySnapshot snapshot) {
    if (_disposed) return;
    final previous = _snapshot;
    _snapshot = snapshot;
    _notify();
    if (!_signedIn || !snapshot.isOnline) return;
    final cameOnline = previous == null || !previous.isOnline;
    unawaited(_autoSyncIfDue(forceDue: cameOnline));
  }

  void _onCountsChanged() {
    if (!_signedIn || _disposed) return;
    if (_counts.pendingTotal > 0 && isOnline && !_syncing) {
      unawaited(_autoSyncIfDue());
    }
  }

  Future<void> _autoSyncIfDue({bool forceDue = false}) async {
    if (!_signedIn || _disposed) return;
    if (_syncing) {
      _rerun = true;
      return;
    }
    final snapshot = _snapshot;
    if (snapshot == null || !snapshot.isOnline) return;
    final now = nowUtc();
    if (!forceDue && _lastAutoAttemptAt != null) {
      final since = now.difference(_lastAutoAttemptAt!);
      // After a failed cycle, wait briefly before automatic retries; a fresh
      // reconnect or a manual Sync Now bypasses this.
      if (_lastError != null && since < const Duration(seconds: 45)) return;
      if (since < const Duration(seconds: 8)) return;
    }
    final lowData = await settings.lowDataMode;
    final policy = await settings.syncPolicy;
    if (!shouldAutoSync(policy: policy, onWifi: snapshot.isWifi, onMobile: snapshot.isMobile)) {
      return;
    }
    final workPending = _counts.pendingTotal > 0;
    final interval = lowData ? const Duration(minutes: 15) : const Duration(minutes: 2);
    final recentlySynced = _lastSyncAt != null && now.difference(_lastSyncAt!) < interval;
    if (!forceDue && !workPending && recentlySynced) return;
    _lastAutoAttemptAt = now;
    await _execute(snapshot, manual: false, forceUploads: false);
    if (_rerun && _signedIn && !_disposed) {
      _rerun = false;
      unawaited(_autoSyncIfDue());
    }
  }

  /// Manual "Sync Now": always re-verifies real connectivity first.
  /// [forceUploads] allows a Low Data Mode farmer on mobile data to explicitly
  /// confirm queued photo backups and cloud analyses for this cycle.
  Future<SyncRunResult> syncNow({bool forceUploads = false}) async {
    if (!_signedIn) {
      return const SyncRunResult(completed: false, error: 'Sign in to sync your records.');
    }
    if (_syncing) {
      return const SyncRunResult(completed: false, skipped: true, error: 'A sync is already running.');
    }
    ConnectivitySnapshot snapshot;
    try {
      snapshot = await connectivityService.checkNow();
    } catch (_) {
      snapshot = ConnectivitySnapshot(
        status: InternetStatus.offline,
        transport: ConnectionTransport.none,
        checkedAt: nowUtc(),
        detail: 'Could not verify the connection.',
      );
    }
    if (_disposed) {
      return const SyncRunResult(completed: false, skipped: true);
    }
    _snapshot = snapshot;
    _notify();
    if (!snapshot.isOnline) {
      final message = snapshot.status == InternetStatus.backendUnavailable
          ? 'Internet is available, but AgriConnect services cannot be reached. Your work is still saved on this device.'
          : 'You are offline. Your work is saved on this device and will sync when you are online.';
      _lastError = message;
      _lastErrorAt = nowUtc();
      // Persist the failure so the badge still shows "Sync failed" if the app
      // is restarted or reconnects before the next successful sync.
      try {
        await settings.set(SettingKeys.lastSyncError, message);
        await settings.setDateTime(SettingKeys.lastSyncErrorAt, _lastErrorAt);
      } catch (_) {}
      _notify();
      return SyncRunResult(completed: false, error: message);
    }
    return _execute(snapshot, manual: true, forceUploads: forceUploads);
  }

  Future<SyncRunResult> _execute(
    ConnectivitySnapshot snapshot, {
    required bool manual,
    required bool forceUploads,
  }) async {
    if (_syncing) {
      return const SyncRunResult(completed: false, skipped: true, error: 'A sync is already running.');
    }
    _syncing = true;
    _notify();
    SyncRunResult result;
    try {
      result = await engine.run(
        connectivity: snapshot,
        manual: manual,
        forceUploads: forceUploads,
      );
    } catch (e) {
      result = const SyncRunResult(
        completed: false,
        error: 'Sync could not be completed. Your changes are still saved on this device.',
      );
    }
    _syncing = false;
    if (_disposed) return result;
    _lastResult = result;
    if (!result.skipped && _signedIn) {
      if (result.completed) {
        final now = nowUtc();
        _lastSyncAt = now;
        _lastSummary = _summaryFor(result);
        _lastError = null;
        _lastErrorAt = null;
        _rerun = false;
        try {
          await settings.setDateTime(SettingKeys.lastSyncAt, now);
          await settings.set(SettingKeys.lastSyncSummary, _lastSummary);
          await settings.set(SettingKeys.lastSyncError, null);
          await settings.setDateTime(SettingKeys.lastSyncErrorAt, null);
        } catch (_) {}
      } else {
        _lastError = result.error ?? 'Sync failed. Your work is still saved on this device.';
        _lastErrorAt = nowUtc();
        try {
          await settings.set(SettingKeys.lastSyncError, _lastError);
          await settings.setDateTime(SettingKeys.lastSyncErrorAt, _lastErrorAt);
        } catch (_) {}
      }
    }
    _notify();
    return result;
  }

  static String _summaryFor(SyncRunResult r) {
    final parts = <String>[];
    if (r.pushed > 0) parts.add('${r.pushed} sent');
    if (r.pulled > 0) parts.add('${r.pulled} received');
    if (r.uploadedImages > 0) parts.add('${r.uploadedImages} photo${r.uploadedImages == 1 ? '' : 's'} backed up');
    if (r.analyzedCloud > 0) parts.add('${r.analyzedCloud} cloud scan${r.analyzedCloud == 1 ? '' : 's'}');
    if (r.assistantSent > 0) parts.add('${r.assistantSent} answer${r.assistantSent == 1 ? '' : 's'} received');
    if (r.notificationsAdded > 0) parts.add('${r.notificationsAdded} new alert${r.notificationsAdded == 1 ? '' : 's'}');
    if (r.conflicts > 0) parts.add('${r.conflicts} conflict${r.conflicts == 1 ? '' : 's'}');
    if (r.failedOperations > 0) parts.add('${r.failedOperations} rejected');
    return parts.isEmpty ? 'Everything is up to date' : parts.join(' · ');
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _connectivitySub?.cancel();
    _countsSub?.cancel();
    super.dispose();
  }
}
