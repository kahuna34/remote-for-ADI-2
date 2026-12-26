import 'linux_audio_rate_fake.dart';

import 'package:adi2_host/linux_audio_rate.dart';

import 'host_socket_fake.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_player.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/analyzer_controller.dart';

import 'analyzer_capture_fake.dart';
import 'hotplug_midi_fake.dart';

import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter/foundation.dart'
    show listEquals, TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';

typedef _Socket = FakeHostSocket;

class _Midi implements HostMidiPort {
  _Midi({this.name = 'ADI-2 Pro (56010042)'});
  final String name;
  void Function(Uint8List)? onSend;
  int opens = 0, closes = 0;
  bool missing = false;
  Completer<void>? opening;
  final sent = <Uint8List>[];
  final responses = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> get packets => responses.stream;
  @override
  Future<String> open() async {
    opens++;
    if (opening != null) await opening!.future;
    if (missing) throw const HostUsbException('usb_missing');
    return name;
  }

  @override
  Future<void> close() async {
    closes++;
  }

  @override
  void send(Uint8List bytes) {
    sent.add(bytes);
    onSend?.call(bytes);
  }
}

class _PlayerSource implements HostPlayerSource {
  final commands = <String>[];
  @override
  Future<NowPlayingInfo> read() async => const NowPlayingInfo(
    title: 'Host track',
    artist: 'Artist',
    app: 'Music',
    playing: true,
  );
  @override
  Future<void> command(String command) async {
    commands.add(command);
  }
}

class _FaultyAnalyzer extends HostAnalyzer {
  _FaultyAnalyzer(HostAnalyzerCapture capture) : super(capture: capture);
  bool failStop = false, failRestart = false;
  HostAnalyzerSend? output;

  @override
  Future<void> start(
    Object client,
    AnalyzerBandResolution resolution,
    HostAnalyzerSend send, {
    int version = 1,
    bool bars = false,
    bool levelsOnly = false,
    int? fps,
    double minFrequency = 16,
    bool dcBand = true,
    int sourcePair = 0,
  }) {
    output = send;
    return super.start(client, resolution, send, version: version);
  }

  @override
  Future<void> stop(Object client) async {
    if (failStop) throw StateError('worker unavailable');
    await super.stop(client);
  }

  @override
  Future<void> restart() async {
    if (failRestart) throw StateError('worker unavailable');
    await super.restart();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HostServer server;
  late _PlayerSource playerSource;
  late FakeAnalyzerCapture capture;
  late HostPairing pairing;
  late _Midi midi;
  late HostEndpoint endpoint;
  bool loopback = false;
  bool browser = false;
  Future<WebSocket> connectSocket(Uri uri) async {
    final client = _Socket(), host = _Socket();
    client.peer = host;
    host.peer = client;
    server.accept(host, loopback: loopback, browser: browser);
    return client;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    loopback = false;
    browser = false;
    midi = _Midi();
    capture = FakeAnalyzerCapture();
    pairing = HostPairing();
    playerSource = _PlayerSource();
    server = HostServer(
      id: 'host',
      name: 'Computer',
      pairing: pairing,
      midi: midi,
      persist: () async {},
      analyzer: HostAnalyzer(capture: capture),
      player: HostPlayer(source: playerSource),
      closeDelay: const Duration(milliseconds: 30),
    );
    endpoint = HostEndpoint(
      id: 'host',
      name: 'Computer',
      address: '127.0.0.1',
      port: hostDefaultPort,
    );
  });
  tearDown(() async {
    await server.stop();
    await midi.responses.close();
    await capture.input.close();
  });

  Future<HostCredentials> pair([String name = 'Handy']) => HostClient.pair(
    endpoint,
    pairing.issue(browser: browser),
    name,
    connectSocket: connectSocket,
  );

  HostServer addDac(_Midi port, FakeAnalyzerCapture audio) {
    server.describeDevice('pro', 'ADI-2 Pro ...01');
    final runtime = HostServer(
      id: server.id,
      name: server.name,
      pairing: pairing,
      midi: port,
      persist: server.persist,
      player: server.player,
      analyzer: HostAnalyzer(capture: audio),
    )..describeDevice('dac', 'ADI-2 DAC ...02');
    server.addDevice(runtime);
    addTearDown(() async {
      await port.responses.close();
      await audio.input.close();
    });
    return runtime;
  }

  for (final statusDelay in [1000, 1700]) {
    test('Round 72: first complete response and status arrive within five seconds '
        '(status after $statusDelay ms)', () async {
      final timers = <Timer>[];
      Timer? statusTimer, presetTimer;
      // A new request aborts the remaining response, as on the physical ADI-2.
      midi.onSend = (bytes) {
        if (bytes[5] != Adi2Cmd.request) return;
        for (final timer in timers) {
          timer.cancel();
        }
        timers.clear();
        statusTimer?.cancel();
        if (bytes[4] != 0x72 || bytes[6] != 9) return;
        for (final (delay, param) in [
          (40, const Adi2Param(3, OutIdx.volume, -300)),
          (450, const Adi2Param(3, OutIdx.dim, 0)),
          (700, const Adi2Param(11, 25, 1000)),
        ]) {
          timers.add(
            Timer(Duration(milliseconds: delay), () {
              midi.responses.add(
                buildSetParams(0x72, [param]).single
                  ..[5] = Adi2Cmd.paramsToRemote,
              );
            }),
          );
        }
        // Some devices start the one-second silence after the last block
        // (700 ms), others after the request. Both must fit the startup budget.
        statusTimer = Timer(Duration(milliseconds: statusDelay), () {
          midi.responses.add(
            Uint8List.fromList([
              0xf0,
              ...rmeVendor,
              0x72,
              Adi2Cmd.status,
              ...List<int>.filled(13, 0),
              0xf7,
            ]),
          );
        });
      };
      final client = HostClient(connectSocket: connectSocket);
      final received = <Adi2Message>[];
      final subscription = client.packets.stream.listen((bytes) {
        final message = parseSysex(bytes);
        if (message != null) received.add(message);
      });
      try {
        await client.connect(await pair());
        client.sendMidi(buildRequestAll(0x72));
        presetTimer = Timer(const Duration(milliseconds: 600), () {
          client.sendMidi(buildRequestEqPreset(0x72, 3));
        });
        await Future<void>.delayed(const Duration(milliseconds: 4500));
        final keys = received
            .whereType<Adi2ParamsMessage>()
            .expand((m) => m.params)
            .map((p) => p.key)
            .toSet();
        expect(
          keys,
          containsAll([
            3 << 8 | OutIdx.volume,
            3 << 8 | OutIdx.dim,
            11 << 8 | 25,
          ]),
        );
        expect(received.whereType<Adi2StatusMessage>(), isNotEmpty);
        expect(client.connected, isTrue);
      } finally {
        midi.onSend = null;
        presetTimer?.cancel();
        for (final timer in timers) {
          timer.cancel();
        }
        statusTimer?.cancel();
        await subscription.cancel();
        client.dispose();
      }
    });
  }

  test('Round 70: host Link state reaches browser, app, desktop and late joiners per device', () async {
    final dac = addDac(
      _Midi(name: 'ADI-2 DAC (99000002)'),
      FakeAnalyzerCapture(),
    );
    final a = HostClient(connectSocket: connectSocket);
    final b = HostClient(connectSocket: connectSocket);
    final lateClient = HostClient(connectSocket: connectSocket);
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    addTearDown(lateClient.dispose);
    final ca = (await pair('Desktop')).forDevice('pro');
    await a.connect(ca);
    // Pair and authenticate through the same endpoint type, as real browsers do.
    browser = true;
    final cb = (await pair('Browser')).forDevice('pro');
    expect(pairing.devices[cb.deviceId]!.browser, isTrue);
    await b.connect(cb);
    browser = false;
    await _until(() => a.linkedOutputs != null && b.linkedOutputs != null);
    b.setVolumeLinked(3, true);
    b.setVolumeLinked(9, true);
    await _until(() => a.linkedOutputs?.length == 2);
    expect(b.linkedOutputs, {3, 9});
    expect(server.linkedOutputs, {3, 9});
    expect(dac.linkedOutputs, isEmpty);
    a.setVolumeLinked(9, false);
    await _until(() => b.linkedOutputs?.length == 1);
    await lateClient.connect((await pair('App')).forDevice('pro'));
    await _until(() => lateClient.linkedOutputs != null);
    expect(lateClient.linkedOutputs, {3});
    final before = a.analyzerRevision;
    await server.restartAnalyzers();
    await _until(() => a.analyzerRevision > before);
    expect(a.selectedDevice, 'pro');
  });

