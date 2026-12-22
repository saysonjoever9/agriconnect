import 'dart:convert';

class ModelClassInfo {
  const ModelClassInfo({
    required this.index,
    required this.key,
    required this.crop,
    required this.diseaseName,
    required this.healthy,
    required this.label,
  });

  final int index;
  final String key;
  final String crop;
  final String diseaseName;
  final bool healthy;
  final String label;

  factory ModelClassInfo.fromJson(Map<String, dynamic> json) => ModelClassInfo(
        index: (json['index'] as num).toInt(),
        key: json['key'] as String,
        crop: json['crop'] as String,
        diseaseName: json['disease_name'] as String,
        healthy: json['healthy'] as bool? ?? false,
        label: json['label'] as String? ?? '',
      );
}

class ModelMetadata {
  const ModelMetadata({
    required this.id,
    required this.name,
    required this.version,
    required this.inputSize,
    required this.confidenceThreshold,
    required this.marginThreshold,
    required this.crops,
    required this.classes,
  });

  final String id;
  final String name;
  final String version;
  final int inputSize;
  final double confidenceThreshold;
  final double marginThreshold;
  final List<String> crops;
  final List<ModelClassInfo> classes;

  factory ModelMetadata.fromJson(Map<String, dynamic> json) => ModelMetadata(
        id: json['id'] as String,
        name: json['name'] as String,
        version: json['version'] as String,
        inputSize: (json['input_size'] as num?)?.toInt() ?? 224,
        confidenceThreshold: (json['confidence_threshold'] as num?)?.toDouble() ?? 0.60,
        marginThreshold: (json['margin_threshold'] as num?)?.toDouble() ?? 0.15,
        crops: (json['crops'] as List<dynamic>).cast<String>(),
        classes: (json['classes'] as List<dynamic>)
            .map((e) => ModelClassInfo.fromJson(e as Map<String, dynamic>))
            .toList()
          ..sort((a, b) => a.index.compareTo(b.index)),
      );

  static ModelMetadata fromJsonString(String source) =>
      ModelMetadata.fromJson(jsonDecode(source) as Map<String, dynamic>);

  /// Maps common spellings to the canonical crop names used by the model.
  String? normalizeCrop(String? value) {
    if (value == null) return null;
    var cleaned = value.trim().toLowerCase().replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ');
    const aliases = {
      'maize': 'corn (maize)',
      'corn': 'corn (maize)',
      'corn maize': 'corn (maize)',
      'pepper': 'bell pepper',
      'pepper bell': 'bell pepper',
      'sour cherry': 'cherry',
      'cherry including sour': 'cherry',
    };
    cleaned = aliases[cleaned] ?? cleaned;
    for (final crop in crops) {
      if (crop.toLowerCase() == cleaned) return crop;
    }
    return null;
  }

  ModelClassInfo? classByIndex(int index) {
    for (final item in classes) {
      if (item.index == index) return item;
    }
    return null;
  }

  ModelClassInfo? classByKey(String key) {
    for (final item in classes) {
      if (item.key == key) return item;
    }
    return null;
  }
}
