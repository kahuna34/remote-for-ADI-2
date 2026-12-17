import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'eq_library_model.dart';

/// Liste der App-Presets (eine Datei).
class EqLibrary {
  static Future<File> _file() async {
    final base = await getApplicationDocumentsDirectory();
    return File('${base.path}/eq_presets.json');
  }

  static List<AppEqPreset> decodeList(String s) {
    final j = jsonDecode(s);
    if (j is! List) return [];
    final out = <AppEqPreset>[];
    for (final e in j) {
      try {
        if (e is Map<String, dynamic>) out.add(AppEqPreset.fromJson(e));
      } on FormatException {
        // fehlerhaften Eintrag überspringen
      }
    }
    return out;
  }

  static String encodeList(List<AppEqPreset> l) =>
      jsonEncode([for (final p in l) p.toJson()]);

  static Future<List<AppEqPreset>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      return decodeList(await f.readAsString());
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<AppEqPreset> l) async {
    final f = await _file();
    await f.writeAsString(encodeList(l));
  }

  /// Datei zum Teilen eines einzelnen Presets.
  static Future<File> exportFile(AppEqPreset p) async {
    final base = await getTemporaryDirectory();
    final safe = p.name.replaceAll(RegExp(r'[^A-Za-z0-9 _.-]'), '_').trim();
    final f = File('${base.path}/${safe.isEmpty ? 'EQ' : safe}.adi2eq.json');
    await f.writeAsString(p.encode());
    return f;
  }
}
