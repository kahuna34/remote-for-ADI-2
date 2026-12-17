import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

Future<Map<String, Uint8List>> loadBrowserAssets() async {
  final data = await rootBundle.load('assets/browser/browser.bundle');
  final json = jsonDecode(
    utf8.decode(
      gzip.decode(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ),
    ),
  ) as Map<String, dynamic>;
  return json.map((key, value) => MapEntry(key, base64Decode(value as String)));
}
