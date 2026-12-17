import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_host/browser_certificate.dart';
import 'package:adi2_host/browser_mdns.dart';
import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_device_startup.dart';
import 'package:adi2_host/host_preferences.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analyzer_capture_fake.dart';
import 'mdns_socket_fake.dart';

class _Midi implements HostMidiPort {
  var opens = 0;
  final sent = <Uint8List>[];
  @override
  Stream<Uint8List> get packets => const Stream.empty();
  @override
  Future<String> open() async {
    opens++;
    return 'ADI-2 DAC';
  }

  @override
  Future<void> close() async {}
  @override
  void send(Uint8List data) => sent.add(Uint8List.fromList(data));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [1, 2]) {
    test(
      'network starts before choice and survives device changes: $count',
      () async {
        SharedPreferences.setMockInitialValues({});
        final startup = HostDeviceStartup(
          HostPreferences(
            await SharedPreferences.getInstance(),
            platform: 'macos',
          ),
        );
        final pairing = HostPairing();
        final midi = _Midi();
        final secondaryMidi = _Midi();
        final captures = <FakeAnalyzerCapture>[];
        HostServer runtime(HostMidiPort port) {
          final capture = FakeAnalyzerCapture();
          captures.add(capture);
          return HostServer(
            id: 'host',
            name: 'Test host',
            pairing: pairing,
            midi: port,
            persist: () async {},
            analyzer: HostAnalyzer(capture: capture),
          );
        }

        final server = runtime(midi);
        final dir = await Directory.systemTemp.createTemp(
          'adi2-network-startup-',
        );
        final socket = FakeMdnsSocket();
        final mdns = BrowserMdns(
          socketFactory: () async => socket,
          interfaceLister: () async => [
            FakeMdnsInterface([InternetAddress.loopbackIPv4]),
          ],
        );
        final clients = <HostClient>[];
        addTearDown(() async {
          for (final client in clients) {
            client.dispose();
          }
          await server.stop();
          for (final capture in captures) {
            await capture.input.close();
          }
          await dir.delete(recursive: true);
        });
        // Same order as main(): network services first, fleet discovery second.
        await server.start(address: InternetAddress.loopbackIPv4, port: 0);
        await server.setBrowserEnabled(
          true,
          addresses: [InternetAddress.loopbackIPv4],
          port: 0,
          testLoopback: true,
          certificate: BrowserCertificate(dir),
          mdnsFactory: () => mdns,
          assetLoader: () async => {
            'index.html': Uint8List(1),
            'main.dart.js': Uint8List(1),
          },
        );
        expect(server.port, isNonZero);
        expect(server.browserEnabled, isTrue);
        expect(server.browserName, 'adi2-host.local');
        expect(socket.closed, isFalse);
        server.describeDevice('a', 'ADI-2 DAC A');
        if (count == 2) {
          server.addDevice(
            runtime(secondaryMidi)..describeDevice('b', 'ADI-2 DAC B'),
          );
        }
        startup.updateDevices([
          for (final device in server.deviceList) device['id'] as String,
        ]);
        expect(startup.needsChoice, count == 2);
        if (count == 2) expect(startup.selectedDevice, isNull);
        final browserPort = server.browserPort;
        Future<WebSocket> connect(Uri uri) => WebSocket.connect(
          uri.toString(),
          headers: {'Origin': 'http://127.0.0.1:$browserPort'},
        );
        final endpoint = HostEndpoint(
          id: 'host',
          name: 'Test host',
          address: '127.0.0.1',
          port: browserPort,
        );
        final credentials = await HostClient.pair(
          endpoint,
          pairing.issue(browser: true),
          'Browser',
          connectSocket: connect,
        );
        final client = HostClient(connectSocket: connect);
        clients.add(client);
        await client.connect(credentials);
        expect(client.devices, hasLength(count));
        expect(client.needsDeviceSelection, count == 2);
        if (count == 2) {
          expect(client.selectedDevice, isNull);
          expect(startup.selectedDevice, isNull);
          // Authentication opens the legacy default route. It is not a user
          // choice; the client must still block writes until selection.
          expect(midi.opens, 1);
          expect(secondaryMidi.opens, 0);
          expect(client.deviceConnected, isFalse);
          final write = buildSetParams(0x72, [
            const Adi2Param(3, OutIdx.balance, 8),
          ]).single;
          client.sendMidi(write);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(midi.sent, isNot(contains(equals(write))));
          expect(secondaryMidi.sent, isEmpty);
          client.selectDevice('b');
          for (var n = 0; n < 100 && client.deviceChanging; n++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(client.selectedDevice, 'b');
          expect(client.deviceChanging, isFalse);
          expect(client.deviceConnected, isTrue);
          expect(secondaryMidi.opens, 1);
          client.sendMidi(write);
          for (
            var n = 0;
            n < 100 &&
                !secondaryMidi.sent.any((bytes) => listEquals(bytes, write));
            n++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(secondaryMidi.sent, contains(equals(write)));
          expect(midi.sent, isNot(contains(equals(write))));
        } else {
          expect(client.selectedDevice, 'a');
          expect(client.deviceConnected, isTrue);
          expect(midi.opens, 1);
        }
        await server.switchDevice(() async {});
        expect(server.browserPort, browserPort);
        expect(server.browserName, 'adi2-host.local');
        expect(socket.closed, isFalse);
        final before = socket.sent.length;
        socket.incoming.add(
          Datagram(
            mdnsPacket('adi2-host.local', [], probe: true),
            InternetAddress.loopbackIPv4,
            5353,
          ),
        );
        socket.events.add(RawSocketEvent.read);
        await Future<void>.delayed(Duration.zero);
        expect(socket.sent.length, before + 1);
      },
    );
  }
}
