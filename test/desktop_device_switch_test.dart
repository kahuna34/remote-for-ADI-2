import 'dart:async';
import 'dart:typed_data';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/volume_options.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _local = HostCredentials(
  HostEndpoint(id: 'local', name: 'Local', address: '127.0.0.1', port: 47321),
  'ui',
  'test-key',
);

class _Midi implements MidiCommand {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Window accessed USB');
}

class _Host extends HostClient {
  bool online = false;
  final sent = <(String?, Uint8List)>[];
  @override
  bool get connected => online;
  @override
  Future<void> connect(HostCredentials value) async {
    credentials = value;
    online = true;
    selectedDevice = value.targetDevice;
    deviceName = value.targetDevice == 'dac'
        ? 'ADI-2 DAC (99000002)'
        : 'ADI-2 Pro (99000001)';
  }

  @override
  void disconnect() {
    online = false;
    super.disconnect();
  }

  @override
  void sendMidi(Uint8List bytes) {
    sent.add((selectedDevice, bytes));
    final dac = selectedDevice == 'dac';
    final model = dac ? Adi2Model.dac : Adi2Model.pro;
    if (bytes[5] != Adi2Cmd.request || bytes[4] != model.id) return;
    final target = selectedDevice;
    scheduleMicrotask(() {
      if (!online || selectedDevice != target) return;
      for (final data in buildSetParams(model.id, [
        Adi2Param(Adi2Addr.line, OutIdx.volume, dac ? -100 : -500),
        Adi2Param(Adi2Addr.line, OutIdx.balance, dac ? 2 : 1),
        const Adi2Param(Adi2Addr.line, OutIdx.refLevel, 3),
        const Adi2Param(Adi2Addr.line, OutIdx.daFilter, 2),
      ])) {
        data[5] = Adi2Cmd.paramsToRemote;
        packets.add(data);
      }
      if (dac) {
        packets.add(
          Uint8List.fromList([
            0xf0,
            ...rmeVendor,
            model.id,
            Adi2Cmd.status,
            ...List.filled(13, 0),
            0xf7,
          ]),
        );
      }
    });
  }
}

class _Controller extends Adi2Controller {
  _Controller(_Host host, {required bool child})
    : super(
        midi: _Midi(),
        host: host,
        localHost: child ? null : _local,
        windowHost: child ? _local.forDevice('pro') : null,
        windowHostLocal: child,
      );
  int presetReads = 0;
  @override
  Future<void> requestPresetNames() async => presetReads++;
}

void main() {
  for (final child in [false, true]) {
    testWidgets(
      'device rebind reads fresh Pro/DAC state without writes; child=$child',
      (tester) async {
        final options = VolumeOptions()..of(Adi2Addr.line).limitDbu = -30;
        SharedPreferences.setMockInitialValues({'vopts_113': options.encode()});
        await AppSettings.instance.load(reload: true);
        final host = _Host();
        final ctrl = _Controller(host, child: child);
        try {
          await ctrl.start();
          await tester.pump();
          expect(ctrl.variant, Adi2Variant.pro);
          expect(ctrl.value(Adi2Addr.line, OutIdx.balance), 1);
          ctrl.setVolume(Adi2Addr.line, -200);
          host.sent.clear();
          if (child) {
            await ctrl.followWindowHost(
              _local.forDevice('dac'),
              local: true,
              readOnlySync: true,
            );
          } else {
            await ctrl.connectHost(_local.forDevice('dac'), readOnlySync: true);
          }
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          expect(ctrl.variant, Adi2Variant.dac);
          expect(ctrl.deviceSerial, '99000002');
          expect(ctrl.value(Adi2Addr.line, OutIdx.balance), 2);
          expect(ctrl.value(Adi2Addr.line, OutIdx.volume), -100);
          expect(ctrl.volumeLimit(Adi2Addr.line), lessThan(-100));
          expect(ctrl.volumeWritePending(Adi2Addr.line), isFalse);
          expect(ctrl.presetReads, 0);
          expect(host.credentials!.targetDevice, 'dac');
          expect(host.sent, isNotEmpty);
          expect(host.sent.map((entry) => entry.$1), everyElement('dac'));
          expect(
            host.sent.map((entry) => entry.$2[5]),
            everyElement(Adi2Cmd.request),
          );
          // Explicit actions remain functional and use only the new device route.
          ctrl.set(Adi2Addr.line, OutIdx.balance, 4);
          expect(host.sent.last.$1, 'dac');
          expect(host.sent.last.$2[5], Adi2Cmd.paramsToDevice);
          expect(host.sent.last.$2[4], Adi2Model.dac.id);
          // A later physical volume change still engages the existing guard.
          for (final packet in buildSetParams(Adi2Model.dac.id, [
            const Adi2Param(Adi2Addr.line, OutIdx.volume, -50),
          ])) {
            packet[5] = Adi2Cmd.paramsToRemote;
            host.packets.add(packet);
          }
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            host.sent
                .where((e) => e.$2[5] == Adi2Cmd.paramsToDevice)
                .expand((e) => (parseSysex(e.$2) as Adi2ParamsMessage).params)
                .any(
                  (p) =>
                      p.index == OutIdx.volume &&
                      p.value <= ctrl.volumeLimit(Adi2Addr.line),
                ),
            isTrue,
          );
        } finally {
          // Widget-test timer invariants run before addTearDown callbacks.
          // Dispose inside the fake-async test body, including on failure.
          ctrl.dispose();
          await tester.pump();
        }
      },
    );
  }
}
