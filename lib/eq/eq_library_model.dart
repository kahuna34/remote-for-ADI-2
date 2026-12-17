import 'dart:convert';

/// Ein EQ-Preset: Rohwerte der EQ-Adresse links (Index 3..26, inkl.
/// Bass/Treble) und rechts (Index 3..19), dazu Dual EQ.
class AppEqPreset {
  AppEqPreset({
    required this.name,
    required this.dual,
    required this.left,
    required this.right,
  });

  final String name;
  final bool dual;
  final Map<int, int> left;
  final Map<int, int> right;

  static const fileType = 'adi2-eq-preset';

  Map<String, dynamic> toJson() => {
    'type': fileType,
    'version': 1,
    'name': name,
    'dual': dual,
    'l': {for (final e in left.entries) '${e.key}': e.value},
    'r': {for (final e in right.entries) '${e.key}': e.value},
  };

  static Map<int, int> _map(Object? o) {
    if (o is! Map) return {};
    final m = <int, int>{};
    for (final e in o.entries) {
      final k = int.tryParse('${e.key}');
      final v = e.value;
      if (k != null && k >= 3 && k <= 26 && v is int) m[k] = v;
    }
    return m;
  }

  factory AppEqPreset.fromJson(Map<String, dynamic> j) {
    if (j['type'] != fileType) {
      throw const FormatException('Keine EQ-Preset-Datei.');
    }
    final left = _map(j['l']);
    if (left.isEmpty) throw const FormatException('Keine EQ-Preset-Datei.');
    return AppEqPreset(
      name: (j['name'] as String?)?.trim().isNotEmpty == true
          ? (j['name'] as String).trim()
          : 'EQ',
      dual: j['dual'] == true,
      left: left,
      right: _map(j['r'])..removeWhere((k, _) => k > 19),
    );
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static AppEqPreset decode(String s) {
    final j = jsonDecode(s);
    if (j is! Map<String, dynamic>) {
      throw const FormatException('Keine EQ-Preset-Datei.');
    }
    return AppEqPreset.fromJson(j);
  }
}
