import 'dart:io';
import 'dart:typed_data';

import 'package:agriconnect_ai/core/storage/local_image_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/test_support.dart';

void main() {
  late Directory tempDir;
  late LocalImageStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agriconnect_images_');
    store = LocalImageStore(baseDir: tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('normal mode resizes to at most 1280px and stores a real JPEG', () async {
    final original = jpegBytes(width: 2000, height: 1500);
    final saved = await store.saveCapturedImage(original, lowData: false);

    expect(saved.width, 1280);
    expect(saved.height, 960);
    expect(saved.originalBytes, original.length);
    expect(File(saved.path).existsSync(), isTrue);
    expect(saved.path, endsWith('.jpg'));
    expect(saved.bytes, File(saved.path).lengthSync());

    final decoded = img.decodeImage(File(saved.path).readAsBytesSync());
    expect(decoded, isNotNull);
    expect(decoded!.width, 1280);
    expect(decoded.height, 960);
  });

  test('Low Data Mode uses a smaller dimension and lower quality', () async {
    final original = jpegBytes(width: 2000, height: 1500);
    final normal = await store.saveCapturedImage(original, lowData: false);
    final low = await store.saveCapturedImage(original, lowData: true);

    expect(low.width, 800);
    expect(low.height, 600);
    expect(low.bytes, lessThan(normal.bytes));
  });

  test('small images are not upscaled', () async {
    final original = jpegBytes(width: 320, height: 240);
    final saved = await store.saveCapturedImage(original, lowData: true);
    expect(saved.width, 320);
    expect(saved.height, 240);
  });

  test('rejects empty or non-image input without creating a file', () async {
    await expectLater(
      store.saveCapturedImage(Uint8List(0), lowData: false),
      throwsA(isA<InvalidCapturedImageException>()),
    );
    await expectLater(
      store.saveCapturedImage(Uint8List.fromList([1, 2, 3, 4, 5]), lowData: false),
      throwsA(isA<InvalidCapturedImageException>()),
    );
    final images = await store.imagesDir();
    expect(images.listSync(), isEmpty);
  });

  test('deleteImage, exists, totalImageBytes and wipeAll manage files', () async {
    final a = await store.saveCapturedImage(jpegBytes(width: 300, height: 200), lowData: false);
    final b = await store.saveCapturedImage(jpegBytes(width: 300, height: 200), lowData: false);
    expect(await store.exists(a.path), isTrue);
    expect(await store.exists(null), isFalse);
    expect(await store.totalImageBytes(), greaterThanOrEqualTo(a.bytes + b.bytes));

    await store.deleteImage(a.path);
    expect(await store.exists(a.path), isFalse);
    expect(await store.exists(b.path), isTrue);
    // Deleting a missing path must not throw.
    await store.deleteImage(a.path);
    await store.deleteImage(null);

    final models = await store.modelsDir();
    File('${models.path}${Platform.pathSeparator}model.tflite').writeAsBytesSync([1, 2, 3]);
    await store.wipeAll();
    expect(await store.exists(b.path), isFalse);
    expect(models.existsSync(), isFalse);
    expect((await store.tempDir()).existsSync(), isTrue);
  });
}
