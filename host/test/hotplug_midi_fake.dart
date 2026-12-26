import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reproduces the plugin's list/prune/dispose and async disconnect semantics.
class HotplugMidiCommand extends Fake implements MidiCommand {
  List<MidiDevice> ports = [device()];
  final cached = <String, MidiDevice>{};
  final _devices = <MidiDevice>{};
  final packets = StreamController<MidiPacket>.broadcast();
  final setup = StreamController<MidiSetupChange>.broadcast();
  final sent = <Uint8List>[];
  final sentTo = <String?>[];
  final openedIds = <String>[];
  final closedIds = <String>[];
  int connections = 0, disconnections = 0;
  Completer<void>? connecting, disconnecting;
  void Function(Uint8List)? onSend;

  static MidiDevice device() =>
      MidiDevice('adi', 'ADI-2 DAC (99000001)', MidiDeviceType.serial, false);

  @override
  Future<List<MidiDevice>> get devices async {
    _devices.addAll(ports);
    for (final id in cached.keys.toList()) {
      if (!ports.any((p) => p.id == id)) {
        final stale = cached.remove(id)!;
        stale.setConnectionState(MidiConnectionState.disconnected);
        stale.dispose();
      }
    }
    return ports;
  }

  @override
  void configureTransportPolicy(MidiTransportPolicy policy) {}

  @override
  Future<void> connectToDevice(
    MidiDevice device, {
    Duration? awaitConnectionTimeout,
  }) async {
    _devices.add(device);
    connections++;
    openedIds.add(device.id);
    cached[device.id] = device;
    await connecting?.future;
    device.setConnectionState(MidiConnectionState.connected);
  }

  @override
  void disconnectDevice(MidiDevice device) {
    _devices.add(device);
    disconnections++;
    closedIds.add(device.id);
    // This throws on the disposed device used by DesktopMidi before round 42.
    device.setConnectionState(MidiConnectionState.disconnecting);
    unawaited(() async {
      await disconnecting?.future;
      device.setConnectionState(MidiConnectionState.disconnected);
      cached.remove(device.id);
    }());
  }

  @override
  void sendData(Uint8List data, {int? timestamp, String? deviceId}) {
    sent.add(data);
    sentTo.add(deviceId);
    onSend?.call(data);
  }

  void receive(List<int> data, {MidiDevice? device}) => packets.add(
    MidiPacket(Uint8List.fromList(data), 0, device ?? ports.first),
  );

  @override
  Stream<MidiPacket> get onMidiPacketReceived => packets.stream;
  @override
  Stream<MidiSetupChange> get onMidiSetupChanged => setup.stream;

  Future<void> disposeFake() async {
    await packets.close();
    await setup.close();
    for (final device in {..._devices, ...ports, ...cached.values}) {
      device.dispose();
    }
    cached.clear();
    _devices.clear();
  }
}
