import 'dart:convert';

import 'package:adi2_remote/device/adi2_name.dart';

import 'dart:typed_data';

/// One complete MIDI message per line; control lines never contain hex alone.
String encodeMidiLine(List<int> bytes) {
  if (bytes.isEmpty ||
      bytes.length > 4096 ||
      bytes.any((b) => b < 0 || b > 255)) {
    throw const FormatException('Invalid MIDI bytes');
  }
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

Uint8List decodeMidiLine(String line) {
  if (line.isEmpty ||
      line.length > 8192 ||
      line.length.isOdd ||
      !RegExp(r'^[0-9a-fA-F]+$').hasMatch(line)) {
    throw const FormatException('Invalid MIDI hex line');
  }
  return Uint8List.fromList([
    for (var i = 0; i < line.length; i += 2)
      int.parse(line.substring(i, i + 2), radix: 16),
  ]);
}

/// WinMM packs short messages little endian, including unused high bytes.
Uint8List unpackShortMidi(int packed) {
  final status = packed & 255;
  final length = switch (status) {
    >= 0x80 && < 0xc0 => 3,
    >= 0xc0 && < 0xe0 => 2,
    >= 0xe0 && < 0xf0 => 3,
    0xf1 || 0xf3 => 2,
    0xf2 => 3,
    >= 0xf6 => 1,
    _ => throw const FormatException('Invalid short MIDI status'),
  };
  return Uint8List.fromList([
    for (var i = 0; i < length; i++) (packed >> (8 * i)) & 255,
  ]);
}

class MidiHelperPort {
  const MidiHelperPort(this.id, this.name, {this.usbName});
  final int id;
  final String name;
  final String? usbName;
  Map<String, Object> toJson() => {'id': id, 'name': name, 'usbName': ?usbName};
}

class MidiHelperPorts {
  const MidiHelperPorts(this.inputs, this.outputs);
  final List<MidiHelperPort> inputs, outputs;

  factory MidiHelperPorts.parse(String text) {
    final json = jsonDecode(text) as Map<String, dynamic>;
    List<MidiHelperPort> ports(String key) => [
      for (final row in json[key] as List)
        MidiHelperPort(
          row['id'] as int,
          row['name'] as String,
          usbName: row['usbName'] as String?,
        ),
    ];
    return MidiHelperPorts(ports('inputs'), ports('outputs'));
  }

  String encode() => jsonEncode({
    'inputs': inputs.map((p) => p.toJson()).toList(),
    'outputs': outputs.map((p) => p.toJson()).toList(),
  });

  /// Pair duplicate WinMM names by occurrence, retaining both native IDs.
  /// A name alone would always reopen the first device of the same model.
  List<({MidiHelperPort input, MidiHelperPort output})> get selectablePorts {
    final result = <({MidiHelperPort input, MidiHelperPort output})>[];
    final used = <int>{};
    for (final input in inputs.where((p) => isAdi2Name(p.name))) {
      final available = outputs.where(
        (p) => p.name == input.name && !used.contains(p.id),
      );
      final output =
          (input.usbName == null
              ? null
              : available
                    .where((p) => p.usbName == input.usbName)
                    .firstOrNull) ??
          available
              .where((p) => input.usbName == null || p.usbName == null)
              .firstOrNull;
      if (output == null) continue;
      used.add(output.id);
      result.add((input: input, output: output));
    }
    return result;
  }

  // Same Windows name rule as Adi2Controller.autoConnectCandidates. Both
  // directions are required; never pick an unrelated generic MIDI port.
  List<String> get candidates => inputs
      .where((p) => isAdi2Name(p.name))
      .where((p) => outputs.any((out) => out.name == p.name))
      .map((p) => p.name)
      .toSet()
      .toList();
}
