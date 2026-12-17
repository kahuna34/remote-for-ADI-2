// Run on both the VM and JavaScript: flutter test --platform chrome
// test/host_browser_session_test.dart
import 'dart:async';
import 'dart:convert';

import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/host/host_socket.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';
const _devices = [
  {'id': 'pro', 'label': 'ADI-2 Pro ...01', 'connected': true},
  {'id': 'pro4', 'label': 'ADI-2/4 Pro ...02', 'connected': true},
];

// Uses the conditional transport interface so this regression actually runs
// in JavaScript. A dart:io fake would hide unsupported Uint64 accessors.
class _Socket extends Stream<dynamic> implements WebSocket {
  _Socket(this.credentials);
  final HostCredentials credentials;
  final input = StreamController<dynamic>();
  final received = <Map<String, dynamic>>[];
  late HostEnvelope envelope;
  String route = 'pro';
  int epoch = 1, closes = 0;
  bool analyzing = false;

  void hello() => input.add(
    jsonEncode({
      'type': 'hello',
      'hostId': credentials.host.id,
      'challenge': 'browser-session-test',
    }),
  );

  void emit(String type, Map<String, dynamic> data) =>
      input.add(envelope.seal(type, data));

  void state() {
    final model = route == 'pro' ? Adi2Model.pro : Adi2Model.pro4;
    for (final bytes in buildSetParams(model.id, [
      Adi2Param(3, OutIdx.volume, route == 'pro' ? -100 : -200),
      Adi2Param(3, OutIdx.balance, route == 'pro' ? 1 : 2),
    ])) {
      emit('midi', {
        'targetDevice': route,
        'deviceEpoch': epoch,
        'data': base64Encode(bytes..[5] = Adi2Cmd.paramsToRemote),
      });
    }
  }

  void tick(int step) {
    emit('alive', {});
    emit('devices', {
      'devices': step.isEven ? _devices : _devices.reversed.toList(),
      'selectedDevice': route,
    });
    state();
    if (analyzing) {
      final level = route == 'pro' ? -20.0 : -6.0;
      emit('analyzer_frame', {
        'targetDevice': route,
        'deviceEpoch': epoch,
        ...encodeHostAnalyzerFrame(
          AnalyzerFrame(
            sampleRate: 48000,
            spectrumBinHz: 50,
            spectrum: const [.1, .1],
            peak: [level, level],
            rms: [level - 3, level - 3],
            clipped: const [false, false],
            seconds: .1,
            bandLevels: List.filled(AnalyzerBandResolution.third.count, level),
          ),
        ),
      });
    }
  }

