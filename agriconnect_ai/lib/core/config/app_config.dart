/// App-wide build configuration.
class AppConfig {
  const AppConfig._();

  /// Base URL of the AgriConnect backend (without `/api/v1`).
  ///
  /// Defaults to the Android emulator host alias. Override at build/run time:
  ///   flutter run --dart-define=API_BASE_URL=https://api.example.org
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000',
  );

  static const String appName = 'AgriConnect AI';
  static const String backgroundSyncTask = 'agriconnectSync';
  static const String periodicSyncUniqueName = 'agriconnect-periodic-sync';
}