  test('Round 55: Pro and DAC have separate controllers, polling, writes and loopback', () async {
    SharedPreferences.setMockInitialValues({});
    final dacMidi = _Midi(name: 'ADI-2 DAC (99000002)');
    final dacRuntime = addDac(dacMidi, FakeAnalyzerCapture());
    void emulateDevice(_Midi port, int model, int balance, int loopback) {
      final values = <int, int>{
        for (final p in [
          const Adi2Param(3, OutIdx.volume, -500),
          Adi2Param(3, OutIdx.balance, balance),
          Adi2Param(3, OutIdx.loopback, loopback),
          Adi2Param(6, OutIdx.loopback, loopback),
          Adi2Param(9, OutIdx.loopback, loopback),
          if (model == 0x72) const Adi2Param(0, 1, 1),
        ])
          p.key: p.value,
      };
      port.onSend = (bytes) {
        if (bytes[4] != model) return;
        if (bytes[5] == Adi2Cmd.paramsToDevice) {
          final message = parseSysex(bytes) as Adi2ParamsMessage;
          for (final p in message.params) {
            values[p.key] = p.value;
            if (model == 0x71 &&
                p.index == OutIdx.loopback &&
                Adi2Controller.volumeAddresses.contains(p.address)) {
              for (final output in Adi2Controller.volumeAddresses) {
                values[output << 8 | p.index] = p.value;
              }
            }
          }
        } else if (bytes[5] == Adi2Cmd.request) {
          // Poll the current device state, including accepted writes. Fixed
          // startup replies would race with the optimistic controller values.
          port.responses.add(
            buildSetParams(model, [
              for (final entry in values.entries)
                Adi2Param(entry.key >> 8, entry.key & 0xff, entry.value),
            ]).single..[5] = Adi2Cmd.paramsToRemote,
          );
        }
      };
    }

    emulateDevice(midi, 0x72, 1, 5);
    emulateDevice(dacMidi, 0x71, 2, 2);
    final a = HostClient(connectSocket: connectSocket);
    final b = HostClient(connectSocket: connectSocket);
    final pro = Adi2Controller(
      host: a,
      windowHost: (await pair('Pro')).forDevice('pro'),
      windowHostLocal: false,
    );
    final dac = Adi2Controller(
      host: b,
      windowHost: (await pair('DAC')).forDevice('dac'),
      windowHostLocal: false,
    );
    addTearDown(pro.dispose);
    addTearDown(dac.dispose);
    await Future.wait([pro.start(), dac.start()]);
    await _until(
      () =>
          pro.state == ConnState.connected && dac.state == ConnState.connected,
    );
    expect(pro.variant, Adi2Variant.pro);
    expect(dac.variant, Adi2Variant.dac);
    expect(pro.variant!.hasInput, isTrue);
    expect(dac.variant!.hasInput, isFalse);
    expect(pro.value(3, OutIdx.balance), 1);
    expect(dac.value(3, OutIdx.balance), 2);
    expect(pro.value(3, OutIdx.loopback), 5);
    expect(dac.value(3, OutIdx.loopback), 2);
    final writesA = midi.sent
        .where((b) => b[5] == Adi2Cmd.paramsToDevice)
        .length;
    final writesB = dacMidi.sent
        .where((b) => b[5] == Adi2Cmd.paramsToDevice)
        .length;
    pro.set(3, OutIdx.balance, 7);
    dac.set(3, OutIdx.loopback, 3);
    await _until(
      () =>
          midi.sent.where((b) => b[5] == Adi2Cmd.paramsToDevice).length >
              writesA &&
          dacMidi.sent.where((b) => b[5] == Adi2Cmd.paramsToDevice).length >
              writesB,
    );
    final proWrites = midi.sent
        .where((b) => b[5] == Adi2Cmd.paramsToDevice)
        .map(parseSysex)
        .whereType<Adi2ParamsMessage>();
    final dacWrites = dacMidi.sent
        .where((b) => b[5] == Adi2Cmd.paramsToDevice)
        .map(parseSysex)
        .whereType<Adi2ParamsMessage>();
    expect(
      proWrites
          .expand((m) => m.params)
          .any((p) => p.index == OutIdx.balance && p.value == 7),
      isTrue,
    );
    expect(
      proWrites
          .expand((m) => m.params)
          .any((p) => p.index == OutIdx.loopback && p.value == 3),
      isFalse,
    );
    expect(
      dacWrites
          .expand((m) => m.params)
          .any((p) => p.index == OutIdx.loopback && p.value == 3),
      isTrue,
    );
    expect(
      dacWrites
          .expand((m) => m.params)
          .any((p) => p.index == OutIdx.balance && p.value == 7),
      isFalse,
    );
    // Verify actual MIDI readbacks, beyond the optimistic local update.
    await _until(
      () =>
          pro.confirmedValue(3, OutIdx.balance) == 7 &&
          Adi2Controller.volumeAddresses.every(
            (output) => dac.confirmedValue(output, OutIdx.loopback) == 3,
          ),
    );
    expect(pro.confirmedValue(3, OutIdx.balance), 7);
    expect(dac.confirmedValue(3, OutIdx.balance), 2);
    for (final output in Adi2Controller.volumeAddresses) {
      expect(dac.confirmedValue(output, OutIdx.loopback), 3);
      expect(dac.value(output, OutIdx.loopback), 3); // One shared DAC value.
      expect(pro.confirmedValue(output, OutIdx.loopback), 5);
    }
    expect(pro.value(3, OutIdx.loopback), 5);
    expect(identical(server.filter, dacRuntime.filter), isFalse);
    expect(identical(server.analyzer, dacRuntime.analyzer), isFalse);
    final beforeA = midi.sent.where((b) => b[5] == Adi2Cmd.request).length;
    final beforeB = dacMidi.sent.where((b) => b[5] == Adi2Cmd.request).length;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(
      midi.sent.where((b) => b[5] == Adi2Cmd.request).length,
      greaterThan(beforeA),
    );
    expect(
      dacMidi.sent.where((b) => b[5] == Adi2Cmd.request).length,
      greaterThan(beforeB),
    );
  });

  for (final web in [false, true]) {
    test(
      'Round 55: client switch is private, stale writes rejected, browser=$web',
      () async {
        final dacMidi = _Midi(name: 'ADI-2 DAC (99000002)');
        addDac(dacMidi, FakeAnalyzerCapture());
        final observer = HostClient(connectSocket: connectSocket);
        addTearDown(observer.dispose);
        await observer.connect((await pair('Observer')).forDevice('pro'));
        browser = web;
        final credentials = await HostClient.pair(
          endpoint,
          pairing.issue(browser: web),
          'Switcher',
          connectSocket: connectSocket,
        );
        final client = HostClient(connectSocket: connectSocket);
        addTearDown(client.dispose);
        await client.connect(credentials);
        final paired = pairing.devices.keys.toSet();
        expect(client.devices.map((d) => d.id), ['dac', 'pro']);
        expect(client.needsDeviceSelection, isTrue);
        expect(client.selectedDevice, isNull);
        client.sendMidi(
          buildSetParams(0x72, [const Adi2Param(3, OutIdx.balance, 8)]).single,
        );
        // The observer now requests a fresh full state on authentication.
        expect(midi.sent.where((b) => b[5] != Adi2Cmd.request), isEmpty);
        expect(dacMidi.sent, isEmpty);
        final oldRevision = client.deviceRevision;
        client.selectDevice('dac');
        expect(client.deviceChanging, isTrue);
        final stale = buildSetParams(0x72, [
          const Adi2Param(3, OutIdx.balance, 8),
        ]).single;
        client.send('midi', {'data': base64Encode(stale), 'deviceEpoch': 0});
        await _until(
          () => client.selectedDevice == 'dac' && !client.deviceChanging,
        );
        expect(client.selectedDevice, 'dac');
        expect(observer.selectedDevice, 'pro');
        expect(client.connected && observer.connected, isTrue);
        expect(client.deviceRevision, greaterThan(oldRevision));
        expect(pairing.devices.keys.toSet(), paired);
        expect(midi.sent, isNot(contains(equals(stale))));
        expect(dacMidi.sent, isNot(contains(equals(stale))));
        final command = buildSetParams(0x71, [
          const Adi2Param(3, OutIdx.balance, 9),
        ]).single;
        client.sendMidi(command);
        await _until(() => dacMidi.sent.any((b) => listEquals(b, command)));
        expect(dacMidi.sent, contains(equals(command)));
        expect(midi.sent, isNot(contains(equals(command))));
        // A fresh authenticated connection retains this client's device choice.
        client.disconnect();
        await client.connect(credentials);
        expect(client.selectedDevice, 'dac');
      },
    );
  }

  test(
    'Round 55: legacy authentication without selection uses first device',
    () async {
      final dacMidi = _Midi(name: 'ADI-2 DAC (99000002)');
      addDac(dacMidi, FakeAnalyzerCapture());
      final credentials = await pair('Legacy');
      final client = HostClient(
        connectSocket: (uri) async {
          final socket = await connectSocket(uri) as _Socket;
          socket.transformFrame = (frame) {
            final message = decodeHostMessage(frame);
            if (message['type'] == 'auth') {
              message.remove('deviceSwitchVersion');
              message.remove('deviceSelectionVersion');
              message.remove('targetDevice');
              return jsonEncode(message);
            }
            return frame;
          };
          return socket;
        },
      );
      addTearDown(client.dispose);
      await client.connect(credentials.forDevice('pro'));
      final command = buildSetParams(0x72, [
        const Adi2Param(3, OutIdx.balance, 4),
      ]).single;
      client.send('midi', {'data': base64Encode(command)});
      await _until(() => midi.sent.any((b) => listEquals(b, command)));
      expect(midi.sent, contains(equals(command)));
      expect(dacMidi.sent, isEmpty);
      expect(dacMidi.opens, 0);
    },
  );

  test('Round 55: a remote client can leave a disconnected device without pairing again', () async {
    final runtime = addDac(
      _Midi(name: 'ADI-2 DAC (99000002)'),
      FakeAnalyzerCapture(),
    );
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    final credentials = await pair('Remote');
    await client.connect(credentials);
    client.selectDevice('dac');
    await _until(
      () => client.selectedDevice == 'dac' && !client.deviceChanging,
    );
    runtime.usbLost();
    await _until(() => !client.deviceConnected);
    expect(client.connected, true);
    expect(client.devices.singleWhere((d) => d.id == 'dac').connected, false);
    client.selectDevice('pro');
    await _until(
      () => client.selectedDevice == 'pro' && !client.deviceChanging,
    );
    expect(client.deviceConnected, true);
    expect(client.connected, true);
    expect(pairing.devices.containsKey(credentials.deviceId), true);
  });

  test('Round 54 switch-aware clients without device selection retain USB-loss behavior', () async {
    addDac(_Midi(name: 'ADI-2 DAC (99000002)'), FakeAnalyzerCapture());
    final credentials = await pair('Round54');
    final client = HostClient(
      connectSocket: (uri) async {
        final socket = await connectSocket(uri) as FakeHostSocket;
        socket.transformFrame = (frame) {
          final message = decodeHostMessage(frame);
          if (message['type'] == 'auth') {
            message.remove('deviceSelectionVersion');
            return jsonEncode(message);
          }
          return frame;
        };
        return socket;
      },
    );
    addTearDown(client.dispose);
    await client.connect(credentials.forDevice('pro'));
    expect(client.selectedDevice, 'pro');
    server.usbLost();
    await _until(() => !client.connected);
    expect(client.connected, false);
    expect(client.error, contains('Host getrennt'));
    expect(pairing.devices.containsKey(credentials.deviceId), true);
  });

