import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_devices.dart';
import 'package:adi2_host/host_log.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analyzer_capture_fake.dart';
import 'host_socket_fake.dart';

class _Midi implements HostMidiPort {
  _Midi(this.model, this.balance);
  final Adi2Model model;
  final int balance;
  bool responding = true;
  final input = StreamController<Uint8List>.broadcast();
  final sent = <Uint8List>[];
  @override
  Stream<Uint8List> get packets => input.stream;
  @override
  Future<String> open() async => '${model.label} (9900000$balance)';
  @override
  Future<void> close() async {}
  @override
  void send(Uint8List data) {
    sent.add(data);
    if (!responding ||
        data[4] != model.id ||
        data[5] != Adi2Cmd.request ||
        data[6] != 9) {
      return;
    }
    for (final bytes in buildSetParams(model.id, [
      // Multiple blocks, including the end of the device settings response.
      for (final address in [1, 2, 4, 5])
        for (var index = 1; index <= 24; index++)
          Adi2Param(address, index, index),
      Adi2Param(3, OutIdx.volume, -balance * 100),
      Adi2Param(3, OutIdx.balance, balance),
      const Adi2Param(3, OutIdx.source, 5),
      const Adi2Param(3, OutIdx.refLevel, 2),
      const Adi2Param(3, OutIdx.loopback, 1),
      Adi2Param(11, 25, 1000 + balance),
    ])) {
      input.add(bytes..[5] = Adi2Cmd.paramsToRemote);
    }
    input.add(
      buildSendName(model.id, 0x21, 'Setup $balance')
        ..[5] = Adi2Cmd.nameToRemote,
    );
    input.add(
      Uint8List.fromList([
        0xf0,
        ...rmeVendor,
        model.id,
        Adi2Cmd.status,
        ...List<int>.filled(13, balance),
        0xf7,
      ]),
    );
  }
}

