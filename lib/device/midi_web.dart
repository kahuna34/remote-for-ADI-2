import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart'
    show MidiDevice, MidiPacket, MidiTransportPolicy;
export 'package:flutter_midi_command/flutter_midi_command.dart'
    show
        MidiDevice,
        MidiDeviceType,
        MidiPacket,
        MidiTransport,
        MidiTransportPolicy;

/// The browser has no USB/BLE access. All MIDI travels through HostClient.
class MidiCommand {
  Future<List<MidiDevice>?> get devices async => [];
  Stream<MidiPacket>? get onMidiPacketReceived => null;
  Stream<String>? get onMidiSetupChanged => null;
  void configureBleTransport(Object? transport) {}
  void configureTransportPolicy(MidiTransportPolicy policy) {}
  Future<void> connectToDevice(MidiDevice device) async =>
      throw UnsupportedError('Use host connection');
  void disconnectDevice(MidiDevice device) {}
  void sendData(Uint8List data, {String? deviceId}) =>
      throw UnsupportedError('Use host connection');
}
