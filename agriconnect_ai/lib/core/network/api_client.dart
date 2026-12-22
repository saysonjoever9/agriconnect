import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/auth/token_store.dart';
import 'api_exception.dart';

typedef _RequestBuilder = Future<http.BaseRequest> Function();

/// HTTP client for the AgriConnect REST API.
///
/// Responsibilities:
///  * attach bearer tokens and transparently refresh an expired access token;
///  * never discard tokens because of a temporary network failure;
///  * classify errors so the sync queue knows whether to retry;
///  * rebuild multipart/streamed requests safely for a single retry.
class ApiClient {
  ApiClient({
    required this.baseUrl,
    required TokenStore tokenStore,
    http.Client? httpClient,
    Duration? defaultTimeout,
  })  : _tokens = tokenStore,
        _http = httpClient ?? http.Client(),
        _defaultTimeout = defaultTimeout ?? const Duration(seconds: 20);

  final String baseUrl;
  final TokenStore _tokens;
  final http.Client _http;
  final Duration _defaultTimeout;

  final StreamController<void> _sessionExpired = StreamController<void>.broadcast();
  Future<bool>? _refreshInFlight;
  bool _disposed = false;

  Stream<void> get sessionExpired => _sessionExpired.stream;

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final normalizedBase = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    final uri = Uri.parse('$normalizedBase/api/v1$path');
    if (query == null || query.isEmpty) return uri;
    final params = <String, String>{};
    query.forEach((key, value) {
      if (value != null) params[key] = value.toString();
    });
    return uri.replace(queryParameters: params.isEmpty ? null : params);
  }

  Future<AuthTokens?> _ensureFreshAccessToken() async {
    final tokens = await _tokens.read();
    if (tokens == null) {
      throw ApiException.unauthorized();
    }
    final threshold = DateTime.now().toUtc().add(const Duration(seconds: 45));
    if (tokens.accessExpiresAt.isBefore(threshold)) {
      final refreshed = await _refreshTokens();
      if (!refreshed) throw ApiException.sessionExpired();
    }
    return _tokens.read();
  }

  Future<bool> _refreshTokens() {
    if (_refreshInFlight != null) return _refreshInFlight!;
    final future = _doRefresh();
    _refreshInFlight = future;
    future.whenComplete(() {
      if (identical(_refreshInFlight, future)) _refreshInFlight = null;
    }).ignore();
    return future;
  }

  Future<bool> _doRefresh() async {
    final tokens = await _tokens.read();
    if (tokens == null) return false;
    http.Response response;
    try {
      response = await _http
          .post(
            _uri('/auth/refresh'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': tokens.refreshToken}),
          )
          .timeout(const Duration(seconds: 15));
    } on IOException {
      throw ApiException.network();
    } on TimeoutException {
      throw ApiException.network('The server took too long to respond.');
    } on http.ClientException {
      throw ApiException.network();
    }
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      await _tokens.write(_tokensFromResponse(data));
      return true;
    }
    if (response.statusCode == 400 || response.statusCode == 401 || response.statusCode == 403) {
      await _tokens.clear();
      _emitSessionExpired();
      return false;
    }
    throw ApiException(
      'Could not refresh the session right now.',
      statusCode: response.statusCode,
      retryable: true,
    );
  }

  AuthTokens _tokensFromResponse(Map<String, dynamic> data) => AuthTokens(
        accessToken: data['access_token'] as String,
        refreshToken: data['refresh_token'] as String,
        accessExpiresAt: DateTime.now()
            .toUtc()
            .add(Duration(seconds: (data['expires_in'] as num?)?.toInt() ?? 1800)),
      );

  void _emitSessionExpired() {
    if (!_disposed) _sessionExpired.add(null);
  }

  Future<http.StreamedResponse> _sendWithAuth(
    _RequestBuilder build, {
    required bool auth,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? _defaultTimeout;

    Future<http.StreamedResponse> attempt() async {
      final request = await build();
      request.headers['Accept'] ??= 'application/json';
      if (auth) {
        final tokens = await _ensureFreshAccessToken();
        request.headers['Authorization'] = 'Bearer ${tokens!.accessToken}';
      }
      try {
        return await _http.send(request).timeout(effectiveTimeout);
      } on IOException {
        throw ApiException.network();
      } on TimeoutException {
        throw ApiException.network('The server took too long to respond.');
      } on http.ClientException {
        throw ApiException.network();
      }
    }

    var response = await attempt();
    if (!auth || response.statusCode != 401) return response;

    // Drain the first response, refresh once, and retry.
    await response.stream.drain<void>().catchError((_) {});
    final refreshed = await _refreshTokens();
    if (!refreshed) throw ApiException.sessionExpired();
    response = await attempt();
    if (response.statusCode == 401) {
      await response.stream.drain<void>().catchError((_) {});
      await _tokens.clear();
      _emitSessionExpired();
      throw ApiException.sessionExpired();
    }
    return response;
  }

  Future<String> _readBody(http.StreamedResponse response, Duration timeout) async {
    try {
      return await response.stream.bytesToString().timeout(timeout);
    } on TimeoutException {
      throw ApiException.network('The server took too long to respond.');
    } on IOException {
      throw ApiException.network();
    } on http.ClientException {
      throw ApiException.network();
    }
  }

  String _errorMessage(String body, int statusCode, String fallback) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) return detail;
        if (detail is List) {
          final parts = detail
              .whereType<Map>()
              .map((e) => (e['msg'] ?? '').toString())
              .where((e) => e.isNotEmpty)
              .toList();
          if (parts.isNotEmpty) return parts.join('\n');
        }
      }
    } catch (_) {
      // Fall through to the generic message.
    }
    if (statusCode >= 500) return 'The service is temporarily unavailable. Please try again.';
    return fallback;
  }

  Future<dynamic> _decode(
    http.StreamedResponse response, {
    required Duration timeout,
    required bool auth,
    String fallbackError = 'The request could not be completed.',
  }) async {
    final body = await _readBody(response, timeout);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (body.trim().isEmpty) return null;
      try {
        return jsonDecode(body);
      } on FormatException {
        throw ApiException('Unexpected response from the server.', retryable: true);
      }
    }
    final status = response.statusCode;
    final message = _errorMessage(body, status, fallbackError);
    if (status == 401) {
      throw ApiException.unauthorized(message);
    }
    throw ApiException(
      message,
      statusCode: status,
      retryable: status >= 500 || status == 408 || status == 429,
    );
  }

  Future<dynamic> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    Duration? timeout,
  }) async {
    final t = timeout ?? _defaultTimeout;
    final response = await _sendWithAuth(
      () async => http.Request('GET', _uri(path, query)),
      auth: auth,
      timeout: t,
    );
    return _decode(response, timeout: t, auth: auth);
  }

  Future<dynamic> postJson(
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    bool auth = true,
    Duration? timeout,
  }) =>
      _jsonWithBody('POST', path, body: body, query: query, auth: auth, timeout: timeout);

  Future<dynamic> patchJson(
    String path, {
    Object? body,
    bool auth = true,
    Duration? timeout,
  }) =>
      _jsonWithBody('PATCH', path, body: body, auth: auth, timeout: timeout);

  Future<dynamic> deleteJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    Duration? timeout,
  }) =>
      _jsonWithBody('DELETE', path, query: query, auth: auth, timeout: timeout);

  Future<dynamic> _jsonWithBody(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    bool auth = true,
    Duration? timeout,
  }) async {
    final t = timeout ?? _defaultTimeout;
    final uri = _uri(path, query);
    final encoded = body == null ? null : jsonEncode(body);
    final response = await _sendWithAuth(
      () async {
        final request = http.Request(method, uri);
        if (encoded != null) {
          request.headers['Content-Type'] = 'application/json';
          request.body = encoded;
        }
        return request;
      },
      auth: auth,
      timeout: t,
    );
    return _decode(response, timeout: t, auth: auth);
  }

  Future<dynamic> postMultipart(
    String path, {
    required Map<String, String> fields,
    required String fileField,
    required String filePath,
    String? filename,
    bool auth = true,
    Duration? timeout,
  }) async {
    final t = timeout ?? const Duration(seconds: 60);
    final name = filename ?? filePath.split(Platform.pathSeparator).last;
    final response = await _sendWithAuth(
      () async {
        final request = http.MultipartRequest('POST', _uri(path));
        request.fields.addAll(fields);
        request.files.add(await http.MultipartFile.fromPath(fileField, filePath, filename: name));
        return request;
      },
      auth: auth,
      timeout: t,
    );
    return _decode(response, timeout: t, auth: auth);
  }

  Future<void> downloadFile(
    String path,
    String destinationPath, {
    void Function(int received, int? total)? onProgress,
    Duration? timeout,
  }) async {
    final t = timeout ?? const Duration(minutes: 5);
    final response = await _sendWithAuth(
      () async => http.Request('GET', _uri(path)),
      auth: true,
      timeout: t,
    );
    if (response.statusCode != 200) {
      await _decode(response, timeout: t, auth: true, fallbackError: 'Download failed.');
      return;
    }
    final total = response.contentLength;
    final sink = File('$destinationPath.part').openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(const Duration(seconds: 45))) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      final part = File('$destinationPath.part');
      final target = File(destinationPath);
      if (await target.exists()) await target.delete();
      await part.rename(destinationPath);
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      final part = File('$destinationPath.part');
      if (await part.exists()) await part.delete();
      rethrow;
    }
  }

  /// Raw unauthenticated request used by connectivity checks and auth flows.
  Future<http.Response> getRaw(Uri uri, {Duration timeout = const Duration(seconds: 5)}) =>
      _http.get(uri).timeout(timeout);

  Future<bool> refreshNow() => _refreshTokens();

  AuthTokens tokensFromPair(Map<String, dynamic> data) => _tokensFromResponse(data);

  void dispose() {
    _disposed = true;
    _sessionExpired.close();
    _http.close();
  }
}
