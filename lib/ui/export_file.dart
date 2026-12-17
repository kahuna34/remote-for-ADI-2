import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n/l10n.dart';

/// Nur für Tests: true erzwingt das Teilen-Menü auch am Desktop.
@visibleForTesting
bool debugExportViaShare = false;

/// Exportiert [file]: am Desktop über „Speichern unter“ (das Teilen-Menü
/// macht unter Windows mit Dateien nichts), auf Smartphone und Tablet über
/// das Teilen-Menü. Gibt am Desktop zurück, ob gespeichert wurde.
Future<bool> exportFile(
  BuildContext context,
  File file, {
  required String fileName,
  String? subject,
}) async {
  if (!debugExportViaShare &&
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
    final bytes = Uint8List.fromList(await file.readAsBytes());
    final saved = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: 'application/json',
      dialogTitle: tr('Exportieren'),
    );
    return saved != null;
  }
  final box = context.findRenderObject() as RenderBox?;
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(file.path, mimeType: 'application/json')],
      subject: subject,
      sharePositionOrigin: box == null
          ? null
          : box.localToGlobal(Offset.zero) & box.size,
    ),
  );
  return false;
}