  @override
  void add(dynamic frame) {
    final message = decodeHostMessage(frame);
    if (message['type'] == 'auth') {
      final context = authContext(
        credentials.host.id,
        credentials.deviceId,
        'browser-session-test',
        message['nonce'] as String,
      );
      route = message['targetDevice'] as String? ?? 'pro';
      envelope = HostEnvelope(
        sessionKey(credentials.key, context),
        outgoing: 'server',
        incoming: 'client',
      );
      input.add(
        jsonEncode({
          'type': 'authenticated',
          'deviceName': 'ADI-2',
          'deviceEpoch': epoch,
          'devices': _devices,
          'selectedDevice': route,
          'deviceStateVersion': 1,
          'analyzerVersion': 1,
          'alive': true,
          'proof': hostMac(credentials.key, ['server', ...context]),
        }),
      );
      return;
    }
    final data = envelope.open(message);
    received.add(data);
    if (data['type'] == 'select_device') {
      route = data['targetDevice'] as String;
      analyzing = false;
      epoch++;
      emit('device_changing', {'deviceEpoch': epoch});
      emit('device_changed', {
        'selectedDevice': route,
        'deviceEpoch': epoch,
        'deviceName': 'ADI-2',
      });
    }
    if (data['type'] == 'device_state') state();
    if (data['type'] == 'analyzer_start') {
      analyzing = true;
      emit('analyzer_metadata', {
        'targetDevice': route,
        'deviceEpoch': epoch,
        'sampleRate': 48000,
      });
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closes++;
    unawaited(input.close());
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => input.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Controller extends Adi2Controller {
  _Controller(HostClient client, HostCredentials credentials)
    : super(host: client, windowHost: credentials);
  @override
  Future<void> requestPresetNames() async {}
}

void main() {
  test('encrypted envelopes match native wire fixtures in both directions', () {
    // Independent RFC 8439 reference, including native little-endian nonce.
    final receiver = HostEnvelope(_key, outgoing: 'client', incoming: 'server');
    expect(
      receiver.open({
        'type': 'analyzer_error',
        'seq': 1,
        'body': 'XmgUvpby4gmyr6Po3hQJsDvuESExapcCsb5Te1N7',
        'mac': 'QhO8ts8tSWg9wBnd1CvqkeT2ceE-iQV0IF727F1etTI=',
      })['code'],
      'analyzer_permission',
    );
    final sender = HostEnvelope(_key, outgoing: 'client', incoming: 'server');
    final message = decodeHostMessage(
      sender.seal('analyzer_start', {'bandResolution': 3}),
    );
    expect(message['body'], 'RoH7YajNredYW0CbjdPChK6SfJQ=');
    expect(message['mac'], 'qgA_EzjvRYsMq1oBnTe5oaR3yyLd3vuGNR7eOB6UVek=');
  });

  for (final saved in [false, true]) {
    testWidgets('two devices stay on one socket for 10 s; saved=$saved', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        if (saved) 'host_device_choice_v1.session-host': 'pro',
      });
      const credentials = HostCredentials(
        HostEndpoint(
          id: 'session-host',
          name: 'Test',
          address: 'localhost',
          port: 47321,
        ),
        'test-client',
        _key,
      );
      final sockets = <_Socket>[];
      final client = HostClient(
        connectSocket: (_) async {
          final socket = _Socket(credentials)..hello();
          sockets.add(socket);
          return socket;
        },
      );
      final ctrl = _Controller(client, credentials);
      final frames = <Map<String, dynamic>>[];
      final sub = client.analyzerEvents.stream.listen((event) {
        if (event['type'] == 'analyzer_frame') frames.add(event);
      });
      // Await cancellation outside the widget test's FakeAsync zone. Its
      // cached completed Future can otherwise resume on the real event loop
      // and leave the following pump waiting for fake microtasks forever.
      addTearDown(sub.cancel);
      try {
        await ctrl.start();
        await tester.pump();
        if (!saved) {
          expect(client.needsDeviceSelection, isTrue);
          client.selectDevice('pro');
          await tester.pump();
        }
        client.send('analyzer_start', {'bandResolution': 3});
        await tester.pump();
        for (var step = 0; step < 100; step++) {
          // A deliberate switch must keep this same authenticated socket.
          if (step == 50) {
            client.selectDevice('pro4');
            expect(ctrl.confirmedValue(3, OutIdx.volume), isNull);
            await tester.pump();
            client.send('analyzer_start', {'bandResolution': 3});
            await tester.pump();
          }
          sockets.single.tick(step);
          await tester.pump(const Duration(milliseconds: 100));
          final first = step < 50;
          expect(client.connected, isTrue);
          expect(client.error, isNull);
          expect(client.selectedDevice, first ? 'pro' : 'pro4');
          expect(ctrl.confirmedValue(3, OutIdx.volume), first ? -100 : -200);
          expect(frames, hasLength(step + 1));
          expect(frames.last['targetDevice'], client.selectedDevice);
          expect(
            decodeHostAnalyzerFrame(frames.last).peak.first,
            closeTo(first ? -20 : -6, .2),
          );
          expect(sockets, hasLength(1));
          expect(sockets.single.closes, 0);
        }
        expect(
          sockets.single.received.where((d) => d['type'] == 'heartbeat').length,
          greaterThan(25),
        );
        expect(
          sockets.single.received.where((d) => d['type'] == 'select_device'),
          hasLength(saved ? 1 : 2),
        );
      } finally {
        ctrl.dispose();
        await tester.pump(const Duration(seconds: 1));
      }
    });
  }
}
