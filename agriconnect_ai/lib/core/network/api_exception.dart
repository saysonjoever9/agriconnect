class ApiException implements Exception {
  ApiException(
    this.message, {
    this.statusCode,
    this.retryable = false,
    this.isNetwork = false,
    this.isUnauthorized = false,
    this.isSessionExpired = false,
  });

  factory ApiException.network([String? message]) => ApiException(
        message ?? 'Cannot reach AgriConnect services. Check your internet connection.',
        isNetwork: true,
        retryable: true,
      );

  factory ApiException.unauthorized([String message = 'Please sign in to continue.']) =>
      ApiException(message, statusCode: 401, isUnauthorized: true);

  factory ApiException.sessionExpired() => ApiException(
        'Your session has expired. Sign in again when you have internet.',
        statusCode: 401,
        isUnauthorized: true,
        isSessionExpired: true,
      );

  final String message;
  final int? statusCode;
  final bool retryable;
  final bool isNetwork;
  final bool isUnauthorized;
  final bool isSessionExpired;

  @override
  String toString() => 'ApiException($statusCode): $message';
}