  test('Round 55: loss/reconnect affects only the selected device and preserves pairing', () async {
    SharedPreferences.setMockInitialValues({});
    final dacMidi = _Midi(name: 'ADI-2 DAC (99000002)');
    final runtime = addDac(dacMidi, FakeAnalyzerCapture());
    final observer = HostClient(connectSocket: connectSocket);
    addTearDown(observer.dispose);
    await observer.connect((await pair('Pro')).forDevice('pro'));
    final credentials = (await pair('DAC')).forDevice('dac');
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    dacMidi.missing = true;
    runtime.usbLost();
    await _until(() => !client.deviceConnected);
    expect(client.connected, isTrue);
    expect(client.deviceConnected, isFalse);
    expect(observer.connected, isTrue);
    expect(server.isMidiOpen, isTrue);
    expect(pairing.devices.containsKey(credentials.deviceId), isTrue);
    await client.connect(credentials);
    expect(client.connected, isTrue);
    expect(client.deviceConnected, isFalse);
    expect(midi.opens, 1);
    dacMidi.missing = false;
    server.setDevicePresent('dac', true);
    await server.reconnectDevices();
    await _until(() => client.deviceConnected);
    expect(client.deviceConnected, isTrue);
    expect(client.selectedDevice, 'dac');
    expect(client.deviceName, 'ADI-2 DAC (99000002)');
    expect(observer.selectedDevice, 'pro');
  });

  test(
    'Round 55: analyzer streams and meters belong to their selected device',
    () async {
      final audio = FakeAnalyzerCapture();
      addDac(_Midi(name: 'ADI-2 DAC (99000002)'), audio);
      final a = HostClient(connectSocket: connectSocket);
      final b = HostClient(connectSocket: connectSocket);
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      await a.connect(await pair('Pro'));
      a.selectDevice('pro');
      await _until(() => a.deviceConnected && !a.deviceChanging);
      await b.connect((await pair('DAC')).forDevice('dac'));
      final framesA = <Map<String, dynamic>>[],
          framesB = <Map<String, dynamic>>[];
      final subA = a.analyzerEvents.stream.listen(framesA.add);
      final subB = b.analyzerEvents.stream.listen(framesB.add);
      addTearDown(subA.cancel);
      addTearDown(subB.cancel);
      a.send('analyzer_start', {'bandResolution': 3});
      b.send('analyzer_start', {'bandResolution': 3});
      await _until(() => capture.starts == 1 && audio.starts == 1);
      capture.input.add({
        'sampleRate': 48000,
        'pcm': List<double>.filled(1600, 0.1),
      });
      audio.input.add({
        'sampleRate': 48000,
        'pcm': List<double>.filled(1600, 0.5),
      });
      await _until(() => framesA.isNotEmpty && framesB.isNotEmpty);
      final peakA = decodeHostAnalyzerFrame(framesA.first).peak.first;
      final peakB = decodeHostAnalyzerFrame(framesB.first).peak.first;
      expect(peakA, closeTo(-20, .2));
      expect(peakB, closeTo(-6, .2));
      a.selectDevice('dac');
      await _until(() => a.selectedDevice == 'dac' && !a.deviceChanging);
      expect(audio.stops, 0); // The other DAC subscriber keeps its capture.
      expect(b.connected, isTrue);
    },
  );

