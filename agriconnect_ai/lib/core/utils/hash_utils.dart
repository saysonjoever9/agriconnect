import 'dart:io';

import 'package:crypto/crypto.dart';

Future<String> sha256File(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

String sha256Bytes(List<int> bytes) => sha256.convert(bytes).toString();
