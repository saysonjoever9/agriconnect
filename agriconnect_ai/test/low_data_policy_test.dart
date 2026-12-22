import 'package:agriconnect_ai/core/policies/low_data_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LowDataPolicy limits', () {
    test('reduces batches, history, and pull pages in Low Data Mode', () {
      expect(LowDataPolicy.pullLimit(true), lessThan(LowDataPolicy.pullLimit(false)));
      expect(LowDataPolicy.pushBatchSize(true), lessThan(LowDataPolicy.pushBatchSize(false)));
      expect(LowDataPolicy.assistantHistoryLimit(true), lessThan(LowDataPolicy.assistantHistoryLimit(false)));
      expect(LowDataPolicy.imageMaxDimension(true), 800);
      expect(LowDataPolicy.imageMaxDimension(false), 1280);
      expect(LowDataPolicy.imageQuality(true), lessThan(LowDataPolicy.imageQuality(false)));
      expect(LowDataPolicy.pullLimit(true), 50);
      expect(LowDataPolicy.pullLimit(false), 200);
      expect(LowDataPolicy.pushBatchSize(true), 25);
      expect(LowDataPolicy.pushBatchSize(false), 100);
    });

    test('stretches cache lifetimes in Low Data Mode', () {
      expect(LowDataPolicy.weatherMaxAge(true), greaterThan(LowDataPolicy.weatherMaxAge(false)));
      expect(LowDataPolicy.marketMaxAge(true), greaterThan(LowDataPolicy.marketMaxAge(false)));
      expect(LowDataPolicy.notificationsRefreshInterval(true),
          greaterThan(LowDataPolicy.notificationsRefreshInterval(false)));
      expect(LowDataPolicy.guidesCatalogMaxAge(true), greaterThan(LowDataPolicy.guidesCatalogMaxAge(false)));
    });

    test('defers automatic large uploads on mobile data in Low Data Mode', () {
      expect(LowDataPolicy.allowAutomaticImageUpload(lowData: true, onWifi: false), isFalse);
      expect(LowDataPolicy.allowAutomaticImageUpload(lowData: true, onWifi: true), isTrue);
      expect(LowDataPolicy.allowAutomaticImageUpload(lowData: false, onWifi: false), isTrue);

      expect(LowDataPolicy.autoImageUploadLimit(true, onWifi: false), 0);
      expect(LowDataPolicy.autoImageUploadLimit(true, onWifi: true), 2);
      expect(LowDataPolicy.autoImageUploadLimit(false, onWifi: false), 5);

      expect(LowDataPolicy.allowAutomaticCloudAnalysis(lowData: true, onWifi: false), isFalse);
      expect(LowDataPolicy.allowAutomaticCloudAnalysis(lowData: true, onWifi: true), isTrue);
      expect(LowDataPolicy.autoCloudAnalysisLimit(true, onWifi: false), 0);
      expect(LowDataPolicy.autoCloudAnalysisLimit(true, onWifi: true), 2);
      expect(LowDataPolicy.autoCloudAnalysisLimit(false, onWifi: false), 5);
    });

    test('never downloads the model automatically in Low Data Mode on mobile', () {
      expect(LowDataPolicy.allowModelDownload(lowData: true, onWifi: false), isFalse);
      expect(LowDataPolicy.allowModelDownload(lowData: true, onWifi: true), isTrue);
      expect(LowDataPolicy.allowModelDownload(lowData: false, onWifi: false), isTrue);
    });

    test('assistant requests are text-first in Low Data Mode', () {
      expect(LowDataPolicy.includeAssistantHistory(false), isTrue);
      expect(LowDataPolicy.includeAssistantHistory(true), isFalse);
    });
  });

  group('shouldAutoSync', () {
    test('manual policy never auto-syncs', () {
      expect(shouldAutoSync(policy: 'manual', onWifi: true, onMobile: true), isFalse);
      expect(shouldAutoSync(policy: 'manual', onWifi: true, onMobile: false), isFalse);
    });

    test('wifi_only syncs on Wi-Fi and blocks mobile data', () {
      expect(shouldAutoSync(policy: 'wifi_only', onWifi: true, onMobile: false), isTrue);
      expect(shouldAutoSync(policy: 'wifi_only', onWifi: true, onMobile: true), isTrue);
      expect(shouldAutoSync(policy: 'wifi_only', onWifi: false, onMobile: true), isFalse);
      expect(shouldAutoSync(policy: 'wifi_only', onWifi: false, onMobile: false), isFalse);
    });

    test('default policy accepts both Wi-Fi and mobile data', () {
      expect(shouldAutoSync(policy: 'wifi_and_mobile', onWifi: true, onMobile: false), isTrue);
      expect(shouldAutoSync(policy: 'wifi_and_mobile', onWifi: false, onMobile: true), isTrue);
      expect(shouldAutoSync(policy: 'wifi_and_mobile', onWifi: false, onMobile: false), isFalse);
    });
  });
}
