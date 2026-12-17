import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_typography.dart';

const _pro = {'id': 'pro', 'label': 'ADI-2 Pro ...01', 'connected': true};
const _dac = {'id': 'dac', 'label': 'ADI-2 DAC ...02', 'connected': true};

/// Authenticated protocol fixture: list order and the host's default route can
/// change independently of the client's deliberate choice.
class _Socket extends Stream<dynamic> implements WebSocket {
  _Socket(this.credentials, this.rows, {this.withState = false});
  final bool withState;
  final HostCredentials credentials;
  final List<Map<String, Object>>? rows;
  final input = StreamController<dynamic>();
  final received = <Map<String, dynamic>>[];
  late HostEnvelope envelope;
  String route = 'pro';
  int epoch = 1;

  void state() {
    final model = route == 'pro' ? Adi2Model.pro : Adi2Model.dac;
    for (final bytes in buildSetParams(model.id, [
      Adi2Param(3, OutIdx.volume, route == 'pro' ? -100 : -200),
      Adi2Param(3, OutIdx.balance, route == 'pro' ? 1 : 2),
      const Adi2Param(3, OutIdx.loopback, 1),
      const Adi2Param(3, OutIdx.source, 5),
      const Adi2Param(3, OutIdx.refLevel, 2),
    ])) {
      emit('midi', {
        'targetDevice': route,
        'deviceEpoch': epoch,
        'data': base64Encode(bytes..[5] = Adi2Cmd.paramsToRemote),
      });
    }
  }

  void hello() => input.add(
    jsonEncode({
      'type': 'hello',
      'hostId': credentials.host.id,
      'challenge': 'test-challenge',
    }),
  );

  void emit(String type, Map<String, dynamic> data) =>
      input.add(envelope.seal(type, data));

