import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

import 'model_metadata.dart';
import 'prediction_logic.dart';

class ModelInferenceException implements Exception {
  ModelInferenceException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class DiseaseClassifier {
  Future<PredictionResult> classify({
    required String modelPath,
    required String imagePath,
    required String cropSelected,
    required ModelMetadata metadata,
    String? modelVersion,
  });
}

/// On-device inference with the PlantVillage 38-class TFLite model.
///
/// Input: 224x224 float32 RGB scaled to [0, 1]. Output: 38 class scores in the
/// same order as `labels.txt` / `model_metadata.json`. All thresholding and
/// "uncertain" decisions happen in [predictionFromRawScores], mirroring the
/// backend exactly.
class TfliteDiseaseClassifier implements DiseaseClassifier {
  Interpreter? _interpreter;
  String? _loadedPath;

  Interpreter _interpreterFor(String modelPath) {
    if (_interpreter != null && _loadedPath == modelPath) return _interpreter!;
    _interpreter?.close();
    _interpreter = null;
    try {
      final interpreter = Interpreter.fromFile(
        File(modelPath),
        options: InterpreterOptions()..threads = 2,
      );
      _interpreter = interpreter;
      _loadedPath = modelPath;
      return interpreter;
    } catch (e) {
      throw ModelInferenceException('The downloaded model could not be loaded.');
    }
  }

  /// Converts a photo file into the model's float32 input buffer (RGB / 255).
  Future<Float32List> preprocess(String imagePath, int size) async {
    final bytes = await File(imagePath).readAsBytes();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw ModelInferenceException('The photo could not be read.');
    }
    final oriented = img.bakeOrientation(decoded);
    final resized = img.copyResize(
      oriented,
      width: size,
      height: size,
      interpolation: img.Interpolation.linear,
    );
    final buffer = Float32List(size * size * 3);
    var index = 0;
    for (var y = 0; y < resized.height; y++) {
      for (var x = 0; x < resized.width; x++) {
        final pixel = resized.getPixel(x, y);
        buffer[index++] = pixel.r / 255.0;
        buffer[index++] = pixel.g / 255.0;
        buffer[index++] = pixel.b / 255.0;
      }
    }
    return buffer;
  }

  @override
  Future<PredictionResult> classify({
    required String modelPath,
    required String imagePath,
    required String cropSelected,
    required ModelMetadata metadata,
    String? modelVersion,
  }) async {
    final interpreter = _interpreterFor(modelPath);
    final input = await preprocess(imagePath, metadata.inputSize);
    final inputBytes = input.buffer.asUint8List(input.offsetInBytes, input.lengthInBytes);
    final outputs = <List<double>>[List<double>.filled(metadata.classes.length, 0.0)];
    try {
      interpreter.run(inputBytes, outputs);
    } catch (e) {
      throw ModelInferenceException('On-device analysis failed. Try another photo.');
    }
    return predictionFromRawScores(
      outputs.first,
      cropSelected: cropSelected,
      metadata: metadata,
      source: 'on_device',
      modelVersion: modelVersion ?? metadata.version,
    );
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
    _loadedPath = null;
  }
}
