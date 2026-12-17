import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:flutter_test/flutter_test.dart';

import 'analyzer_capture_fake.dart';

class _Midi implements HostMidiPort {
  @override
  Stream<Uint8List> get packets => const Stream.empty();
  @override
  Future<String> open() async => throw StateError('Unexpected MIDI open');
  @override
  Future<void> close() async {}
  @override
  void send(Uint8List bytes) => throw StateError('Unexpected MIDI send');
}

void main() {
  // Keep real TCP/HTTP checks separate from the controller tests: initializing
  // TestWidgetsFlutterBinding replaces HttpClient with a mock returning 400.
  test('Belegter TCP-Port erhält einen erreichbaren Ausweichport', () async {
    final capture = FakeAnalyzerCapture();
    addTearDown(capture.input.close);
    final server = HostServer(
      id: 'host',
      name: 'Computer',
      pairing: HostPairing(),
      midi: _Midi(),
      persist: () async {},
      analyzer: HostAnalyzer(capture: capture),
    );
    addTearDown(server.stop);
    final occupied = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => occupied.close(force: true));
    await server.start(
      address: InternetAddress.loopbackIPv4,
      port: occupied.port,
    );
    expect(server.port, greaterThan(0));
    expect(server.port, isNot(occupied.port));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(
      Uri(
        scheme: 'http',
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
        path: '/missing',
      ),
    );
    final response = await request.close();
    expect(response.statusCode, HttpStatus.notFound);
    await response.drain<void>();
  });
}
