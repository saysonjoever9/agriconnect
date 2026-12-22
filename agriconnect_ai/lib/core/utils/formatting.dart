import 'package:intl/intl.dart';

final DateFormat _dateTimeFormat = DateFormat('MMM d, y · h:mm a');
final DateFormat _dateFormat = DateFormat('MMM d, y');
final DateFormat _timeFormat = DateFormat('h:mm a');
final DateFormat _shortDateFormat = DateFormat('MMM d');

String formatDateTime(DateTime? value) {
  if (value == null) return '—';
  return _dateTimeFormat.format(value.toLocal());
}

String formatDate(DateTime? value) {
  if (value == null) return '—';
  return _dateFormat.format(value.toLocal());
}

String formatShortDate(DateTime? value) {
  if (value == null) return '—';
  return _shortDateFormat.format(value.toLocal());
}

String formatTime(DateTime? value) {
  if (value == null) return '—';
  return _timeFormat.format(value.toLocal());
}

String formatRelative(DateTime? value, {DateTime? now}) {
  if (value == null) return 'never';
  final current = (now ?? DateTime.now()).toUtc();
  final diff = current.difference(value.toUtc());
  if (diff.isNegative) return formatDateTime(value);
  if (diff.inSeconds < 45) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} hr ago';
  if (diff.inDays == 1) return 'yesterday';
  if (diff.inDays < 7) return '${diff.inDays} days ago';
  return formatDate(value);
}

String lastUpdatedLabel(DateTime? value) =>
    value == null ? 'Not updated yet' : 'Last updated ${formatDateTime(value)}';

String formatPrice(num value) => value.toStringAsFixed(2);

String dayLabel(String? date) {
  if (date == null || date.isEmpty) return '';
  final parsed = DateTime.tryParse(date);
  if (parsed == null) return date;
  return DateFormat('EEE, MMM d').format(parsed);
}

String friendlyCrop(String? crop) {
  if (crop == null || crop.isEmpty) return 'Crop';
  return crop
      .split(RegExp(r'[^A-Za-z0-9]+'))
      .where((part) => part.isNotEmpty)
      .map((word) => word[0].toUpperCase() + word.substring(1))
      .join(' ');
}
