import 'package:agriconnect_ai/data/ai/prediction_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_support.dart';

void main() {
  group('probabilitiesFromRaw', () {
    test('keeps values that already look like probabilities', () {
      final result = probabilitiesFromRaw([0.1, 0.7, 0.2]);
      expect(result, [0.1, 0.7, 0.2]);
    });

    test('treats a probability vector that sums close to 1 as-is', () {
      final result = probabilitiesFromRaw([0.2, 0.25, 0.25, 0.25]); // sum 0.95
      expect(result, [0.2, 0.25, 0.25, 0.25]);
    });

    test('applies softmax to raw logits', () {
      final result = probabilitiesFromRaw([2.0, 1.0, 0.0]);
      expect(result.reduce((a, b) => a + b), closeTo(1.0, 1e-9));
      expect(result[0], greaterThan(result[1]));
      expect(result[1], greaterThan(result[2]));
      expect(result[0], closeTo(0.6652409558, 1e-6));
    });

    test('applies softmax when the sum is too far from 1 (e.g. 10 class logits)', () {
      // All values inside [0,1] but summing to 5.0 -> logits, not probabilities.
      final result = probabilitiesFromRaw([0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5]);
      expect(result.reduce((a, b) => a + b), closeTo(1.0, 1e-9));
      expect(result.every((v) => (v - 0.1).abs() < 1e-9), isTrue);
    });

    test('handles negative logits', () {
      final result = probabilitiesFromRaw([-3.0, -1.0, 0.0]);
      expect(result.reduce((a, b) => a + b), closeTo(1.0, 1e-9));
      expect(result.last, greaterThan(result.first));
      expect(result.every((v) => v >= 0), isTrue);
    });
  });

  group('bundled model metadata', () {
    final metadata = loadRealMetadata();

    test('matches the PlantVillage 38-class model with the documented thresholds', () {
      expect(metadata.id, 'plantvillage-38class');
      expect(metadata.classes, hasLength(38));
      expect(metadata.crops, hasLength(14));
      expect(metadata.inputSize, 224);
      expect(metadata.confidenceThreshold, 0.60);
      expect(metadata.marginThreshold, 0.15);
      expect(metadata.classes.map((c) => c.index).toSet(), hasLength(38));
      expect(metadata.classes.map((c) => c.key).toSet(), hasLength(38));
    });

    test('does not claim crops outside the PlantVillage label set', () {
      expect(metadata.normalizeCrop('Rice'), isNull);
      expect(metadata.normalizeCrop('Mango'), isNull);
      expect(metadata.normalizeCrop(''), isNull);
      expect(metadata.normalizeCrop(null), isNull);
    });

    test('normalizes common crop aliases', () {
      expect(metadata.normalizeCrop('corn'), 'Corn (maize)');
      expect(metadata.normalizeCrop('MAIZE'), 'Corn (maize)');
      expect(metadata.normalizeCrop('tomato'), 'Tomato');
      expect(metadata.normalizeCrop('  bell_pepper '), 'Bell pepper');
      expect(metadata.normalizeCrop('pepper'), 'Bell pepper');
      expect(metadata.normalizeCrop('cherry including sour'), 'Cherry');
      expect(metadata.normalizeCrop('sour cherry'), 'Cherry');
    });
  });

  group('predictionFromRawScores', () {
    final metadata = tinyMetadata();

    test('returns the disease when confidence and crop agree', () {
      final result = predictionFromRawScores(
        [0.05, 0.85, 0.06, 0.04],
        cropSelected: 'Tomato',
        metadata: metadata,
      );
      expect(result.uncertain, isFalse);
      expect(result.diseaseKey, 'tomato_blight');
      expect(result.diseaseName, 'Tomato late blight');
      expect(result.cropPredicted, 'Tomato');
      expect(result.cropSelected, 'Tomato');
      expect(result.uncertainReason, isNull);
      expect(result.top3.map((c) => c.key).toList(), ['tomato_blight', 'potato_blight', 'tomato_healthy']);
      expect(result.source, 'on_device');
      expect(result.modelVersion, 'tiny-1.0.0');
    });

    test('returns a healthy class as a valid non-uncertain result', () {
      final result = predictionFromRawScores(
        [0.9, 0.04, 0.03, 0.03],
        cropSelected: 'Tomato',
        metadata: metadata,
      );
      expect(result.uncertain, isFalse);
      expect(result.diseaseKey, 'tomato_healthy');
      expect(result.predictedHealthy, isTrue);
    });

    test('is uncertain when confidence is below 0.60', () {
      final result = predictionFromRawScores(
        [0.2, 0.36, 0.22, 0.22],
        cropSelected: 'Tomato',
        metadata: metadata,
      );
      expect(result.uncertain, isTrue);
      expect(result.diseaseKey, 'uncertain');
      expect(result.diseaseName, 'Uncertain result');
      expect(result.confidence, closeTo(0.36, 1e-9));
      expect(result.uncertainReason, contains('not confident enough'));
      // The top matches are still exposed for transparency.
      expect(result.top3.first.key, 'tomato_blight');
    });

    test('is uncertain when the top two classes are within the 0.15 margin', () {
      // Sum is 1.07, within the 0.08 tolerance, so these are treated as
      // probabilities: top=0.60 passes the confidence gate, margin=0.13 fails.
      final result = predictionFromRawScores(
        [0.60, 0.47, 0.0, 0.0],
        cropSelected: 'Tomato',
        metadata: metadata,
      );
      expect(result.confidence, closeTo(0.60, 1e-9));
      expect(result.uncertain, isTrue);
      expect(result.diseaseKey, 'uncertain');
      expect(result.uncertainReason, contains('too close to call'));
      // Index 0 is the healthy Tomato class; index 1 is Tomato late blight.
      expect(result.top3.first.key, 'tomato_healthy');
      expect(result.top3[1].key, 'tomato_blight');
    });

    test('is uncertain when the predicted crop differs from the selected crop', () {
      final result = predictionFromRawScores(
        [0.02, 0.05, 0.90, 0.03],
        cropSelected: 'Tomato',
        metadata: metadata,
      );
      expect(result.uncertain, isTrue);
      expect(result.cropPredicted, 'Potato');
      expect(result.cropSelected, 'Tomato');
      expect(result.diseaseKey, 'uncertain');
      expect(result.uncertainReason, contains('Potato'));
      expect(result.top3.first.key, 'potato_blight');
    });

    test('accepts crop aliases for the selected crop', () {
      final result = predictionFromRawScores(
        [0.02, 0.05, 0.90, 0.03],
        cropSelected: 'potato',
        metadata: metadata,
      );
      expect(result.uncertain, isFalse);
      expect(result.cropSelected, 'Potato');
      expect(result.diseaseKey, 'potato_blight');
    });

    test('throws for unsupported selected crops', () {
      expect(
        () => predictionFromRawScores(
          [0.25, 0.25, 0.25, 0.25],
          cropSelected: 'Rice',
          metadata: metadata,
        ),
        throwsA(isA<UnsupportedCropException>()),
      );
    });

    test('throws when the raw output size does not match the label map', () {
      expect(
        () => predictionFromRawScores([0.5, 0.5], cropSelected: 'Tomato', metadata: metadata),
        throwsArgumentError,
      );
      expect(
        () => predictionFromRawScores(const [], cropSelected: 'Tomato', metadata: metadata),
        throwsArgumentError,
      );
    });

    test('exposes a cloud source when requested', () {
      final result = predictionFromRawScores(
        [0.05, 0.85, 0.06, 0.04],
        cropSelected: 'Tomato',
        metadata: metadata,
        source: 'cloud',
        modelVersion: 'server-v2',
      );
      expect(result.source, 'cloud');
      expect(result.modelVersion, 'server-v2');
    });

    test('real metadata: a confident tomato prediction uses the production label map', () {
      final real = loadRealMetadata();
      final raw = List<double>.filled(real.classes.length, 0.001);
      // Pick a tomato class (index 0..3 are apple in PlantVillage; find any tomato class).
      final tomatoClass = real.classes.firstWhere((c) => c.crop == 'Tomato' && !c.healthy);
      raw[tomatoClass.index] = 0.95;
      final result = predictionFromRawScores(raw, cropSelected: 'Tomato', metadata: real);
      expect(result.uncertain, isFalse);
      expect(result.diseaseKey, tomatoClass.key);
      expect(result.cropPredicted, 'Tomato');
    });
  });
}
