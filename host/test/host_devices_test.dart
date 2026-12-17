import 'dart:io';

import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_devices.dart';
import 'package:adi2_host/host_device_startup.dart';
import 'package:adi2_host/host_preferences.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analyzer_capture_fake.dart';
import 'host_socket_fake.dart';
import 'hotplug_midi_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final waitForChoice in [false, true]) {
    test(
      'fleet owns Pro/DAC controllers, private routes and automatic replug; chooser=$waitForChoice',
      () async {
        SharedPreferences.setMockInitialValues({});
        final oldNamespace = AppSettings.instance.devicePreferenceNamespace;
        final startup = waitForChoice
            ? HostDeviceStartup(
                HostPreferences(
                  await SharedPreferences.getInstance(),
                  platform: 'macos',
                ),
              )
            : null;
        final pro = MidiDevice(
          'pro',
          'ADI-2 Pro (99000001)',
          MidiDeviceType.serial,
          false,
        );
        MidiDevice dac() => MidiDevice(
          'dac',
          'ADI-2 DAC (99000002)',
          MidiDeviceType.serial,
          false,
        );
        final command = HotplugMidiCommand()..ports = [pro, dac()];
        final midi = DesktopMidi(
          command: command,
          platform: TargetPlatform.linux,
          enumerateAll: true,
        );
        final pairing = HostPairing();
        final local = pairing.ensureLocal();
        final initialCapture = FakeAnalyzerCapture();
        final captures = <FakeAnalyzerCapture>[];
        final server = HostServer(
          id: 'host',
          name: 'Local',
          pairing: pairing,
          midi: midi,
          persist: () async {},
          analyzer: HostAnalyzer(capture: initialCapture),
        );
        Future<WebSocket> connect(Uri uri) async {
          final a = FakeHostSocket(), b = FakeHostSocket();
          a.peer = b;
          b.peer = a;
          server.accept(b, loopback: true);
          return a;
        }

        final fleet = HostDevices(
          startup: startup,
          server: server,
          primary: midi,
          local: HostCredentials(
            const HostEndpoint(
              id: 'host',
              name: 'Local',
              address: '127.0.0.1',
              port: 47321,
            ),
            local.id,
            local.key,
          ),
          clientFactory: () => HostClient(connectSocket: connect),
          analyzerFactory: (_) {
            final capture = FakeAnalyzerCapture();
            captures.add(capture);
            return HostAnalyzer(capture: capture);
          },
        );
        addTearDown(() async {
          fleet.dispose();
          await server.stop();
          await initialCapture.input.close();
          for (final capture in captures) {
            await capture.input.close();
          }
          await command.disposeFake();
          AppSettings.instance.devicePreferenceNamespace = oldNamespace;
        });
        command.onSend = (bytes) {
          if (bytes[5] != Adi2Cmd.request) return;
          final selected = command.ports
              .where((p) => p.id == command.sentTo.last)
              .firstOrNull;
          if (selected == null) return;
          final model = selected.id == 'pro' ? 0x72 : 0x71;
          if (bytes[4] != model) return;
          final response = buildSetParams(model, [
            const Adi2Param(3, OutIdx.volume, -500),
            Adi2Param(3, OutIdx.balance, selected.id == 'pro' ? 1 : 2),
          ]).single..[5] = Adi2Cmd.paramsToRemote;
          command.receive(response, device: selected);
        };
        await fleet.refresh();
        final proId = hostDeviceId('serial:99000001'),
            dacId = hostDeviceId('serial:99000002');
        if (startup != null) {
          // This is also the hidden autostart path: discovery is allowed, but
          // neither a controller nor any MIDI command may start before a choice.
          expect(fleet.controllers, isEmpty);
          expect(command.openedIds, isEmpty);
          expect(command.sent, isEmpty);
          command.ports = [dac(), pro];
          await fleet.refresh();
          expect(fleet.controllers, isEmpty);
          expect(command.sent, isEmpty);
          var choosers = 0;
          await startup.openSurface(
            openDevice: (_) async => fail('Window opened before choice'),
            showChooser: () async => choosers++,
            showDefault: () async => fail('Wrong startup surface'),
          );
          expect(choosers, 1);
          expect(command.sent, isEmpty);
          await startup.choose(dacId);
          await fleet.activateDevice(dacId);
          expect(fleet.controllers.keys, [dacId]);
          await until(
            () => fleet.controllers[dacId]!.state == ConnState.connected,
          );
          expect(command.sentTo, isNotEmpty);
          expect(command.sentTo, everyElement('dac'));
          // The second window is opened only by another explicit action.
          await fleet.activateDevice(proId);
        }
        final a = fleet.controllers[proId]!, b = fleet.controllers[dacId]!;
        await until(
          () =>
              a.state == ConnState.connected && b.state == ConnState.connected,
        );
        expect(a.variant, Adi2Variant.pro);
        expect(b.variant, Adi2Variant.dac);
        expect(fleet.controllers.length, 2);
        expect(
          server.connectedNames,
          isEmpty,
        ); // Internal controllers are local clients.
        expect(server.deviceList.map((d) => d['id']), [proId, dacId]);
        expect(server.deviceList.toString(), isNot(contains('99000001')));
        expect(server.deviceList.toString(), isNot(contains('99000002')));
        a.set(3, OutIdx.balance, 7);
        b.set(3, OutIdx.balance, 8);
        await until(
          () =>
              command.sent
                  .where((b) => b[5] == Adi2Cmd.paramsToDevice)
                  .length >=
              2,
        );
        final writes = command.sent.indexed
            .where((e) => e.$2[5] == Adi2Cmd.paramsToDevice)
            .toList();
        expect(
          writes.where((e) => e.$2[4] == 0x72).map((e) => command.sentTo[e.$1]),
          everyElement('pro'),
        );
        expect(
          writes.where((e) => e.$2[4] == 0x71).map((e) => command.sentTo[e.$1]),
          everyElement('dac'),
        );
        command.ports = [pro];
        await fleet.refresh();
        await until(() => !b.host.deviceConnected);
        expect(a.host.deviceConnected, true);
        expect(b.host.connected, true);
        expect(b.host.deviceConnected, false);
        expect(server.deviceList.last['connected'], false);
        command.ports = [dac(), pro];
        await fleet.refresh();
        await until(() => b.state == ConnState.connected);
        expect(b.state, ConnState.connected);
        expect(identical(fleet.controllers[dacId], b), true);
        expect(a.deviceSerial, '99000001');
        expect(b.value(3, OutIdx.balance), 2);
        expect(command.openedIds.where((id) => id == 'pro'), hasLength(1));
        expect(command.openedIds.where((id) => id == 'dac'), hasLength(2));
      },
    );
  }
}

Future<void> until(bool Function() done) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!done() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), true);
}
