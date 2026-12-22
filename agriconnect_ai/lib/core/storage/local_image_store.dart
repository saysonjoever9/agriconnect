import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../policies/low_data_policy.dart';

class SavedImage {
  const SavedImage({
    required this.path,
    required this.bytes,
    required this.width,
    required this.height,
    required this.originalBytes,
  });

  final String path;
  final int bytes;
  final int width;
  final int height;
  final int originalBytes;

  double get compressionRatio => originalBytes == 0 ? 1 : bytes / originalBytes;
}

class InvalidCapturedImageException implements Exception {
  InvalidCapturedImageException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Stores processed leaf photos in the app's private documents directory.
///
/// Photos are resized and re-encoded as JPEG (stripping EXIF metadata) before
/// being written, with stronger compression in Low Data Mode.
class LocalImageStore {
  LocalImageStore({Directory? baseDir}) : _baseDirOverride = baseDir;

  final Directory? _baseDirOverride;
  Directory? _resolvedBase;

  Future<Directory> _baseDir() async {
    if (_resolvedBase != null) return _resolvedBase!;
    final base = _baseDirOverride ?? await getApplicationDocumentsDirectory();
    _resolvedBase = base;
    return base;
  }

  Future<Directory> imagesDir() async {
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, 'images'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> modelsDir() async {
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, 'models'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> tempDir() async {
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, 'tmp'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Decode, orient, resize, compress, and persist a captured photo.
  Future<SavedImage> saveCapturedImage(Uint8List original, {required bool lowData}) async {
    if (original.isEmpty) {
      throw InvalidCapturedImageException('The selected photo is empty.');
    }
    final decoded = img.decodeImage(original);
    if (decoded == null) {
      throw InvalidCapturedImageException('The selected file is not a supported photo.');
    }
    final oriented = img.bakeOrientation(decoded);
    final maxDim = LowDataPolicy.imageMaxDimension(lowData);
    final quality = LowDataPolicy.imageQuality(lowData);
    final resized = _fitWithin(oriented, maxDim);
    final encoded = Uint8List.fromList(img.encodeJpg(resized, quality: quality));
    final dir = await imagesDir();
    final file = File(p.join(dir.path, 'det_${const Uuid().v4()}.jpg'));
    await file.writeAsBytes(encoded, flush: true);
    return SavedImage(
      path: file.path,
      bytes: encoded.length,
      width: resized.width,
      height: resized.height,
      originalBytes: original.length,
    );
  }

  img.Image _fitWithin(img.Image source, int maxDimension) {
    final longest = source.width >= source.height ? source.width : source.height;
    if (longest <= maxDimension) return source;
    if (source.width >= source.height) {
      return img.copyResize(source, width: maxDimension, interpolation: img.Interpolation.linear);
    }
    return img.copyResize(source, height: maxDimension, interpolation: img.Interpolation.linear);
  }

  Future<void> deleteImage(String? path) async {
    if (path == null || path.isEmpty) return;
    final file = File(path);
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {
        // A missing or locked file must not block record deletion.
      }
    }
  }

  Future<bool> exists(String? path) async {
    if (path == null || path.isEmpty) return false;
    return File(path).exists();
  }

  /// Removes all locally stored photos and downloaded model files.
  Future<void> wipeAll() async {
    final base = await _baseDir();
    for (final name in ['images', 'models', 'tmp']) {
      final dir = Directory(p.join(base.path, name));
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best effort: individual files are overwritten or re-downloaded.
        }
      }
    }
  }

  Future<int> totalImageBytes() async {
    final dir = await imagesDir();
    var total = 0;
    await for (final entity in dir.list()) {
      if (entity is File) {
        total += await entity.length();
      }
    }
    return total;
  }
}