  for (final reconnect in [false, true]) {
    test(
      'Round 62: window switch restarts capture on its new route; reconnect=$reconnect',
      () async {
        final audio = FakeAnalyzerCapture();
        addDac(_Midi(name: 'ADI-2 DAC (99000002)'), audio);
        final client = HostClient(connectSocket: connectSocket);
        final credentials = await pair('Device window');
        await client.connect(
          reconnect ? credentials.forDevice('pro') : credentials,
        );
        if (!reconnect) {
          client.selectDevice('pro');
          await _until(() => client.deviceConnected && !client.deviceChanging);
        }
        final analyzer = AnalyzerController(host: client);
        addTearDown(() async {
          await analyzer.setActive(false);
          analyzer.dispose();
          client.dispose();
        });
        await analyzer.setActive(true);
        await _until(() => capture.starts == 1);
        capture.input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, .1),
        });
        await _until(() => analyzer.frame != null);
        if (reconnect) {
          capture.stopping = Completer<void>();
          var acknowledged = false;
          final stopped = client.stopAnalyzerAndWait().then(
            (_) => acknowledged = true,
          );
          await _until(() => capture.stops == 1);
          expect(acknowledged, isFalse);
          expect(audio.starts, 0);
          capture.stopping!.complete();
          await stopped;
          expect(acknowledged, isTrue);
          client.disconnect();
          await client.connect(credentials.forDevice('dac'));
        } else {
          client.selectDevice('dac');
        }
        await _until(
          () =>
              client.selectedDevice == 'dac' &&
              !client.deviceChanging &&
              audio.starts == 1,
        );
        expect(capture.stops, 1);
        expect(analyzer.frame, isNull);
        capture.input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, 1),
        });
        expect(analyzer.frame, isNull);
        audio.input.add({
          'sampleRate': 48000,
          'pcm': List<double>.filled(1600, .5),
        });
        await _until(() => analyzer.frame != null);
        expect(analyzer.frame!.peak.first, closeTo(-6, .2));
      },
    );
  }

  for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
    test(
      '$platform: host/controller retain the host session and recover after USB power cycle',
      () async {
        SharedPreferences.setMockInitialValues({});
        await server.stop();
        final command = HotplugMidiCommand();
        final desktopMidi = DesktopMidi(
          command: command,
          platform: platform,
          macNameQuery: () async => [],
        );
        server = HostServer(
          id: 'host',
          name: 'Computer',
          pairing: pairing,
          midi: desktopMidi,
          persist: () async {},
          analyzer: HostAnalyzer(capture: capture),
          player: HostPlayer(source: playerSource),
          closeDelay: const Duration(milliseconds: 30),
        );
        desktopMidi.onLost = server.usbLost;
        addTearDown(() async {
          await desktopMidi.close();
          await command.disposeFake();
        });
        final credentials = await pair();
        var sockets = 0;
        final client = HostClient(
          connectSocket: (uri) {
            sockets++;
            return connectSocket(uri);
          },
        );
        final controller = Adi2Controller(host: client, localHost: credentials);
        addTearDown(controller.dispose);
        // A real protocol readback drives ConnState.connected, through the same
        // MIDI stream and authenticated transport as the embedded desktop UI.
        var reply = buildSetParams(0x71, [
          const Adi2Param(3, OutIdx.volume, -500),
        ]).single..[5] = Adi2Cmd.paramsToRemote;
        command.onSend = (bytes) {
          if (bytes.length == 8 && bytes[6] == 0x09) command.receive(reply);
        };
        await controller.start();
        await _until(() => controller.state == ConnState.connected);
        expect(controller.state, ConnState.connected);
        expect(controller.value(3, OutIdx.volume), -500);
        final previous = command.ports.single;
        command.ports = [];
        expect(await desktopMidi.detect(), isNull);
        await _expectUntil(() => !client.deviceConnected);
        expect(client.connected, isTrue);
        expect(client.error, isNull);
        // This default route has no device IDs. Losing USB must not opt the
        // retained client into device selection with an empty device list.
        expect(client.needsDeviceSelection, isFalse);
        expect(server.isMidiOpen, isFalse);
        expect(controller.state, ConnState.waitingForDevice);
        expect(controller.error, isNull);
        expect(controller.device, isNull);
        expect(sockets, 1);
        expect(server.connectedNames, hasLength(1));
        expect(server.filter.granted, isFalse);
        command.ports = [HotplugMidiCommand.device()];
        expect(command.ports.single, isNot(same(previous)));
        expect(await desktopMidi.detect(), 'ADI-2 DAC (99000001)');
        reply = buildSetParams(0x71, [
          const Adi2Param(3, OutIdx.volume, -450),
        ]).single..[5] = Adi2Cmd.paramsToRemote;
        // HostDevices.refresh marks rediscovered runtimes present and reopens
        // their retained sessions; detect() alone only enumerates MIDI ports.
        server.devicePresent = true;
        await server.reconnectDevices();
        await _expectUntil(() => controller.state == ConnState.connected);
        expect(controller.state, ConnState.connected);
        expect(controller.value(3, OutIdx.volume), -450);
        expect(client.deviceConnected, isTrue);
        expect(client.needsDeviceSelection, isFalse);
        expect(sockets, 1);
        expect(server.isMidiOpen, isTrue);
        expect(command.connections, 2);
        expect(server.connectedNames, hasLength(1));
        // The Search button invokes start() again. It must remain reusable and
        // must not add another HostClient/MIDI stream listener or stale session.
        controller.disconnect();
        // A search before the deferred close intentionally reuses the port.
        // Wait for server/native teardown instead of assuming 70ms is enough
        // under load; this branch must exercise a fresh MIDI connection.
        await _until(() => !server.isMidiOpen && command.cached.isEmpty);
        expect(server.connectedNames, isEmpty);
        expect(server.isMidiOpen, isFalse);
        expect(desktopMidi.portInUse, isFalse);
        expect(command.cached, isEmpty);
        expect(command.connections, 2);
        await controller.start();
        await _until(() => controller.state == ConnState.connected);
        expect(controller.state, ConnState.connected);
        expect(server.isMidiOpen, isTrue);
        expect(command.connections, 3);
        expect(server.connectedNames, hasLength(1));
      },
    );
  }

  for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
    test(
      '$platform: device switch resets app/browser state and retains authenticated pairings',
      () async {
        SharedPreferences.setMockInitialValues({});
        await server.stop();
        final first = HotplugMidiCommand.device();
        final second = MidiDevice(
          'second',
          'ADI-2 DAC (99000002)',
          MidiDeviceType.serial,
          false,
        );
        final command = HotplugMidiCommand()..ports = [first, second];
        final desktopMidi = DesktopMidi(
          command: command,
          platform: platform,
          macNameQuery: () async => [],
          macPortNameQuery: () async => {},
        );
        server = HostServer(
          id: 'host',
          name: 'Computer',
          pairing: pairing,
          midi: desktopMidi,
          persist: () async {},
          analyzer: HostAnalyzer(capture: capture),
          player: HostPlayer(source: playerSource),
        );
        desktopMidi.onLost = server.usbLost;
        addTearDown(() async {
          await desktopMidi.close();
          await command.disposeFake();
        });
        var respond = true;
        Uint8List reply(int volume) => buildSetParams(0x71, [
          Adi2Param(3, OutIdx.volume, volume),
          const Adi2Param(3, OutIdx.balance, 0),
        ]).single..[5] = Adi2Cmd.paramsToRemote;
        command.onSend = (bytes) {
          if (respond && bytes.length == 8 && bytes[6] == 0x09) {
            final target = command.ports.firstWhere(
              (d) => d.id == command.sentTo.last,
            );
            command.receive(
              reply(target.id == first.id ? -500 : -700),
              device: target,
            );
          }
        };
        final appCredentials = await pair('App');
        final client = HostClient(connectSocket: connectSocket);
        final controller = Adi2Controller(
          host: client,
          localHost: appCredentials,
        );
        addTearDown(controller.dispose);
        await controller.start();
        await _until(() => controller.state == ConnState.connected);
        browser = true;
        final browserCredentials = await HostClient.pair(
          endpoint,
          pairing.issue(browser: true),
          'Browser',
          connectSocket: connectSocket,
        );
        final webClient = HostClient(connectSocket: connectSocket);
        final webController = Adi2Controller(
          host: webClient,
          localHost: browserCredentials,
        );
        addTearDown(webController.dispose);
        await webController.start();
        await _until(() => webController.state == ConnState.connected);
        expect(controller.value(3, OutIdx.volume), -500);
        expect(webController.value(3, OutIdx.volume), -500);
        final paired = pairing.devices.keys.toSet();
        controller.names[1] = 'Old preset';
        webController.names[1] = 'Old preset';
        server.filter.heartbeat();
        expect(server.filter.granted, isTrue);
        respond = false;
        command.disconnecting = Completer<void>();
        final before = command.sent.length;
        final switching = server.switchDevice(
          () => desktopMidi.selectDevice(second.id),
        );
        await _until(() => client.deviceChanging && webClient.deviceChanging);
        expect(controller.value(3, OutIdx.volume), isNull);
        expect(webController.value(3, OutIdx.volume), isNull);
        expect(controller.names, isEmpty);
        expect(webController.names, isEmpty);
        expect(server.filter.granted, isFalse);
        final stale = buildSetParams(0x71, [
          const Adi2Param(3, OutIdx.balance, 10),
        ]).single;
        // Simulates a frame already queued for the previous USB session.
        client.send('midi', {'data': base64Encode(stale), 'deviceEpoch': 0});
        controller.set(3, OutIdx.balance, 10);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(command.sent.length, before);
        expect(command.openedIds, [first.id]);
        command.disconnecting!.complete();
        await switching;
        await _until(() => !client.deviceChanging && !webClient.deviceChanging);
        expect(command.closedIds, [first.id]);
        expect(command.openedIds, [first.id, second.id]);
        expect(client.connected && webClient.connected, isTrue);
        expect(server.connectedNames, hasLength(2));
        expect(pairing.devices.keys.toSet(), paired);
        expect(controller.state, ConnState.waitingForDevice);
        expect(controller.value(3, OutIdx.volume), isNull);
        client.send('midi', {'data': base64Encode(stale), 'deviceEpoch': 0});
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(
          command.sent.skip(before).every((b) => b[5] == Adi2Cmd.request),
          isTrue,
        );
        command.receive(reply(-700), device: second);
        // A late packet from the old port must never overwrite the new readback.
        command.receive(reply(-100), device: first);
        await _until(
          () =>
              controller.state == ConnState.connected &&
              webController.state == ConnState.connected,
        );
        expect(controller.value(3, OutIdx.volume), -700);
        expect(webController.value(3, OutIdx.volume), -700);
        expect(controller.deviceSerial, '99000002');
        expect(webController.deviceSerial, '99000002');
        expect(command.sentTo.skip(before), everyElement(second.id));
        expect(server.deviceNotice, isTrue);
      },
    );
  }

  test('a switch during an outage advances the client device revision even with an unchanged port name', () async {
    final credentials = await pair();
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    final name = client.deviceName;
    final revision = client.deviceRevision;
    client.disconnect();
    await _until(() => server.connectedNames.isEmpty);
    await server.switchDevice(() async {});
    await client.connect(credentials);
    expect(client.deviceName, name);
    expect(client.deviceRevision, revision + 1);
    expect(pairing.devices.containsKey(credentials.deviceId), isTrue);
  });

  test(
    'Browser code is redeemed by the existing HostClient/HostServer exchange',
    () async {
      browser = true;
      final token = pairing.issue(browser: true);
      final credentials = await HostClient.pair(
        endpoint,
        pairing.browserShortCode!,
        'Browser',
        connectSocket: connectSocket,
      );
      expect(pairing.devices[credentials.deviceId]!.browser, isTrue);
      expect(pairing.devices[credentials.deviceId]!.key, credentials.key);
      await expectLater(
        HostClient.pair(
          endpoint,
          token,
          'Browser',
          connectSocket: connectSocket,
        ),
        throwsA(anything),
      );
    },
  );

  test(
    'Browser uses shared authenticated session, slot limit, MIDI and revoke',
    () async {
      expect(server.browserEnabled, isFalse);
      expect(server.browserPort, 0);
      browser = true;
      final token = pairing.issue(browser: true);
      final credentials = await HostClient.pair(
        endpoint,
        token,
        'Untrusted browser name',
        connectSocket: connectSocket,
      );
      expect(pairing.devices[credentials.deviceId]!.browser, isTrue);
      expect(pairing.devices[credentials.deviceId]!.name, 'Browser');
      final clients = <HostClient>[];
      addTearDown(() {
        for (final client in clients) {
          client.dispose();
        }
      });
      for (var i = 0; i < HostServer.maxSessions; i++) {
        final client = HostClient(connectSocket: connectSocket);
        clients.add(client);
        await client.connect(credentials);
        // Round 53: browser clients share the host analyzer; player remains local.
        expect(client.analyzerAvailable, isTrue);
        expect(client.analyzerVersion, 2);
        expect(client.playerAvailable, isFalse);
      }
      final extra = HostClient(connectSocket: connectSocket);
      clients.add(extra);
      await expectLater(extra.connect(credentials), throwsA(anything));
      expect(server.connectedNames.length, HostServer.maxSessions);
      clients.first.send('player_subscribe');
      clients.first.send('player_command', {'command': 'next'});
      final events = <Map<String, dynamic>>[];
      final subscription = clients.first.analyzerEvents.stream.listen(
        events.add,
      );
      addTearDown(subscription.cancel);
      clients.first.send('analyzer_start', {'bandResolution': 3});
      await _until(() => capture.starts == 1);
      capture.input.add({
        'sampleRate': 48000,
        'pcm': List<double>.filled(1600, 0.1),
      });
      await _until(() => events.any((e) => e['type'] == 'analyzer_frame'));
      capture.input.add({'status': 'permissionDenied'});
      await _until(() => events.any((e) => e['code'] == 'analyzer_permission'));
      expect(clients.first.connected, isTrue);
      final bytes = buildSetParams(0x72, [const Adi2Param(0, 1, 1)]).single;
      clients.first.sendMidi(bytes);
      await _until(() => midi.sent.isNotEmpty);
      expect(midi.sent, [bytes]);
      expect(playerSource.commands, isEmpty);
      expect(capture.starts, 1);
      await server.revoke(credentials.deviceId);
      await _until(() => clients.every((c) => !c.connected));
      expect(server.connectedNames, isEmpty);
      await expectLater(clients.first.connect(credentials), throwsA(anything));
    },
  );

  test(
    'Browser credentials cannot authenticate on the unencrypted app endpoint',
    () async {
      browser = true;
      final credentials = await HostClient.pair(
        endpoint,
        pairing.issue(browser: true),
        'Browser',
        connectSocket: connectSocket,
      );
      browser = false;
      final client = HostClient(connectSocket: connectSocket);
      addTearDown(client.dispose);
      await expectLater(client.connect(credentials), throwsA(anything));
      expect(midi.opens, 0);
    },
  );

  test('Disabling browser access drops browser sessions only', () async {
    final appCredentials = await pair();
    final app = HostClient(connectSocket: connectSocket);
    addTearDown(app.dispose);
    await app.connect(appCredentials);
    browser = true;
    final credentials = await HostClient.pair(
      endpoint,
      pairing.issue(browser: true),
      'Browser',
      connectSocket: connectSocket,
    );
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    await server.setBrowserEnabled(false);
    await _until(() => !client.connected);
    expect(app.connected, isTrue);
    expect(server.connectedNames, ['Handy']);
  });

  test(
    'Round 31 MIDI result acknowledges the filtered write only to its sender',
    () async {
      final first = HostClient(connectSocket: connectSocket);
      final second = HostClient(connectSocket: connectSocket);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.connect(await pair('Writer'));
      expect(first.midiResultsAvailable, isTrue);
      await second.connect(await pair('Observer'));
      var writerResults = 0, observerResults = 0;
      final writerSub = first.midiResults.stream.listen((result) {
        writerResults++;
        expect(result.requested, [const Adi2Param(3, OutIdx.volume, -600)]);
        expect(result.sent, [const Adi2Param(3, OutIdx.volume, -600)]);
      });
      final observerSub = second.midiResults.stream.listen(
        (_) => observerResults++,
      );
      addTearDown(writerSub.cancel);
      addTearDown(observerSub.cancel);
      midi.responses.add(
        buildSetParams(0x72, [const Adi2Param(3, OutIdx.volume, -400)]).single
          ..[5] = Adi2Cmd.paramsToRemote,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final lower = buildSetParams(0x72, [
        const Adi2Param(3, OutIdx.volume, -600),
      ]).single;
      first.sendMidi(lower);
      await _until(() => writerResults == 1);
      expect(midi.sent, contains(equals(lower)));
      expect(observerResults, 0);
    },
  );

  test('Embedded local setup/factory commands reach MIDI; paired remote is still blocked', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    loopback = true;
    final local = pairing.ensureLocal();
    final ui = HostClient(connectSocket: connectSocket);
    addTearDown(ui.dispose);
    await ui.connect(HostCredentials(endpoint, local.id, local.key));
    final load = buildLoadSetup(0x71, 7);
    final factory = buildLoadFactory(0x71);
    ui.sendMidi(load);
    await _until(() => midi.sent.any((bytes) => listEquals(bytes, load)));
    ui.sendMidi(factory);
    await _until(() => midi.sent.any((bytes) => listEquals(bytes, factory)));
    final external = HostClient(connectSocket: connectSocket);
    addTearDown(external.dispose);
    // Even a paired remote client on the loopback socket has no local UI identity.
    await external.connect(await pair('Remote'));
    final before = midi.sent
        .where((bytes) => listEquals(bytes, load) || listEquals(bytes, factory))
        .length;
    external.sendMidi(load);
    external.sendMidi(factory);
    final marker = buildSaveSetup(0x71, 9);
    external.sendMidi(marker);
    await _until(() => midi.sent.any((bytes) => listEquals(bytes, marker)));
    expect(
      midi.sent.where(
        (bytes) => listEquals(bytes, load) || listEquals(bytes, factory),
      ),
      hasLength(before),
    );
  });

  test(
    'Local UI coexists with four remote sessions and is loopback-only',
    () async {
      final local = pairing.ensureLocal();
      expect(pairing.externalDevices, isEmpty);
      final credentials = HostCredentials(endpoint, local.id, local.key);
      final rejected = HostClient(connectSocket: connectSocket);
      addTearDown(rejected.dispose);
      await expectLater(rejected.connect(credentials), throwsA(anything));
      loopback = true;
      final clients = <HostClient>[];
      for (var i = 0; i < 4; i++) {
        final client = HostClient(connectSocket: connectSocket);
        addTearDown(client.dispose);
        await client.connect(await pair('Phone $i'));
        clients.add(client);
      }
      final ui = HostClient(connectSocket: connectSocket);
      addTearDown(ui.dispose);
      await ui.connect(credentials);
      expect(ui.connected, isTrue);
      expect(clients.every((c) => c.connected), isTrue);
      final auxiliary = <HostClient>[];
      for (var i = 0; i < 2; i++) {
        final window = HostClient(connectSocket: connectSocket);
        addTearDown(window.dispose);
        await window.connect(credentials);
        auxiliary.add(window);
      }
      expect(auxiliary.every((c) => c.connected), isTrue);
      expect(server.connectedNames, [
        'Phone 0',
        'Phone 1',
        'Phone 2',
        'Phone 3',
      ]);
      expect(midi.opens, 1);
      ui.disconnect();
      await _until(() => !ui.connected);
      expect(auxiliary.every((c) => c.connected), isTrue);
      // A UI already present must not consume the fourth remote slot either.
      clients.last.disconnect();
      await _until(() => server.connectedNames.length == 3);
      final replacement = HostClient(connectSocket: connectSocket);
      addTearDown(replacement.dispose);
      await replacement.connect(await pair('Replacement fourth'));
      expect(replacement.connected, isTrue);
      final fifth = HostClient(connectSocket: connectSocket);
      addTearDown(fifth.dispose);
      await expectLater(
        fifth.connect(await pair('Fifth')),
        throwsA(predicate((e) => e.toString().contains('busy'))),
      );
      expect(pairing.externalDevices.any((d) => d.id == local.id), isFalse);
      final code = pairing.issue();
      expect(pairing.redeem(code, local.id, 'Replacement'), isNull);
      expect(pairing.devices[local.id]!.key, local.key);
      final restored = HostPairing();
      restored.devices[local.id] = PairedDevice.fromJson(local.toJson());
      expect(restored.ensureLocal().key, local.key);
      expect(restored.externalDevices, isEmpty);
      expect(PairedDevice.fromJson(local.toJson()).local, isTrue);
    },
  );

  test(
    'Desktop B pairs by code and consumes a normal external device slot',
    () async {
      final desktop = await pair('Studio-PC B');
      expect(pairing.devices[desktop.deviceId]!.local, false);
      expect(pairing.externalDevices.single.name, 'Studio-PC B');
      final client = HostClient(connectSocket: connectSocket);
      addTearDown(client.dispose);
      await client.connect(desktop);
      for (var i = 0; i < 3; i++) {
        final phone = HostClient(connectSocket: connectSocket);
        addTearDown(phone.dispose);
        await phone.connect(await pair('Phone $i'));
      }
      expect(server.connectedNames, [
        'Studio-PC B',
        'Phone 0',
        'Phone 1',
        'Phone 2',
      ]);
      final fifth = HostClient(connectSocket: connectSocket);
      addTearDown(fifth.dispose);
      await expectLater(
        fifth.connect(await pair('Fifth')),
        throwsA(predicate((e) => e.toString().contains('busy'))),
      );
    },
  );

  test('Host meldet sich regelmäßig; ruhige Sitzung bleibt über die Stille-Grenze verbunden', () async {
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(await pair('Ruhig'));
    // Ohne 'alive' würde die App nach hostSilenceTimeout neu verbinden.
    await Future<void>.delayed(
      hostSilenceTimeout + const Duration(milliseconds: 1500),
    );
    expect(client.connected, isTrue);
    expect(client.error, isNull);
    client.disconnect();
  });

  test('Authenticated player capability, shared subscriptions, commands and cleanup', () async {
    final first = HostClient(connectSocket: connectSocket);
    final second = HostClient(connectSocket: connectSocket);
    await first.connect(await pair('One'));
    await second.connect(await pair('Two'));
    expect(first.playerAvailable, true);
    expect(first.playerInfo, isNull);
    first.subscribePlayer('graph');
    first.subscribePlayer('other');
    second.subscribePlayer('graph');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(first.playerInfo?.title, 'Host track');
    expect(second.playerInfo?.playing, true);
    first.playerCommand('pause');
    second.playerCommand('next');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(playerSource.commands, ['pause', 'next']);
    first.unsubscribePlayer('graph');
    first.playerCommand('previous');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(playerSource.commands.last, 'previous');
    first.unsubscribePlayer('other');
    // Abmeldung erst nach dem Nachlauf (500 ms).
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(first.playerInfo, isNull);
    first.playerCommand('play');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(playerSource.commands, ['pause', 'next', 'previous']);
    second.disconnect();
    first.disconnect();
    expect(second.playerInfo, isNull);
    expect(second.playerAvailable, false);
    first.dispose();
    second.dispose();
  });

  test(
    'Capture changes, stream errors and restart retain the same MIDI session',
    () async {
      final logs = <String>[];
      WebSocket? socket;
      final client = HostClient(
        connectionLog: logs.add,
        connectSocket: (uri) async => socket = await connectSocket(uri),
      );
      final credentials = await pair();
      await client.connect(credentials);
      final events = <Map<String, dynamic>>[];
      final sub = client.analyzerEvents.stream.listen(events.add);
      addTearDown(() async {
        await sub.cancel();
        client.dispose();
      });
      for (final status in ['usbUnavailable', 'captureFailed']) {
        client.send('analyzer_start', {'bandResolution': 3});
        await _expectUntil(() => server.analyzer.analysisCount == 1);
        capture.input.add({'status': status});
        await _expectUntil(
          () => events.any((e) => e['type'] == 'analyzer_error'),
        );
        expect(client.connected, isTrue);
        events.clear();
      }
      client.send('analyzer_start', {'bandResolution': 3});
      await _expectUntil(() => server.analyzer.analysisCount == 1);
      capture.input.addError(StateError('capture device changed'));
      await _expectUntil(
        () => events.any((e) => e['type'] == 'analyzer_error'),
      );
      expect(client.connected, isTrue);
      client.send('analyzer_start', {'bandResolution': 3});
      await _expectUntil(() => server.analyzer.analysisCount == 1);
      final starts = capture.starts;
      await server.restartAnalyzers();
      expect(capture.starts, starts + 1);
      capture.input.add({
        'sampleRate': 48000,
        'pcm': List<double>.filled(1600, .1),
      });
      await _expectUntil(
        () => events.any((e) => e['type'] == 'analyzer_frame'),
      );
      expect(client.connected, isTrue);
      final marker = buildSetParams(0x72, [const Adi2Param(0, 3, 0)]).single;
      client.sendMidi(marker);
      await _expectUntil(() => midi.sent.any((p) => listEquals(p, marker)));
      expect(logs, ['Verbunden']);
      await socket!.close();
      await _expectUntil(() => !client.connected);
      expect(logs.last, 'Verbindung verloren (Socket geschlossen)');
      expect(logs.join(), isNot(contains(credentials.key)));
    },
  );

  test('Analyzer worker failures and invalid audio payload do not close the socket', () async {
    await server.analyzer.dispose();
    final analyzer = _FaultyAnalyzer(capture);
    server.analyzer = analyzer;
    final client = HostClient(connectSocket: connectSocket);
    await client.connect(await pair());
    addTearDown(client.dispose);
    final events = <Map<String, dynamic>>[];
    final sub = client.analyzerEvents.stream.listen(events.add);
    addTearDown(sub.cancel);
    client.send('analyzer_start', {'bandResolution': 3});
    await _expectUntil(() => analyzer.output != null);
    analyzer.output!('analyzer_metadata', {'sampleRate': double.nan});
    analyzer.failStop = true;
    await client.stopAnalyzerAndWait();
    expect(client.connected, isTrue);
    analyzer.failRestart = true;
    final revision = client.analyzerRevision;
    await server.restartAnalyzers();
    await _expectUntil(() => client.analyzerRevision == revision + 1);
    expect(events.where((e) => e['type'] == 'analyzer_error'), hasLength(2));
    expect(client.connected, isTrue);
    analyzer.failStop = false;
    analyzer.failRestart = false;
  });

  test(
    'Embedded UI keeps device state across capture failure and recovers audio',
    () async {
      final logs = <String>[];
      final client = HostClient(
        connectSocket: connectSocket,
        connectionLog: logs.add,
      );
      final controller = Adi2Controller(localHost: await pair(), host: client);
      await controller.start();
      final analyzer = AnalyzerController(host: client)
        ..bindDeviceController(controller);
      addTearDown(() async {
        await analyzer.setActive(false);
        analyzer.dispose();
        controller.dispose();
      });
      midi.responses.add(
        buildSetParams(0x72, [const Adi2Param(3, OutIdx.volume, -500)]).single
          ..[5] = Adi2Cmd.paramsToRemote,
      );
      await _expectUntil(() => controller.isConnected);
      await analyzer.setActive(true);
      await _expectUntil(() => capture.starts > 0);
      void audio() => capture.input.add({
        'sampleRate': 48000,
        'channels': 6,
        'pcm': List<double>.filled(4800, .1),
      });
      audio();
      await _expectUntil(() => analyzer.frame != null);
      expect(analyzer.captureChannels, 6);
      capture.input.add({'status': 'captureFailed'});
      await _expectUntil(() => analyzer.inputRejected);
      expect(controller.isConnected, isTrue);
      expect(controller.value(3, OutIdx.volume), -500);
      expect(client.connected, isTrue);
      final starts = capture.starts;
      await analyzer.retry();
      await _expectUntil(() => capture.starts > starts);
      audio();
      await _expectUntil(
        () => analyzer.frame != null && !analyzer.inputRejected,
      );
      expect(controller.isConnected, isTrue);
      expect(controller.hostReconnecting, isFalse);
      expect(logs.where((e) => e.startsWith('Verbindung verloren')), isEmpty);
    },
  );

  test('Authenticated analyzer start/frame/error/stop and disconnected peer cleanup', () async {
    final client = HostClient(connectSocket: connectSocket);
    await client.connect(await pair());
    expect(client.analyzerAvailable, isTrue);
    expect(client.analyzerVersion, 2);
    expect(capture.starts, 0);
    final events = <Map<String, dynamic>>[];
    final subscription = client.analyzerEvents.stream.listen(events.add);
    client.send('analyzer_start', {'bandResolution': 6});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(capture.starts, 1);
    capture.input.add({
      'sampleRate': 48000,
      'pcm': List<double>.filled(1600, 0.1),
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events.single['type'], 'analyzer_frame');
    expect(
      events.single['bandResolution'],
      AnalyzerBandResolution.sixth.bandsPerOctave,
    );
    capture.input.add({'status': 'permissionDenied'});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events.last['code'], 'analyzer_permission');
    expect(client.connected, isTrue); // Analyzer errors do not affect MIDI.
    client.send('analyzer_start', {'bandResolution': 3});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    client.send('analyzer_stop');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(capture.stops, 2);
    client.send('analyzer_start', {'bandResolution': 12});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    client.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(capture.stops, 3);
    expect(server.analyzer.analysisCount, 0);
    await subscription.cancel();
    client.dispose();
  });

  test('Negotiated v2 metadata/frames and explicit v1 fallback share authenticated transport', () async {
    final client = HostClient(connectSocket: connectSocket);
    await client.connect(await pair());
    final events = <Map<String, dynamic>>[];
    final sub = client.analyzerEvents.stream.listen(events.add);
    client.send('analyzer_start', {
      'analyzerVersion': client.analyzerVersion,
      'bandResolution': 12,
      'bars': true,
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    capture.input.add({
      'sampleRate': 48000,
      'pcm': List<double>.filled(1600, .1),
      'device': 'ADI-2 DAC',
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events.map((e) => e['type']), [
      'analyzer_metadata',
      'analyzer_frame',
    ]);
    expect(events.first['sampleRate'], 48000);
    expect(events.last['v'], 2);
    expect(events.last.containsKey('sampleRate'), isFalse);
    expect(events.last.containsKey('b'), isTrue);
    client.send('analyzer_stop');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    client.send('analyzer_start', {'analyzerVersion': 1, 'bandResolution': 3});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    capture.input.add({
      'sampleRate': 48000,
      'pcm': List<double>.filled(1600, .1),
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events.last['v'], 1);
    expect(events.last['sampleRate'], 48000);
    expect(client.connected, isTrue);
    await sub.cancel();
    client.dispose();
  });

  test(
    'Ungekoppelter Client erhält keine MIDI-Weiterleitung und kein USB',
    () async {
      final socket = await connectSocket(endpoint.uri);
      final messages = StreamIterator<dynamic>(socket);
      await messages.moveNext();
      socket.add(
        jsonEncode({
          'type': 'midi',
          'data': base64Encode(buildRequestAll(0x72)),
        }),
      );
      await messages.moveNext();
      expect(decodeHostMessage(messages.current)['type'], 'not_paired');
      expect(midi.opens, 0);
      expect(midi.sent, isEmpty);
      await messages.cancel();
      await socket.close();
    },
  );

  test('Kopplung während Sitzung, gemeinsamer Port, Befehle und Antworten beider Clients', () async {
    final credentials = await pair();
    expect(midi.opens, 0);
    final first = HostClient(connectSocket: connectSocket);
    final second = HostClient(connectSocket: connectSocket);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await first.connect(credentials);
    expect(midi.opens, 1);
    expect(first.deviceName, 'ADI-2 Pro (56010042)');
    final tablet = await pair('Tablet');
    await second.connect(tablet);
    expect(second.deviceName, first.deviceName);
    expect(server.connectedNames, ['Handy', 'Tablet']);
    expect(midi.opens, 1);
    final a = buildSetParams(0x72, [const Adi2Param(0, 1, 1)]).single;
    final b = buildSetParams(0x72, [const Adi2Param(0, 1, 2)]).single;
    first.sendMidi(a);
    second.sendMidi(b);
    await _until(() => midi.sent.length >= 2);
    expect(midi.sent, [a, b]);
    final packet = first.packets.stream.first;
    final packet2 = second.packets.stream.first;
    midi.responses.add(buildRequestAll(0x72));
    expect(
      await packet.timeout(const Duration(seconds: 1)),
      buildRequestAll(0x72),
    );
    expect(await packet2, buildRequestAll(0x72));
    first.disconnect();
    await _until(() => server.connectedNames.length == 1);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(midi.closes, 0);
    expect(second.connected, isTrue);
    expect(server.connectedNames, ['Tablet']);
    second.disconnect();
    await _until(() => midi.closes == 1);
    expect(midi.closes, 1);
  });

  test('Vier parallele Anmeldungen teilen open, fünfter busy, Koppeln bleibt möglich', () async {
    final credentials = [for (var i = 0; i < 5; i++) await pair('Client $i')];
    final clients = [
      for (var i = 0; i < 5; i++) HostClient(connectSocket: connectSocket),
    ];
    for (final client in clients) {
      addTearDown(client.dispose);
    }
    midi.opening = Completer<void>();
    final connecting = [
      for (var i = 0; i < 4; i++) clients[i].connect(credentials[i]),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(midi.opens, 1);
    await expectLater(
      clients[4].connect(credentials[4]),
      throwsA(predicate((e) => e.toString().contains('busy'))),
    );
    expect((await pair('Weiteres Tablet')).deviceId, isNotEmpty);
    midi.opening!.complete();
    await Future.wait(connecting);
    // Parallel authentication has no fixed arrival order. Check every client,
    // including multiplicity, independently of the session insertion order.
    expect(
      server.connectedNames,
      unorderedEquals(['Client 0', 'Client 1', 'Client 2', 'Client 3']),
    );
    expect(midi.opens, 1);
    // Auch bei vier bereits authentifizierten Sitzungen weiter koppeln.
    await pair('Noch ein Telefon');
    await expectLater(
      clients[4].connect(credentials[4]),
      throwsA(predicate((e) => e.toString().contains('busy'))),
    );
    clients[0].disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await clients[4].connect(credentials[4]);
    expect(midi.opens, 1);
    expect(
      server.connectedNames,
      unorderedEquals(['Client 1', 'Client 2', 'Client 3', 'Client 4']),
    );
  });

  test(
    'Port wird während closeDelay ohne erneutes open wiederverwendet',
    () async {
      final credentials = await pair();
      final client = HostClient(connectSocket: connectSocket);
      addTearDown(client.dispose);
      await client.connect(credentials);
      client.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await client.connect(credentials);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(midi.opens, 1);
      expect(midi.closes, 0);
      expect(server.isMidiOpen, isTrue);
    },
  );

  test(
    'Neue Sitzung und Release löschen keinen Gerätestand anderer Clients',
    () async {
      final first = HostClient(connectSocket: connectSocket);
      final second = HostClient(connectSocket: connectSocket);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.connect(await pair());
      final observed = buildSetParams(0x72, [
        const Adi2Param(3, OutIdx.volume, -400),
      ]).single..[5] = Adi2Cmd.paramsToRemote;
      midi.responses.add(observed);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await second.connect(await pair('Tablet'));
      first.setForeground(false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(second.connected, isTrue);
      expect(server.filter.granted, isTrue);
      final lower = buildSetParams(0x72, [
        const Adi2Param(3, OutIdx.volume, -600),
      ]).single;
      second.sendMidi(lower);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(midi.sent, contains(equals(lower)));
      expect(midi.closes, 0);
    },
  );

  test('USB-Verlust wird allen Sitzungen gemeldet', () async {
    final clients = [
      HostClient(connectSocket: connectSocket),
      HostClient(connectSocket: connectSocket),
    ];
    for (final client in clients) {
      addTearDown(client.dispose);
      await client.connect(await pair());
    }
    server.usbLost();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    for (final client in clients) {
      expect(client.connected, isTrue);
      expect(client.deviceConnected, isFalse);
      expect(client.error, isNull);
    }
    expect(server.connectedNames, hasLength(2));
    expect(server.filter.granted, isFalse);
    expect(server.isMidiOpen, isFalse);
  });

  test(
    'Client-Vollabfragen vervielfachen oder unterbrechen den Host-Zyklus nicht',
    () async {
      final clients = [
        HostClient(connectSocket: connectSocket),
        HostClient(connectSocket: connectSocket),
      ];
      for (final client in clients) {
        addTearDown(client.dispose);
        await client.connect(await pair());
      }
      final request = buildRequestAll(0x72);
      for (var i = 0; i < 20; i++) {
        for (final client in clients) {
          client.sendMidi(request);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(midi.sent, [request]);
      // Nach vier schnellen Folgeabfragen ist eine vollständige Antwort dran.
      while (midi.sent.length < HostServer.quickPolls + 1) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final before = midi.sent.length;
      final response = buildSetParams(0x72, [const Adi2Param(0, 1, 1)]).single
        ..[5] = Adi2Cmd.paramsToRemote;
      for (var i = 0; i < 20; i++) {
        midi.responses.add(response);
        for (final client in clients) {
          client.sendMidi(request);
        }
        // Deutlich unter der Ruhezeit (HostServer.quietBeforePoll), damit
        // Testlast nicht als Antwortpause zählt.
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(midi.sent.length, before);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(midi.sent.length, greaterThan(before));
    },
  );

  test(
    'Gezielte Presetabfragen bleiben erhalten und werden zusammengefasst',
    () async {
      final first = HostClient(connectSocket: connectSocket);
      final second = HostClient(connectSocket: connectSocket);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.connect(await pair());
      await second.connect(await pair());
      final request = buildRequestEqPreset(0x72, 3);
      first.sendMidi(request);
      second.sendMidi(request);
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(midi.sent, [request]);
      first.sendMidi(request);
      second.sendMidi(buildRequestAll(0x72));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(midi.sent, [request]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(midi.sent.where((b) => b[6] == 0x0d).length, 1);
      expect(midi.sent, contains(equals(buildRequestAll(0x72))));
    },
  );

  test(
    'Defekter Client-Socket unterbricht den Broadcast an andere nicht',
    () async {
      late _Socket firstWire;
      final first = HostClient(
        connectSocket: (uri) async {
          firstWire = await connectSocket(uri) as _Socket;
          return firstWire;
        },
      );
      final second = HostClient(connectSocket: connectSocket);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.connect(await pair('Telefon'));
      await second.connect(await pair('Tablet'));
      firstWire.peer.rejectWrites = true;
      final packet = second.packets.stream.first;
      final response = buildSetParams(0x72, [const Adi2Param(0, 1, 1)]).single
        ..[5] = Adi2Cmd.paramsToRemote;
      midi.responses.add(response);
      expect(await packet.timeout(const Duration(seconds: 1)), response);
      expect(server.connectedNames, ['Tablet']);
      expect(second.connected, isTrue);
      expect(midi.closes, 0);
    },
  );

  test('Widerruf beendet Sitzung und verhindert erneute Anmeldung', () async {
    final credentials = await pair();
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    await server.revoke(credentials.deviceId);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(client.connected, isFalse);
    await expectLater(
      client.connect(credentials),
      throwsA(predicate((e) => e.toString().contains('not_paired'))),
    );
  });

  // This is a transport test, with streams/futures created by setUp in the
  // real async zone. Keep its delays and teardown in that same zone.
  test(
    'Round 73: missing USB retains host session and logs each transition once',
    () async {
      final credentials = await pair();
      midi.missing = true;
      final events = <String>[];
      var sockets = 0;
      final client = HostClient(
        connectSocket: (uri) {
          sockets++;
          return connectSocket(uri);
        },
        connectionLog: events.add,
      );
      final controller = Adi2Controller(host: client, localHost: credentials);
      addTearDown(controller.dispose);
      await controller.start();
      expect(controller.state, ConnState.waitingForDevice);
      expect(controller.error, isNull);
      for (var i = 0; i < 5; i++) {
        await server.reconnectDevices();
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      expect(client.connected, true);
      expect(client.deviceConnected, false);
      expect(sockets, 1);
      expect(controller.state, ConnState.waitingForDevice);
      expect(
        events.where((e) => e.startsWith('Verbindungsversuch')),
        hasLength(1),
      );
      expect(events.where((e) => e.contains('kein ADI-2')), hasLength(1));
      expect(
        events.where(
          (e) => e.contains('verloren') || e.contains('fehlgeschlagen'),
        ),
        isEmpty,
      );
      midi.missing = false;
      await server.reconnectDevices();
      await _expectUntil(() => client.deviceConnected);
      expect(client.deviceConnected, true);
      expect(events.where((e) => e == 'ADI-2 am Host verbunden'), hasLength(1));
      server.usbLost();
      await _expectUntil(() => !client.deviceConnected);
      server.usbLost();
      // Drain both notifications before checking duplicate suppression.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.where((e) => e.contains('kein ADI-2')), hasLength(2));
      expect(client.connected, true);
      expect(client.deviceConnected, false);
      expect(sockets, 1);
      expect(
        events.where(
          (e) => e.contains('verloren') || e.contains('fehlgeschlagen'),
        ),
        isEmpty,
      );
    },
  );

  test('Round 73: Linux controls are local-only and release force on USB loss / shutdown', () async {
    await server.stop();
    final system = FakeAudioSystem();
    system.files['/proc/asound/card2/stream0'] = 'RME ADI-2 Pro (56010042)';
    system.files['/sys/class/sound/card2/device/serial'] = '56010042';
    final audio = LinuxAudioRate(system: system, configHome: '/config');
    await audio.detect();
    server = HostServer(
      id: 'host',
      name: 'Computer',
      pairing: pairing,
      midi: midi,
      persist: () async {},
      analyzer: HostAnalyzer(capture: capture),
      player: HostPlayer(source: playerSource),
      audioRate: audio,
    );
    final local = pairing.ensureLocal();
    final client = HostClient(connectSocket: connectSocket);
    final remote = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    addTearDown(remote.dispose);
    addTearDown(() async {
      await server.stop();
      audio.dispose();
    });
    loopback = true;
    await client.connect(HostCredentials(endpoint, local.id, local.key));
    await _until(() => client.linuxAudio != null);
    loopback = false;
    await remote.connect(await pair());
    expect(remote.linuxAudio, isNull);
    system.commands.clear();
    remote.send('linux_audio_set', {'rate': 44100, 'confirmed': true});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(system.commands, isEmpty);
    client.send('linux_audio_set', {'rate': 44100});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(system.commands, isEmpty);
    client.send('linux_audio_set', {'rate': 44100, 'confirmed': true});
    await _until(() => audio.actualRate == 44100 && !audio.busy);
    expect(client.connected, true);
    // A pending change must not hold back this client's other requests: the
    // readback needs the recording that such a request starts.
    final blocked = system.blocked = Completer<void>();
    client.send('linux_audio_set', {'rate': 48000, 'confirmed': true});
    await _until(() => audio.busy);
    final starts = capture.starts;
    client.send('analyzer_start', {'bandResolution': 3});
    await _until(() => capture.starts > starts);
    expect(audio.busy, true);
    system.blocked = null;
    blocked.complete();
    await _until(() => audio.actualRate == 48000 && !audio.busy);
    client.send('analyzer_stop');
    server.usbLost();
    await _until(() => system.commands.last.endsWith('clock.force-rate 0'));
    expect(client.connected, true);
    expect(client.deviceConnected, false);
    await audio.configure(rate: 96000, confirmed: true);
    await server.stop();
    expect(system.commands.last, endsWith('clock.force-rate 0'));
  });

  test('Round 73: only confirmed DAC source and a matching locked SPDIF connector drive the rate', () async {
    await server.stop();
    midi = _Midi(name: 'ADI-2 DAC (12345678)');
    final system = FakeAudioSystem();
    final audio = LinuxAudioRate(system: system, configHome: '/config');
    await audio.detect();
    server = HostServer(
      id: 'host',
      name: 'Computer',
      pairing: pairing,
      midi: midi,
      persist: () async {},
      analyzer: HostAnalyzer(capture: capture),
      player: HostPlayer(source: playerSource),
      audioRate: audio,
    );
    server.describeDevice('dac', 'ADI-2 DAC');
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect((await pair()).forDevice('dac'));

    void source(int value) {
      final packet = buildSetParams(0x71, [
        Adi2Param(3, OutIdx.source, value),
      ]).single;
      packet[5] = Adi2Cmd.paramsToRemote;
      midi.responses.add(packet);
    }

    void status({required bool locked, bool optical = true}) {
      final io1 = (locked ? 2 : 0) | (optical ? 16 : 0) | (1 << 12);
      midi.responses.add(
        Uint8List.fromList([
          0xf0,
          0,
          0x20,
          0x0d,
          0x71,
          7,
          0,
          for (var i = 0; i < 4; i++) (io1 >> (i * 7)) & 127,
          0,
          0,
          0,
          0,
          0xf7,
        ]),
      );
    }

    source(5);
    status(locked: true);
    await _until(() => audio.state['spdifRate'] == 44100 && !audio.busy);
    expect(audio.actualRate, 48000);
    await audio.configure(
      deviceId: 'dac',
      rate: 44100,
      follow: true,
      confirmed: true,
    );
    expect(audio.actualRate, 44100);
    status(locked: false);
    await _until(() => audio.state['spdifRate'] == null && !audio.busy);
    source(1);
    status(locked: true); // coax selected while optical is locked
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(system.commands.last, endsWith('clock.force-rate 44100'));
    source(2); // optical selected again
    await _until(() => audio.state['spdifRate'] == 44100 && !audio.busy);
    source(0); // USB source does not silently restore Automatic
    await _until(() => audio.state['spdifRate'] == null && !audio.busy);
    expect(system.commands.last, endsWith('clock.force-rate 44100'));
    server.setDevicePresent('dac', false);
    await _until(() => !client.deviceConnected);
    expect(client.connected, true);
  });

  test('USB fehlt wird an Smartphone und Status gemeldet', () async {
    final credentials = await pair();
    midi.missing = true;
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    expect(client.connected, true);
    expect(client.deviceConnected, false);
    expect(client.error, isNull);
    expect(server.status, 'Kein ADI-2 gefunden');
    expect(midi.sent, isEmpty);
  });

  test('Client überbrückt Player-Anzeige, authentifiziert neu und verwirft Befehle', () async {
    late _Socket wire;
    final client = HostClient(
      connectSocket: (uri) async {
        wire = await connectSocket(uri) as _Socket;
        return wire;
      },
    );
    addTearDown(client.dispose);
    final credentials = await pair();
    final owner = Object();
    // Entspricht der Überbrückungsentscheidung im Gerätecontroller und
    // dem Player-Abonnement einer weiterhin sichtbaren Oberfläche.
    void changed() {
      if (!client.connected && client.error != null && !client.reconnecting) {
        client.setReconnecting(true);
      }
      if (client.connected && !client.reconnecting) {
        client.subscribePlayer(owner);
      }
    }

    client.addListener(changed);
    addTearDown(() => client.removeListener(changed));
    await client.connect(credentials);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final previous = client.playerInfo;
    expect(previous?.title, 'Host track');
    await wire.close();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(client.connected, isFalse);
    expect(client.reconnecting, isTrue);
    expect(client.playerInfo, same(previous));
    client.playerCommand('play');
    await client.connect(credentials);
    expect(client.connected, isTrue);
    expect(client.reconnecting, isTrue);
    expect(client.playerInfo, same(previous));
    client.playerCommand('previous');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(playerSource.commands, isEmpty);
    client.setReconnecting(false);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(client.playerInfo?.title, 'Host track');
    client.playerCommand('next');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(playerSource.commands, ['next']);
    client.disconnect();
    expect(client.playerInfo, isNull);
    expect(client.reconnecting, isFalse);
  });

  test('Client-Transport verwirft Offline-Senden bei neuer Sitzung', () async {
    final credentials = await pair();
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    client.disconnect();
    client.sendMidi(buildRequestAll(0x71));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await client.connect(credentials);
    final command = buildSetParams(0x72, [const Adi2Param(0, 1, 1)]).single;
    client.sendMidi(command);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(midi.sent, [command]);
  });

  test('Hintergrundfreigabe beendet die Sitzung, USB-Verlust erhält die Host-Verbindung', () async {
    final credentials = await pair();
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    await client.connect(credentials);
    client.setForeground(false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(client.connected, isFalse);
    expect(server.filter.granted, isFalse);
    client.setForeground(true);
    await client.connect(credentials);
    server.usbLost();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(client.connected, isTrue);
    expect(client.deviceConnected, isFalse);
    expect(server.filter.granted, isFalse);
    expect(server.status, 'Kein ADI-2 gefunden');
  });

  test('Kurz ausbleibendes Lebenszeichen beendet nur die Freigabe, nicht die Sitzung', () async {
    final credentials = await pair();
    final other = HostClient(connectSocket: connectSocket);
    addTearDown(other.dispose);
    await other.connect(await pair('Tablet'));
    final socket = await connectSocket(endpoint.uri);
    final messages = StreamIterator<dynamic>(socket);
    await messages.moveNext();
    final hello = decodeHostMessage(messages.current);
    final context = authContext(
      endpoint.id,
      credentials.deviceId,
      hello['challenge'] as String,
      randomToken(),
    );
    socket.add(
      jsonEncode({
        'type': 'auth',
        'deviceId': credentials.deviceId,
        'nonce': context.last,
        'proof': hostMac(credentials.key, ['client', ...context]),
      }),
    );
    await messages.moveNext();
    expect(decodeHostMessage(messages.current)['type'], 'authenticated');
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // WLAN-Aussetzer über 1 s trennen nicht mehr; erst nach
    // HostServer.sessionTimeout ohne Lebenszeichen.
    expect(server.connectedNames, hasLength(2));
    expect(HostServer.sessionTimeout, const Duration(seconds: 15));
    expect(other.connected, isTrue);
    expect(midi.closes, 0);
    expect(server.filter.granted, isTrue);
    expect(midi.sent, isEmpty);
    await messages.cancel();
    await socket.close();
  });

  test('Abbruch während USB-Öffnen gibt den Port wieder frei', () async {
    final credentials = await pair();
    midi.opening = Completer<void>();
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    final connecting = client.connect(credentials);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final cancelled = connecting;
    client.disconnect();
    midi.opening!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(midi.closes, greaterThanOrEqualTo(1));
    await cancelled;
  }, timeout: const Timeout(Duration(seconds: 12)));

  test('USB-Verlust während open belebt keine alte Anmeldung wieder', () async {
    final credentials = await pair();
    midi.opening = Completer<void>();
    final client = HostClient(connectSocket: connectSocket);
    addTearDown(client.dispose);
    final rejected = expectLater(
      client.connect(credentials),
      throwsA(predicate((e) => e.toString().contains('usb_missing'))),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    server.usbLost();
    await rejected;
    final next = HostClient(connectSocket: connectSocket);
    addTearDown(next.dispose);
    final reconnecting = next.connect(credentials);
    midi.opening!.complete();
    await reconnecting;
    expect(client.connected, isFalse);
    expect(next.connected, isTrue);
    expect(midi.opens, 2);
    expect(server.connectedNames, ['Handy']);
  });

  test(
    'Widerruf eines Clients lässt andere Sitzungen und ihren Port bestehen',
    () async {
      final credentials = await pair('Telefon');
      final first = HostClient(connectSocket: connectSocket);
      final second = HostClient(connectSocket: connectSocket);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.connect(credentials);
      await second.connect(await pair('Tablet'));
      await server.revoke(credentials.deviceId);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(first.connected, isFalse);
      expect(second.connected, isTrue);
      expect(server.connectedNames, ['Tablet']);
      expect(server.filter.granted, isTrue);
      expect(midi.closes, 0);
    },
  );

  test('Abfrage ruht am Ende jedes Zyklus für die Statusmeldung', () {
    bool at(int ms) => HostServer.pollActiveAt(Duration(milliseconds: ms));
    expect(at(0), isTrue);
    expect(at(8600), isTrue);
    expect(at(8700), isFalse);
    expect(at(9999), isFalse);
    expect(at(10000), isTrue);
    expect(
      HostServer.pollCycle - HostServer.pollPause,
      greaterThan(HostServer.pollInterval),
    );
  });

  test('Mac-Portname wird um den USB-Namen mit Seriennummer ergänzt', () {
    const ioreg = '''
  |   "USB Product Name" = "ADI-2 DAC (52000001)"
  |   "USB Product Name" = "Keyboard"
''';
    final names = DesktopMidi.parseUsbProductNames(ioreg);
    expect(names, ['ADI-2 DAC (52000001)']);
    expect(DesktopMidi.withUsbName('Port 1', names), 'ADI-2 DAC (52000001)');
    expect(
      DesktopMidi.withUsbName('ADI-2 Pro (56010042)', names),
      'ADI-2 Pro (56010042)',
    );
    expect(
      DesktopMidi.withUsbName('Port 1', [...names, 'ADI-2 Pro (56010042)']),
      'Port 1',
    );
    expect(DesktopMidi.withUsbName('Port 1', const []), 'Port 1');
  });

  test('Neue Abfrage erst nach vollständiger Antwort des Geräts', () {
    Duration ms(int v) => Duration(milliseconds: v);
    // Gerät sendet noch (letzte Nachricht vor 10 ms): warten.
    expect(HostServer.pollDue(ms(500), ms(490), ms(300)), isFalse);
    // Pausen zwischen Antwortteilen bis ~90 ms: nach 60 ms noch warten.
    expect(HostServer.pollDue(ms(500), ms(440), ms(300)), isFalse);
    // Still seit 120 ms und letzte Abfrage lang genug her: fragen.
    expect(HostServer.pollDue(ms(500), ms(380), ms(300)), isTrue);
    // Zu kurz nach der letzten Abfrage: warten.
    expect(HostServer.pollDue(ms(500), ms(400), ms(450)), isFalse);
    // In der Statuspause nie.
    expect(HostServer.pollDue(ms(9000), ms(0), ms(0)), isFalse);
  });

  test('Menüname des erkannten ADI-2', () {
    expect(
      DesktopMidi.displayName('ADI-2 DAC (52000001)'),
      'ADI-2 DAC (52000001)',
    );
    expect(
      DesktopMidi.displayName('ADI-2 Pro (56010042)'),
      'ADI-2 Pro EX (56010042)',
    );
    expect(
      DesktopMidi.displayName('ADI-2 Pro (53000001)'),
      'ADI-2 Pro (53000001)',
    );
    expect(
      DesktopMidi.displayName('ADI-2/4 Pro SE (55000001) Port 1'),
      'ADI-2/4 Pro SE (55000001)',
    );
    expect(DesktopMidi.displayName('Port 1'), 'ADI-2');
  });

  test(
    'Nach einer Änderung fragt der Host sofort ab und lässt die Antwort laufen',
    () async {
      final client = HostClient(connectSocket: connectSocket);
      addTearDown(client.dispose);
      await client.connect(await pair());
      final request = buildRequestAll(0x72);
      final response = buildSetParams(0x72, [const Adi2Param(0, 1, 1)]).single
        ..[5] = Adi2Cmd.paramsToRemote;
      // Gerät bekannt machen und den laufenden Zyklus in eine Antwort führen.
      midi.responses.add(response);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final command = buildSetParams(0x72, [
        const Adi2Param(Adi2Addr.line, OutIdx.mute, 1),
      ]).single;
      final before = midi.sent.length;
      client.sendMidi(command);
      // Das Gerät antwortet laufend (wie bei einer vollständigen Antwort).
      await Future<void>.delayed(const Duration(milliseconds: 30));
      for (var i = 0; i < 12; i++) {
        midi.responses.add(response);
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      final sent = midi.sent.sublist(before);
      expect(sent.first, command);
      // Genau eine Sofortabfrage; die laufende Antwort wird nicht abgebrochen.
      expect(sent.skip(1).where((m) => listEquals(m, request)), hasLength(1));
    },
  );
}

/// Wartet auf einen Zustand statt auf eine feste Zeit (langsame CI-Rechner).
Future<void> _until(
  bool Function() done, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final end = DateTime.now().add(timeout);
  while (!done() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _expectUntil(bool Function() done) async {
  await _until(done);
  expect(
    done(),
    isTrue,
    reason: 'Expected state was not reached within three seconds',
  );
}