  @override
  void add(dynamic frame) {
    final message = decodeHostMessage(frame);
    if (message['type'] == 'auth') {
      final context = authContext(
        credentials.host.id,
        credentials.deviceId,
        'test-challenge',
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
          'deviceEpoch': 1,
          if (rows != null) 'devices': rows,
          'selectedDevice': route,
          if (withState) ...{'deviceStateVersion': 1, 'analyzerVersion': 1},
          'proof': hostMac(credentials.key, ['server', ...context]),
        }),
      );
      return;
    }
    final data = envelope.open(message);
    received.add(data);
    if (data['type'] == 'select_device') {
      route = data['targetDevice'] as String;
      epoch++;
      emit('device_changed', {
        'selectedDevice': route,
        'deviceEpoch': epoch,
        'deviceName': 'ADI-2',
      });
    }
    if (data['type'] == 'device_state' && withState) state();
    if (data['type'] == 'analyzer_start' && withState) {
      emit('analyzer_frame', {
        'targetDevice': route,
        'deviceEpoch': epoch,
        ...encodeHostAnalyzerFrame(
          AnalyzerFrame(
            sampleRate: 48000,
            spectrumBinHz: 50,
            spectrum: const [.1, .1],
            peak: const [-20, -20],
            rms: const [-23, -23],
            clipped: const [false, false],
            seconds: .02,
            bandLevels: List.filled(AnalyzerBandResolution.third.count, -20),
          ),
        ),
      });
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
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
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadDesktopFonts);
  late _Socket socket;
  late HostClient client;
  late HostCredentials credentials;
  List<Map<String, Object>>? rows;
  bool withState = false;
  bool controllerOwnsClient = false;

  Future<void> settle() => Future<void>.delayed(Duration.zero);
  HostClient makeClient() => HostClient(
    connectSocket: (_) async {
      socket = _Socket(credentials, rows, withState: withState)..hello();
      return socket;
    },
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    credentials = HostCredentials(
      const HostEndpoint(
        id: 'test-host',
        name: 'Test',
        address: '127.0.0.1',
        port: 47321,
      ),
      'test-client',
      randomToken(),
    );
    rows = [_pro, _dac];
    withState = false;
    controllerOwnsClient = false;
    client = makeClient();
  });
  tearDown(() {
    if (!controllerOwnsClient) client.dispose();
  });

  test(
    'two devices wait for a tap despite alternating lists and status',
    () async {
      await client.connect(credentials);
      expect(client.needsDeviceSelection, isTrue);
      expect(client.selectedDevice, isNull);
      expect(client.devices.map((d) => d.id), ['dac', 'pro']);
      final packets = <Uint8List>[];
      final sub = client.packets.stream.listen(packets.add);
      addTearDown(sub.cancel);
      for (var i = 0; i < 8; i++) {
        socket.emit('devices', {
          'devices': i.isEven ? [_dac, _pro] : [_pro, _dac],
          'selectedDevice': i.isEven ? 'dac' : 'pro',
        });
        socket.emit('device_changed', {
          'selectedDevice': i.isEven ? 'dac' : 'pro',
          'deviceName': 'ADI-2',
          'deviceEpoch': i + 2,
        });
        socket.emit('midi', {
          'data': base64Encode([0xf0, 0xf7]),
        });
        await settle();
        client.sendMidi(Uint8List.fromList([0xf0, 0xf7]));
        client.send('midi', {
          'data': base64Encode([0xf0, 0xf7]),
        });
        expect(client.needsDeviceSelection, isTrue);
        expect(client.deviceConnected, isFalse);
        expect(client.devices.map((d) => d.id), ['dac', 'pro']);
      }
      await settle();
      expect(packets, isEmpty);
      expect(
        socket.received.where(
          (d) => d['type'] == 'select_device' || d['type'] == 'midi',
        ),
        isEmpty,
      );
    },
  );

  test(
    'choice persists across new clients and is scoped to the host',
    () async {
      await client.connect(credentials);
      client.selectDevice('dac');
      expect(client.deviceChanging, isTrue);
      client.sendMidi(Uint8List.fromList([1]));
      await settle();
      expect(client.selectedDevice, 'dac');
      expect(client.deviceChanging, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('host_device_choice_v1.test-host'), 'dac');
      client.dispose();
      client = makeClient();
      await client.connect(credentials);
      expect(client.selectedDevice, 'dac');
      expect(client.needsDeviceSelection, isFalse);
      expect(
        socket.received.where((d) => d['type'] == 'select_device'),
        isEmpty,
      );
      credentials = HostCredentials(
        const HostEndpoint(
          id: 'another-host',
          name: 'Other',
          address: '127.0.0.1',
          port: 47321,
        ),
        'test-client',
        randomToken(),
      );
      await client.connect(credentials);
      expect(client.needsDeviceSelection, isTrue);
    },
  );

  test(
    'missing or disconnected saved device shows choice even with one remaining',
    () async {
      await client.connect(credentials);
      client.selectDevice('dac');
      await settle();
      for (final list in [
        [
          _pro,
          {..._dac, 'connected': false},
        ],
        [_pro],
      ]) {
        socket.emit('devices', {'devices': list, 'selectedDevice': 'pro'});
        await settle();
        expect(client.needsDeviceSelection, isTrue);
        expect(client.selectedDevice, isNull);
        client.sendMidi(Uint8List.fromList([1]));
      }
      await settle();
      expect(socket.received.where((d) => d['type'] == 'midi'), isEmpty);
      rows = [_pro];
      await client.connect(credentials);
      expect(client.needsDeviceSelection, isTrue);
    },
  );

  test(
    'single device is immediate and stays selected when a second arrives',
    () async {
      rows = [_pro];
      await client.connect(credentials);
      expect(client.selectedDevice, 'pro');
      expect(client.needsDeviceSelection, isFalse);
      socket.emit('devices', {
        'devices': [_dac, _pro],
        'selectedDevice': 'pro',
      });
      await settle();
      expect(client.selectedDevice, 'pro');
      client.selectDevice('dac');
      await settle();
      expect(client.selectedDevice, 'dac');
      expect(client.deviceConnected, isTrue);
    },
  );

  test(
    'one connected device is immediate despite a detached known device',
    () async {
      rows = [
        _pro,
        {..._dac, 'connected': false},
      ];
      await client.connect(credentials);
      expect(client.selectedDevice, 'pro');
      expect(client.needsDeviceSelection, isFalse);
    },
  );

  test('old host without a list keeps MIDI behavior', () async {
    rows = null;
    await client.connect(credentials);
    expect(client.needsDeviceSelection, isFalse);
    expect(client.deviceConnected, isTrue);
    client.sendMidi(Uint8List.fromList([1]));
    await settle();
    expect(socket.received.where((d) => d['type'] == 'midi'), hasLength(1));
  });

  test('Round 65: tagged MIDI and analyzer events reject another route or old epoch', () async {
    withState = true;
    await client.connect(credentials);
    client.selectDevice('pro');
    await settle();
    final packets = <Uint8List>[];
    final events = <Map<String, dynamic>>[];
    final midiSub = client.packets.stream.listen(packets.add);
    final analyzerSub = client.analyzerEvents.stream.listen(events.add);
    addTearDown(midiSub.cancel);
    addTearDown(analyzerSub.cancel);
    for (final tag in [
      {'targetDevice': 'dac', 'deviceEpoch': socket.epoch},
      {'targetDevice': 'pro', 'deviceEpoch': socket.epoch - 1},
    ]) {
      socket.emit('midi', {
        ...tag,
        'data': base64Encode([0xf0, 0xf7]),
      });
      for (final type in [
        'analyzer_frame',
        'analyzer_metadata',
        'analyzer_error',
      ]) {
        socket.emit(type, tag);
      }
    }
    await settle();
    expect(packets, isEmpty);
    expect(events, isEmpty);
    socket.state();
    client.send('analyzer_start');
    await settle();
    expect(packets, isNotEmpty);
    expect(events, hasLength(1));
    expect(client.analyzerFramesReceived, 1);
  });

  for (final desktop in [true, false]) {
    testWidgets(
      'Round 65: live device state through desktop=$desktop selection and reload',
      (tester) async {
        withState = true;
        controllerOwnsClient = true;
        await AppSettings.instance.load(reload: true);
        await AppSettings.instance.setDesktopDesign(desktop);
        AppLang.instance.language = AppLanguage.de;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = desktop
            ? const Size(1440, 900)
            : const Size(390, 844);
        addTearDown(tester.view.reset);
        var ctrl = _Controller(client, credentials);
        final np = NowPlaying(hostOnly: true);
        Future<void> show() => tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            builder: (context, child) => DesktopCompactScale(child: child!),
            home: HomePage(ctrl: ctrl, np: np, updatesReady: false),
          ),
        );
        // Dispose inside the test body: binding timer checks run before
        // addTearDown, and HomePage does not own this controller.
        try {
          await ctrl.start();
          await show();
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('host-device-card-pro')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const ValueKey('host-device-card-pro')));
          await tester.pumpAndSettle();
          expect(client.selectedDevice, 'pro');
          expect(ctrl.confirmedValue(3, OutIdx.volume), -100);
          expect(ctrl.confirmedValue(3, OutIdx.balance), 1);
          expect(tester.takeException(), isNull);
          final button = find.byKey(
            ValueKey(
              desktop ? 'desktop-device-menu-button' : 'host-device-choice',
            ),
          );
          await tester.tap(button);
          await tester.pumpAndSettle();
          await tester.tap(
            desktop
                ? find.text('ADI-2 DAC ...02 · ${tr('Verbunden')}').last
                : find.byWidgetPredicate(
                    (widget) =>
                        widget is CheckedPopupMenuItem<String> &&
                        widget.value == 'dac',
                  ),
          );
          await tester.pumpAndSettle();
          expect(client.selectedDevice, 'dac');
          expect(ctrl.confirmedValue(3, OutIdx.volume), -200);
          expect(ctrl.confirmedValue(3, OutIdx.balance), 2);
          for (var i = 0; i < 4; i++) {
            socket.emit('devices', {
              'devices': i.isEven ? [_pro, _dac] : [_dac, _pro],
              'selectedDevice': 'dac',
            });
            await tester.pump();
            expect(client.selectedDevice, 'dac');
            expect(ctrl.confirmedValue(3, OutIdx.balance), 2);
          }
          // Recreate both transport and controller, as on a browser page reload.
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
          ctrl.dispose();
          client = makeClient();
          ctrl = _Controller(client, credentials);
          await ctrl.start();
          await show();
          await tester.pumpAndSettle();
          expect(client.selectedDevice, 'dac');
          expect(ctrl.confirmedValue(3, OutIdx.balance), 2);
          expect(
            find.byKey(const ValueKey('host-device-card-pro')),
            findsNothing,
          );
          // A stale saved choice returns to the real start page.
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
          ctrl.dispose();
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('host_device_choice_v1.test-host', 'obsolete');
          client = makeClient();
          ctrl = _Controller(client, credentials);
          await ctrl.start();
          await show();
          await tester.pumpAndSettle();
          expect(client.needsDeviceSelection, isTrue);
          expect(ctrl.confirmedValue(3, OutIdx.volume), isNull);
          expect(
            find.byKey(const ValueKey('host-device-card-pro')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          ctrl.dispose();
          np.dispose();
          await tester.pump(const Duration(seconds: 1));
        }
      },
      variant: TargetPlatformVariant.only(
        desktop ? TargetPlatform.linux : TargetPlatform.android,
      ),
    );
  }
}
