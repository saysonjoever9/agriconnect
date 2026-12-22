/// Form validation helpers shared by screens and unit tests.
final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

String? validateEmail(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return 'Enter your email address.';
  if (!_emailPattern.hasMatch(text) || text.length > 254) {
    return 'Enter a valid email address, like name@example.com.';
  }
  return null;
}

String? validateLoginPassword(String? value) {
  if (value == null || value.isEmpty) return 'Enter your password.';
  if (value.length > 72) return 'Password must be 72 characters or fewer.';
  return null;
}

String? validateNewPassword(String? value) {
  if (value == null || value.isEmpty) return 'Enter a password.';
  if (value.length < 8) return 'Use at least 8 characters.';
  if (value.length > 72) return 'Password must be 72 characters or fewer.';
  return null;
}

String? validateFullName(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return 'Enter your full name.';
  if (text.length < 2) return 'Name must be at least 2 characters.';
  if (text.length > 100) return 'Name must be 100 characters or fewer.';
  return null;
}

String? validateRequired(String? value, {String label = 'This field', int maxLength = 160}) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return '$label is required.';
  if (text.length > maxLength) return '$label must be $maxLength characters or fewer.';
  return null;
}

String? validateOptionalMaxLength(String? value, {required String label, int maxLength = 5000}) {
  if (value != null && value.trim().length > maxLength) {
    return '$label must be $maxLength characters or fewer.';
  }
  return null;
}

String? validateOptionalNumber(
  String? value, {
  required String label,
  double? min,
  double? max,
  bool allowZero = true,
}) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return null;
  final parsed = double.tryParse(text);
  if (parsed == null || parsed.isNaN || parsed.isInfinite) return 'Enter a number for $label.';
  if (!allowZero && parsed == 0) return '$label must be greater than zero.';
  if (min != null && parsed < min) return '$label must be at least $min.';
  if (max != null && parsed > max) return '$label must be at most $max.';
  return null;
}

double? parseOptionalDouble(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return null;
  return double.tryParse(text);
}

String? validateAssistantMessage(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return 'Type a question first.';
  if (text.length < 2) return 'Please write at least 2 characters.';
  if (text.length > 2000) return 'Keep your question under 2000 characters.';
  return null;
}
