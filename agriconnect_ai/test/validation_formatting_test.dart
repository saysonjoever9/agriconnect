import 'package:agriconnect_ai/core/utils/formatting.dart';
import 'package:agriconnect_ai/core/utils/time_utils.dart';
import 'package:agriconnect_ai/core/validation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validation', () {
    test('email', () {
      expect(validateEmail(null), isNotNull);
      expect(validateEmail('   '), isNotNull);
      expect(validateEmail('not-an-email'), isNotNull);
      expect(validateEmail('farmer@example'), isNotNull);
      expect(validateEmail('farmer@example.com'), isNull);
      expect(validateEmail('  farmer@example.com  '), isNull);
      expect(validateEmail('${'a' * 250}@example.com'), isNotNull);
    });

    test('passwords', () {
      expect(validateLoginPassword(''), isNotNull);
      expect(validateLoginPassword('short'), isNull);
      expect(validateLoginPassword('x' * 73), isNotNull);
      expect(validateNewPassword(''), isNotNull);
      expect(validateNewPassword('1234567'), isNotNull);
      expect(validateNewPassword('12345678'), isNull);
      expect(validateNewPassword('x' * 73), isNotNull);
    });

    test('full name', () {
      expect(validateFullName(''), isNotNull);
      expect(validateFullName('A'), isNotNull);
      expect(validateFullName('Maria Santos'), isNull);
      expect(validateFullName('x' * 101), isNotNull);
    });

    test('required and optional max length', () {
      expect(validateRequired('', label: 'Farm name'), 'Farm name is required.');
      expect(validateRequired('   ', label: 'Farm name'), isNotNull);
      expect(validateRequired('My Farm', label: 'Farm name'), isNull);
      expect(validateRequired('x' * 161, label: 'Farm name'), contains('160'));
      expect(validateOptionalMaxLength('ok', label: 'Notes'), isNull);
      expect(validateOptionalMaxLength('x' * 5001, label: 'Notes'), contains('5000'));
    });

    test('optional numbers', () {
      expect(validateOptionalNumber('', label: 'Size'), isNull);
      expect(validateOptionalNumber('abc', label: 'Size'), contains('number'));
      expect(validateOptionalNumber('NaN', label: 'Size'), contains('number'));
      expect(validateOptionalNumber('0', label: 'Size', allowZero: false), contains('greater than zero'));
      expect(validateOptionalNumber('-1', label: 'Size', min: 0), contains('at least'));
      expect(validateOptionalNumber('101', label: 'Size', max: 100), contains('at most'));
      expect(validateOptionalNumber('2.5', label: 'Size', min: 0, max: 100), isNull);
      expect(parseOptionalDouble(' 2.5 '), 2.5);
      expect(parseOptionalDouble(''), isNull);
      expect(parseOptionalDouble('oops'), isNull);
    });

    test('assistant message', () {
      expect(validateAssistantMessage(''), isNotNull);
      expect(validateAssistantMessage('a'), isNotNull);
      expect(validateAssistantMessage('ok'), isNull);
      expect(validateAssistantMessage('x' * 2001), isNotNull);
      expect(validateAssistantMessage('x' * 2000), isNull);
    });
  });

  group('time utils', () {
    test('bumpTimestamp always moves forward', () {
      final future = DateTime.utc(2999, 1, 1);
      final bumped = bumpTimestamp(future);
      expect(bumped.isAfter(future), isTrue);
      expect(bumped.difference(future), const Duration(microseconds: 1));

      final past = DateTime.utc(2000, 1, 1);
      final now = bumpTimestamp(past);
      expect(now.isAfter(DateTime.utc(2020, 1, 1)), isTrue);
    });

    test('parseUtc, isoUtc and dateOnly normalize to UTC', () {
      final parsed = parseUtc('2026-03-01T10:00:00+08:00');
      expect(parsed, DateTime.utc(2026, 3, 1, 2, 0, 0));
      expect(parsed!.isUtc, isTrue);
      expect(isoUtc(parsed), '2026-03-01T02:00:00.000Z');
      expect(dateOnly(DateTime.utc(2026, 3, 1, 23, 30)), '2026-03-01');
      expect(dateOnlyOrNull(null), isNull);
      expect(parseDateOnly('2026-03-01'), DateTime.utc(2026, 3, 1));
      expect(parseDateOnly(''), isNull);
      expect(parseUtc('garbage'), isNull);
    });

    test('formatBytes', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1023), '1023 B');
      expect(formatBytes(2048), '2 KB');
      expect(formatBytes(11572700), '11.0 MB');
    });
  });

  group('formatting', () {
    test('formatRelative handles recent and old timestamps', () {
      final now = DateTime.utc(2026, 6, 10, 12, 0, 0);
      expect(formatRelative(null), 'never');
      expect(formatRelative(now.subtract(const Duration(seconds: 10)), now: now), 'just now');
      expect(formatRelative(now.subtract(const Duration(minutes: 20)), now: now), '20 min ago');
      expect(formatRelative(now.subtract(const Duration(hours: 5)), now: now), '5 hr ago');
      expect(formatRelative(now.subtract(const Duration(days: 1, hours: 1)), now: now), 'yesterday');
      expect(formatRelative(now.subtract(const Duration(days: 3)), now: now), '3 days ago');
      // Older than a week falls back to an absolute date.
      final older = formatRelative(DateTime.utc(2026, 1, 2), now: now);
      expect(older, contains('2026'));
    });

    test('lastUpdatedLabel is explicit about missing data', () {
      expect(lastUpdatedLabel(null), 'Not updated yet');
      expect(lastUpdatedLabel(DateTime.utc(2026, 1, 2, 3, 4)), startsWith('Last updated '));
    });

    test('formatPrice uses two decimals', () {
      expect(formatPrice(42), '42.00');
      expect(formatPrice(42.5), '42.50');
      expect(formatPrice(42.556), '42.56');
    });

    test('friendlyCrop title-cases crop names', () {
      expect(friendlyCrop(null), 'Crop');
      expect(friendlyCrop(''), 'Crop');
      expect(friendlyCrop('tomato'), 'Tomato');
      expect(friendlyCrop('Corn (maize)'), 'Corn Maize');
      expect(friendlyCrop('bell pepper'), 'Bell Pepper');
    });
  });
}
