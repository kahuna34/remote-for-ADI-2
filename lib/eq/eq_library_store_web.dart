import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'eq_library_model.dart';

class EqLibrary {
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
      return decodeList(
        (await SharedPreferences.getInstance()).getString('eq_presets_web') ??
            '[]',
      );
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<AppEqPreset> items) async {
    if (!await (await SharedPreferences.getInstance()).setString(
      'eq_presets_web',
      encodeList(items),
    )) {
      throw StateError('EQ storage failed');
    }
  }

  static Future<dynamic> exportFile(AppEqPreset preset) async =>
      throw UnsupportedError('Use browser download');
}
