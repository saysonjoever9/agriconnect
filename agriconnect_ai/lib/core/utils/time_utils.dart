DateTime nowUtc() => DateTime.now().toUtc();

/// Returns a timestamp strictly later than [previous] so rapid edits always
/// produce a newer revision even if the clock resolution is coarse.
DateTime bumpTimestamp(DateTime previous) {
  final now = nowUtc();
  final prev = previous.toUtc();
  return now.isAfter(prev) ? now : prev.add(const Duration(microseconds: 1));
}

String isoUtc(DateTime value) => value.toUtc().toIso8601String();

String? isoUtcOrNull(DateTime? value) => value == null ? null : isoUtc(value);

DateTime? parseUtc(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value.toUtc();
  final parsed = DateTime.tryParse(value.toString());
  return parsed?.toUtc();
}

DateTime parseUtcOr(dynamic value, DateTime fallback) => parseUtc(value) ?? fallback;

DateTime? parseDateOnly(dynamic value) {
  if (value == null || value.toString().isEmpty) return null;
  final raw = value.toString();
  final parsed = DateTime.tryParse(raw.length == 10 ? '${raw}T00:00:00Z' : raw);
  return parsed?.toUtc();
}

String dateOnly(DateTime value) {
  final u = value.toUtc();
  return '${u.year.toString().padLeft(4, '0')}-${u.month.toString().padLeft(2, '0')}-${u.day.toString().padLeft(2, '0')}';
}

String? dateOnlyOrNull(DateTime? value) => value == null ? null : dateOnly(value);

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