Future<void> _until(bool Function() check) async {
  for (var i = 0; i < 300 && !check(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(check(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final browser in [true, false]) {
    test(
      'Round 65: full state, saved selection, switch and meters; browser=$browser',
      () async {
        SharedPreferences.setMockInitialValues({});
        HostLog.file!.writeAsStringSync('');
        final pairing = HostPairing();
        final midi = [_Midi(Adi2Model.pro, 1), _Midi(Adi2Model.pro4, 2)];
        final audio = [FakeAnalyzerCapture(), FakeAnalyzerCapture()];
        final ids = [
          hostDeviceId('serial:99000001'),
          hostDeviceId('serial:99000002'),
        ];
        HostServer runtime(int i) => HostServer(
          id: 'round65-host',
          name: 'Test host',
          pairing: pairing,
          midi: midi[i],
          persist: () async {},
          analyzer: HostAnalyzer(capture: audio[i]),
        )..describeDevice(ids[i], '${midi[i].model.label} ...0${i + 1}');
        final server = runtime(0);
        server.addDevice(runtime(1));
        Future<WebSocket> connect(Uri _) async {
          final client = FakeHostSocket(), host = FakeHostSocket();
          client.peer = host;
          host.peer = client;
          server.accept(host, browser: browser);
          return client;
        }

        const endpoint = HostEndpoint(
          id: 'round65-host',
          name: 'Test host',
          address: '127.0.0.1',
          port: hostDefaultPort,
        );
        final clients = <HostClient>[];
        final subscriptions = <StreamSubscription<dynamic>>[];
        addTearDown(() async {
          for (final client in clients) {
            client.dispose();
          }
          for (final sub in subscriptions) {
            await sub.cancel();
          }
          await server.stop();
          for (final port in midi) {
            await port.input.close();
          }
          for (final capture in audio) {
            await capture.input.close();
          }
        });
        Future<HostCredentials> pair(String name) => HostClient.pair(
          endpoint,
          pairing.issue(browser: browser),
          name,
          connectSocket: connect,
        );
        final state = <Adi2Message>[];
        HostClient newClient() {
          final client = HostClient(connectSocket: connect);
          clients.add(client);
          subscriptions.add(
            client.packets.stream.listen((data) {
              final message = parseSysex(data);
              if (message != null) state.add(message);
            }),
          );
          return client;
        }

        bool complete(int i) =>
            state
                .whereType<Adi2ParamsMessage>()
                .expand((m) => m.params)
                .contains(Adi2Param(11, 25, 1001 + i)) &&
            state.whereType<Adi2NameMessage>().any(
              (m) => m.name == 'Setup ${i + 1}',
            ) &&
            state.whereType<Adi2StatusMessage>().any(
              (m) => m.data.first == i + 1,
            );
        void expectOnly(int i) {
          expect(state, isNotEmpty);
          expect(state.map((m) => m.deviceId), everyElement(midi[i].model.id));
          expect(
            state.whereType<Adi2ParamsMessage>().expand((m) => m.params),
            contains(Adi2Param(3, OutIdx.balance, i + 1)),
          );
          expect(
            state.whereType<Adi2ParamsMessage>().expand((m) => m.params),
            contains(Adi2Param(3, OutIdx.volume, -(i + 1) * 100)),
          );
          final params = state
              .whereType<Adi2ParamsMessage>()
              .expand((m) => m.params)
              .toSet();
          for (final address in [1, 2, 4, 5]) {
            for (var index = 1; index <= 24; index++) {
              expect(params, contains(Adi2Param(address, index, index)));
            }
          }
        }

        // Keep both devices warm as if their local windows were open. These
        // clients never send MIDI probes: the host must bootstrap itself.
        for (var i = 0; i < 2; i++) {
          final keeper = newClient();
          await keeper.connect((await pair('Keeper $i')).forDevice(ids[i]));
          await _until(() => complete(i));
        }
        // Only observe the tested client from here on.
        for (final sub in subscriptions) {
          await sub.cancel();
        }
        subscriptions.clear();
        state.clear();
        final credentials = await pair('Round65 client');
        var client = newClient();
        await client.connect(credentials);
        expect(client.needsDeviceSelection, isTrue);
        expect(client.selectedDevice, isNull);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(state, isEmpty);
        // Choosing the legacy default route must also perform a state handshake.
        client.selectDevice(ids[0]);
        expect(client.deviceChanging, isTrue);
        await _until(() => complete(0) && !client.deviceChanging);
        expectOnly(0);
        final events = <Map<String, dynamic>>[];
        subscriptions.add(client.analyzerEvents.stream.listen(events.add));
        client.send('analyzer_start', {'bandResolution': 3});
        await _until(() => audio[0].starts == 1);
        audio[0].input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, .1),
        });
        await _until(() => events.any((e) => e['type'] == 'analyzer_frame'));
        expect(
          decodeHostAnalyzerFrame(
            events.firstWhere((e) => e['type'] == 'analyzer_frame'),
          ).peak.first,
          closeTo(-20, .2),
        );
        final oldCount = events.length;
        client.selectDevice(ids[1]);
        state.clear();
        await _until(() => complete(1) && !client.deviceChanging);
        expectOnly(1);
        client.send('analyzer_start', {'bandResolution': 3});
        await _until(() => audio[1].starts == 1);
        audio[0].input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, 1),
        });
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(events.length, oldCount);
        audio[1].input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, .5),
        });
        await _until(() => events.length > oldCount);
        expect(
          decodeHostAnalyzerFrame(
            events.lastWhere((e) => e['type'] == 'analyzer_frame'),
          ).peak.first,
          closeTo(-6, .2),
        );
        // Freeze replies: reload must receive names, status and all cached params.
        midi[1].responding = false;
        // Preset transfer data and echoed client writes are not live state.
        midi[1].input.add(
          buildSetParams(midi[1].model.id, [const Adi2Param(13, 1, 77)]).single
            ..[5] = Adi2Cmd.paramsToRemote,
        );
        midi[1].input.add(
          buildSetParams(midi[1].model.id, [
            const Adi2Param(3, OutIdx.volume, -999),
          ]).single,
        );
        await Future<void>.delayed(Duration.zero);
        client.disconnect();
        state.clear();
        client = newClient();
        await client.connect(credentials);
        await _until(() => complete(1));
        expect(client.selectedDevice, ids[1]);
        expectOnly(1);
        expect(
          state
              .whereType<Adi2ParamsMessage>()
              .expand((m) => m.params)
              .any((p) => p.address >= Adi2Addr.presetEqL),
          isFalse,
        );
        final reloadedFrames = <Map<String, dynamic>>[];
        subscriptions.add(
          client.analyzerEvents.stream.listen(reloadedFrames.add),
        );
        client.send('analyzer_start', {'bandResolution': 3});
        await _until(() => audio[1].starts == 2);
        audio[1].input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, .25),
        });
        await _until(
          () => reloadedFrames.any((e) => e['type'] == 'analyzer_frame'),
        );
        expect(
          decodeHostAnalyzerFrame(
            reloadedFrames.lastWhere((e) => e['type'] == 'analyzer_frame'),
          ).peak.first,
          closeTo(-12, .2),
        );
        final revision = client.deviceRevision;
        for (var i = 0; i < 4; i++) {
          server.describeDevice(ids[0], 'ADI-2 Pro ...01');
          await Future<void>.delayed(Duration.zero);
          expect(client.selectedDevice, ids[1]);
          expect(client.deviceRevision, revision);
        }
        client.disconnect();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'host_device_choice_v1.round65-host',
          'obsolete-id',
        );
        state.clear();
        client = newClient();
        await client.connect(credentials);
        expect(client.needsDeviceSelection, isTrue);
        expect(client.selectedDevice, isNull);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(state, isEmpty);
        final log = HostLog.file!.readAsStringSync();
        // Browser pairing deliberately uses the canonical name "Browser".
        final clientName = browser ? 'Browser' : 'Round65 client';
        for (final label in ['ADI-2 Pro ...01', 'ADI-2/4 Pro ...02']) {
          expect(
            log,
            contains(
              'Client $clientName: Geraet $label gewaehlt; '
              'Vollstand gesendet: ja',
            ),
          );
        }
        expect(log, isNot(contains('99000001')));
        expect(log, isNot(contains('99000002')));
      },
    );
  }
}
