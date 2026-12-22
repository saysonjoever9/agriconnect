import 'dart:math' as math;

import 'model_metadata.dart';

class UnsupportedCropException implements Exception {
  UnsupportedCropException(this.crop);
  final String crop;
  @override
  String toString() => '$crop is not supported by this model';
}

class ClassScore {
  const ClassScore({
    required this.index,
    required this.key,
    required this.crop,
    required this.diseaseName,
    required this.healthy,
    required this.confidence,
  });

  final int index;
  final String key;
  final String crop;
  final String diseaseName;
  final bool healthy;
  final double confidence;
}

class PredictionResult {
  const PredictionResult({
    required this.cropSelected,
    required this.cropPredicted,
    required this.diseaseKey,
    required this.diseaseName,
    required this.confidence,
    required this.uncertain,
    required this.top3,
    required this.modelVersion,
    required this.source,
    this.uncertainReason,
  });

  final String cropSelected;
  final String cropPredicted;
  final String diseaseKey;
  final String diseaseName;
  final double confidence;
  final bool uncertain;
  final String? uncertainReason;
  final List<ClassScore> top3;
  final String modelVersion;
  final String source;

  bool get predictedHealthy => top3.isNotEmpty ? top3.first.healthy : false;
}

/// Converts raw model output to probabilities.
///
/// Some exports already include softmax while others return logits. This
/// detects either case defensively, mirroring the server implementation.
List<double> probabilitiesFromRaw(List<double> raw) {
  var looksLikeProbabilities = true;
  var sum = 0.0;
  for (final v in raw) {
    if (v < -1e-6 || v > 1.0 + 1e-6) {
      looksLikeProbabilities = false;
      break;
    }
    sum += v;
  }
  if (looksLikeProbabilities && (sum - 1.0).abs() <= 0.08) {
    return raw.map((v) => v < 0 ? 0.0 : v).toList(growable: false);
  }
  final maxValue = raw.reduce(math.max);
  final exps = raw.map((v) => math.exp(v - maxValue)).toList(growable: false);
  final total = exps.fold<double>(0, (a, b) => a + b);
  if (total <= 0) return List<double>.filled(raw.length, 1 / raw.length);
  return exps.map((e) => e / total).toList(growable: false);
}

/// Pure decision layer around model scores.
///
/// It deliberately returns an "uncertain" result instead of forcing a
/// diagnosis when confidence is low, when the top two classes are close, or
/// when the leaf appears to belong to a different crop than the one selected.
PredictionResult predictionFromRawScores(
  List<double> raw, {
  required String cropSelected,
  required ModelMetadata metadata,
  String source = 'on_device',
  String? modelVersion,
}) {
  if (raw.isEmpty || raw.length != metadata.classes.length) {
    throw ArgumentError('Model output size does not match the label map');
  }
  final selected = metadata.normalizeCrop(cropSelected);
  if (selected == null) {
    throw UnsupportedCropException(cropSelected);
  }
  final probabilities = probabilitiesFromRaw(raw);
  final ranked = <ClassScore>[];
  for (final info in metadata.classes) {
    final idx = info.index;
    final p = idx >= 0 && idx < probabilities.length ? probabilities[idx] : 0.0;
    ranked.add(ClassScore(
      index: idx,
      key: info.key,
      crop: info.crop,
      diseaseName: info.diseaseName,
      healthy: info.healthy,
      confidence: p,
    ));
  }
  ranked.sort((a, b) => b.confidence.compareTo(a.confidence));
  final top = ranked.first;
  final second = ranked.length > 1 ? ranked[1] : null;
  final confidence = top.confidence;
  final margin = second == null ? confidence : confidence - second.confidence;

  String? reason;
  if (confidence < metadata.confidenceThreshold) {
    reason = 'The model is not confident enough to name a disease '
        '(confidence ${(confidence * 100).round()}%).';
  } else if (margin < metadata.marginThreshold) {
    reason = 'The top two matches are too close to call '
        '(margin ${(margin * 100).round()}%).';
  } else if (top.crop != selected) {
    reason = 'The leaf looks like ${top.crop}, not the selected crop $selected.';
  }
  final uncertain = reason != null;

  return PredictionResult(
    cropSelected: selected,
    cropPredicted: top.crop,
    diseaseKey: uncertain ? 'uncertain' : top.key,
    diseaseName: uncertain ? 'Uncertain result' : top.diseaseName,
    confidence: confidence,
    uncertain: uncertain,
    uncertainReason: reason,
    top3: ranked.take(3).toList(growable: false),
    modelVersion: modelVersion ?? metadata.version,
    source: source,
  );
}
