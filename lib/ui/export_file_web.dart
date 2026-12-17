import 'package:flutter/widgets.dart';

bool debugExportViaShare = false;
Future<bool> exportFile(
  BuildContext context,
  dynamic file, {
  required String fileName,
  String? subject,
}) async => throw UnsupportedError('Use browser download');
