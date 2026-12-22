import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/auth/token_store.dart';
import '../../core/models/app_user.dart';
import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/notifications/local_notifier.dart';
import '../../core/storage/local_image_store.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';
import '../local/wipe_local_data.dart';
import '../repositories/content_repository.dart';
import '../repositories/settings_repository.dart';

enum AuthStatus { initializing, signedOut, signedIn }

/// Owns the signed-in session and account-level lifecycle.
///
/// Logout and session expiry clear tokens and wipe every user-specific local
/// row, cached photo/model file, and scheduled notification before returning
/// to the sign-in screen.
class AuthController extends ChangeNotifier {
  AuthController({
    required this.db,
    required this.settings,
    required this.tokens,
    required this.api,
    required this.images,
    required this.content,
    required this.notifier,
  }) {
    _sessionSub = api.sessionExpired.listen((_) {
      handleSessionExpired();
    });
  }

  final AppDatabase db;
  final SettingsRepository settings;
  final TokenStore tokens;
  final ApiClient api;
  final LocalImageStore images;
  final ContentRepository content;
  final LocalNotifier notifier;

  StreamSubscription<void>? _sessionSub;
  AuthStatus _status = AuthStatus.initializing;
  AppUser? _user;
  bool _busy = false;
  String? _error;
  bool _handlingExpiry = false;

  AuthStatus get status => _status;
  AppUser? get user => _user;
  bool get busy => _busy;
  String? get error => _error;
  bool get isSignedIn => _status == AuthStatus.signedIn;

  Future<void> initialize() async {
    await settings.ensureDefaults();
    await content.seedBundledContent();
    try {
      final storedTokens = await tokens.read();
      final user = await settings.getUser();
      if (storedTokens != null && user != null) {
        _user = user;
        _status = AuthStatus.signedIn;
      } else {
        // Inconsistent half-session: clear tokens but keep local data only if
        // a user profile exists. Otherwise start clean.
        await tokens.clear();
        _status = AuthStatus.signedOut;
      }
    } catch (e) {
      debugPrint('Session restore failed: $e');
      _status = AuthStatus.signedOut;
    }
    notifyListeners();
  }

  Future<bool> login({required String email, required String password}) =>
      _authenticate(() => api.postJson(
            '/auth/login',
            body: {'email': email.trim().toLowerCase(), 'password': password},
            auth: false,
          ));

  Future<bool> register({
    required String fullName,
    required String email,
    required String password,
    String? region,
  }) =>
      _authenticate(() => api.postJson(
            '/auth/register',
            body: {
              'full_name': fullName.trim(),
              'email': email.trim().toLowerCase(),
              'password': password,
              if (region != null && region.trim().isNotEmpty) 'region': region.trim(),
            },
            auth: false,
          ));

  Future<bool> _authenticate(Future<dynamic> Function() request) async {
    if (_busy) return false;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      final data = await request() as Map<String, dynamic>;
      final access = data['access_token'] as String;
      final refresh = data['refresh_token'] as String;
      final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 1800;
      final userJson = (data['user'] as Map).cast<String, dynamic>();
      final user = AppUser.fromJson(userJson);
      await tokens.write(AuthTokens(
        accessToken: access,
        refreshToken: refresh,
        accessExpiresAt: nowUtc().add(Duration(seconds: expiresIn)),
      ));
      await settings.setUser(user);
      _user = user;
      _status = AuthStatus.signedIn;
      _busy = false;
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Sign in failed. Please check your details and try again.';
    }
    _busy = false;
    notifyListeners();
    return false;
  }

  Future<void> logout() async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      final current = await tokens.read();
      if (current != null) {
        // Best effort: revoke the refresh token server-side. A network failure
        // must never prevent signing out on this device.
        try {
          await api.postJson(
            '/auth/logout',
            body: {'refresh_token': current.refreshToken},
            auth: false,
            timeout: const Duration(seconds: 8),
          );
        } catch (_) {}
      }
    } finally {
      await _clearLocalSession();
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> handleSessionExpired() async {
    if (_handlingExpiry || _status != AuthStatus.signedIn) return;
    _handlingExpiry = true;
    try {
      await _clearLocalSession();
      _error = 'Your session expired. Sign in again to sync your records.';
    } finally {
      _handlingExpiry = false;
      notifyListeners();
    }
  }

  Future<void> _clearLocalSession() async {
    try {
      await tokens.clear();
    } catch (_) {}
    try {
      await notifier.cancelAll();
    } catch (_) {}
    try {
      await wipeLocalDatabase(db);
    } catch (_) {
      // The credentials and local files below are still cleared even if a row
      // could not be removed here.
    }
    try {
      await images.wipeAll();
    } catch (_) {}
    await settings.ensureDefaults();
    await content.seedBundledContent();
    _user = null;
    _status = AuthStatus.signedOut;
  }

  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _sessionSub?.cancel();
    super.dispose();
  }
}
