import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class AuthTokens {
  const AuthTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.accessExpiresAt,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime accessExpiresAt;
}

/// Credentials are kept in the platform keystore (Keychain / Android Keystore)
/// and mirrored in memory only for the lifetime of the process.
abstract class TokenStore {
  Future<AuthTokens?> read();
  Future<void> write(AuthTokens tokens);
  Future<void> clear();
}

class SecureTokenStore implements TokenStore {
  SecureTokenStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const _accessKey = 'agriconnect_access_token';
  static const _refreshKey = 'agriconnect_refresh_token';
  static const _expiryKey = 'agriconnect_access_expiry';

  final FlutterSecureStorage _storage;
  AuthTokens? _cache;
  bool _loaded = false;

  @override
  Future<AuthTokens?> read() async {
    if (_loaded) return _cache;
    final access = await _storage.read(key: _accessKey);
    final refresh = await _storage.read(key: _refreshKey);
    final expiryRaw = await _storage.read(key: _expiryKey);
    final expiryMs = int.tryParse(expiryRaw ?? '');
    _loaded = true;
    if (access == null || refresh == null || expiryMs == null) {
      _cache = null;
      return null;
    }
    _cache = AuthTokens(
      accessToken: access,
      refreshToken: refresh,
      accessExpiresAt: DateTime.fromMillisecondsSinceEpoch(expiryMs, isUtc: true),
    );
    return _cache;
  }

  @override
  Future<void> write(AuthTokens tokens) async {
    await _storage.write(key: _accessKey, value: tokens.accessToken);
    await _storage.write(key: _refreshKey, value: tokens.refreshToken);
    await _storage.write(
      key: _expiryKey,
      value: tokens.accessExpiresAt.toUtc().millisecondsSinceEpoch.toString(),
    );
    _cache = tokens;
    _loaded = true;
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
    await _storage.delete(key: _expiryKey);
    _cache = null;
    _loaded = true;
  }
}

/// Test double. Never used by the running app.
class MemoryTokenStore implements TokenStore {
  AuthTokens? _tokens;

  @override
  Future<AuthTokens?> read() async => _tokens;

  @override
  Future<void> write(AuthTokens tokens) async => _tokens = tokens;

  @override
  Future<void> clear() async => _tokens = null;
}
