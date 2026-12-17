import 'dart:convert';

import '../l10n/l10n.dart';
import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';
import 'backup.dart';

/// A snapshot of the current device state, without stored EQ presets or names
/// of device setup slots. It cannot read the contents of those slots.
class Adi2SetupFile {
  Adi2SetupFile({
    required this.name,
    required this.variant,
    required this.created,
    required Map<int, int> values,
  }) : values = Map.unmodifiable(values);

  static const format = 'adi2-setup';
  static const version = 1;
  final String name, variant;
  final DateTime created;
  final Map<int, int> values;

  Map<String, dynamic> toJson() => {
    'format': format,
    'version': version,
    'name': name,
    'variant': variant,
    'created': created.toIso8601String(),
    'values': {for (final e in values.entries) '${e.key}': e.value},
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static Adi2SetupFile decode(String text, {String? expectedVariant}) {
    final Adi2SetupFile file;
    try {
      final j = jsonDecode(text);
      if (j is! Map ||
          j['format'] != format ||
          j['version'] != version ||
          j['name'] is! String ||
          (j['name'] as String).trim().isEmpty ||
          !Adi2Variant.values.any((v) => v.name == j['variant']) ||
          j['created'] is! String ||
          DateTime.tryParse(j['created']) == null ||
          j['values'] is! Map) {
        throw const FormatException();
      }
      final values = <int, int>{};
      for (final e in (j['values'] as Map).entries) {
        final key = int.tryParse('${e.key}');
        if (key == null ||
            key < 0 ||
            key > 0xffff ||
            e.value is! int ||
            key >> 8 == Adi2Addr.presetEqL ||
            key >> 8 == Adi2Addr.presetEqR) {
          throw const FormatException();
        }
        values[key] = e.value;
      }
      file = Adi2SetupFile(
        name: (j['name'] as String).trim(),
        variant: j['variant'],
        created: DateTime.parse(j['created']),
        values: values,
      );
    } on FormatException {
      throw FormatException(tr('Datei ist keine gültige Setup-Datei.'));
    } on TypeError {
      throw FormatException(tr('Datei ist keine gültige Setup-Datei.'));
    }
    if (expectedVariant != null) file.requireVariant(expectedVariant);
    return file;
  }

  void requireVariant(String? current) {
    if (variant != current) {
      throw FormatException(
        tr('Die Setup-Datei gehört zu einer anderen Gerätevariante.'),
      );
    }
  }

  Adi2Backup toBackup() => Adi2Backup(
    variant: variant,
    label: name,
    created: created,
    values: values,
    presets: [],
    setupNames: {},
  );

  String get fileName {
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9 _.-]'), '_').trim();
    return '${safe.isEmpty ? 'Setup' : safe}_${created.microsecondsSinceEpoch}.adi2setup.json';
  }
}
