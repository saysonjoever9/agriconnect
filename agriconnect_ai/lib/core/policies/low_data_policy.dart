/// Data-saving policies shared by sync, media, and refresh logic.
///
/// Low Data Mode is a user-facing switch. It never blocks manual actions the
/// farmer explicitly confirms, but it: reduces batch sizes, stretches cache
/// lifetimes, compresses photos harder, and defers automatic large uploads
/// (photos, cloud analysis, model downloads) until Wi-Fi.
class LowDataPolicy {
  const LowDataPolicy._();

  static const int pullLimitLowData = 50;
  static const int pullLimitNormal = 200;
  static const int pushBatchLowData = 25;
  static const int pushBatchNormal = 100;
  static const int autoCloudAnalysisPerSyncLowData = 0; // deferred to Wi-Fi
  static const int autoCloudAnalysisPerSyncNormal = 5;
  static const int autoImageUploadPerSyncLowData = 0; // deferred to Wi-Fi
  static const int autoImageUploadPerSyncNormal = 5;
  static const int assistantHistoryLowData = 2;
  static const int assistantHistoryNormal = 6;

  static const int imageMaxDimensionLowData = 800;
  static const int imageMaxDimensionNormal = 1280;
  static const int imageQualityLowData = 62;
  static const int imageQualityNormal = 82;
  static const int minAnalysisDimensionLowData = 640;
  static const int minAnalysisDimensionNormal = 960;

  static int pullLimit(bool lowData) => lowData ? pullLimitLowData : pullLimitNormal;
  static int pushBatchSize(bool lowData) => lowData ? pushBatchLowData : pushBatchNormal;
  static int assistantHistoryLimit(bool lowData) =>
      lowData ? assistantHistoryLowData : assistantHistoryNormal;
  static int imageMaxDimension(bool lowData) =>
      lowData ? imageMaxDimensionLowData : imageMaxDimensionNormal;
  static int imageQuality(bool lowData) => lowData ? imageQualityLowData : imageQualityNormal;

  /// Client-side freshness window. The backend caches Open-Meteo for 30 min;
  /// in Low Data Mode the app waits longer before asking again.
  static Duration weatherMaxAge(bool lowData) =>
      lowData ? const Duration(hours: 3) : const Duration(minutes: 20);

  static Duration marketMaxAge(bool lowData) =>
      lowData ? const Duration(hours: 24) : const Duration(hours: 3);

  static Duration notificationsRefreshInterval(bool lowData) =>
      lowData ? const Duration(hours: 6) : const Duration(minutes: 5);

  static Duration guidesCatalogMaxAge(bool lowData) =>
      lowData ? const Duration(days: 14) : const Duration(days: 2);

  /// Automatic photo backup: allowed on any transport in normal mode, but in
  /// Low Data Mode only on Wi-Fi (large uploads are deferred).
  static bool allowAutomaticImageUpload({required bool lowData, required bool onWifi}) =>
      !lowData || onWifi;

  /// Automatic cloud leaf analysis uploads follow the same rule as photos.
  static bool allowAutomaticCloudAnalysis({required bool lowData, required bool onWifi}) =>
      !lowData || onWifi;

  static int autoImageUploadLimit(bool lowData, {required bool onWifi}) =>
      allowAutomaticImageUpload(lowData: lowData, onWifi: onWifi)
          ? (lowData ? 2 : autoImageUploadPerSyncNormal)
          : 0;

  static int autoCloudAnalysisLimit(bool lowData, {required bool onWifi}) =>
      allowAutomaticCloudAnalysis(lowData: lowData, onWifi: onWifi)
          ? (lowData ? 2 : autoCloudAnalysisPerSyncNormal)
          : 0;

  /// The ~11 MB model file is only downloaded after an explicit tap and, in
  /// Low Data Mode, only over Wi-Fi (or after explicit confirmation).
  static bool allowModelDownload({required bool lowData, required bool onWifi}) =>
      !lowData || onWifi;

  /// Text-first assistant requests on Low Data Mode omit history and farm
  /// context to keep the request small.
  static bool includeAssistantHistory(bool lowData) => !lowData;
}

/// Decides whether an automatic sync may run on the current transport.
/// Manual "Sync Now" is always allowed regardless of policy.
bool shouldAutoSync({required String policy, required bool onWifi, required bool onMobile}) {
  if (policy == 'manual') return false;
  if (policy == 'wifi_only') return onWifi;
  // Default policy: Wi-Fi and mobile data are both accepted.
  return onWifi || onMobile;
}
