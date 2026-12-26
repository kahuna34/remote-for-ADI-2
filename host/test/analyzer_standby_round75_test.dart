import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_host/isolated_host_analyzer.dart';
import 'package:adi2_host/linux_audio_rate.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/linux_capture_standby.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/linux_capture_standby_round75_test.dart' show StandbyRig;
import 'analyzer_capture_fake.dart';
import 'host_socket_fake.dart';
import 'linux_audio_rate_fake.dart';

class _ObservedAnalyzer extends HostAnalyzer {
  _ObservedAnalyzer() : super(capture: FakeAnalyzerCapture());
  final permissions = <bool>[];
  @override
  void allowStandby(bool enabled) => permissions.add(enabled);
  bool get allowed => permissions.lastOrNull ?? false;
}

class _Midi implements HostMidiPort {
  final input = StreamController<Uint8List>.broadcast();
  final sent = <Uint8List>[];
  @override
  Stream<Uint8List> get packets => input.stream;
  @override
  Future<String> open() async => 'ADI-2 DAC test';
  @override
  Future<void> close() async {}
  @override
  void send(Uint8List data) => sent.add(data);
  void source(int address, int value, {int model = 0x71}) => input.add(
    buildSetParams(model, [Adi2Param(address, OutIdx.source, value)]).single
      ..[5] = Adi2Cmd.paramsToRemote,
  );
  void status({int active = 0, bool lock = false, int model = 0x71}) =>
      input.add(
        Uint8List.fromList([
          0xf0,
          ...rmeVendor,
          model,
          Adi2Cmd.status,
          active,
          lock ? 2 : 0,
          ...List.filled(11, 0),
          0xf7,
        ]),
      );
}

class _WorkerCapture extends LinuxHostAnalyzerCapture {
  _WorkerCapture(this.observer) {
    control.listen((_) => throw StateError('Test worker exit'));
    observer.send(['control', control.sendPort]);
  }
  final SendPort observer;
  final control = ReceivePort();
  final input = StreamController<dynamic>.broadcast();
  @override
  Stream<dynamic> get events => input.stream;
  @override
  Future<void> start() async => observer.send(['start', standbyAllowed]);
  @override
  Future<void> stop() async => observer.send(['stop', standbyAllowed]);
  @override
  Future<void> dispose() async {
    control.close();
    await input.close();
    await super.dispose();
  }
}

IsolatedHostAnalyzer _worker(SendPort observer) =>
    IsolatedHostAnalyzer(captureFactory: () => _WorkerCapture(observer));

Future<void> _turn() => Future<void>.delayed(Duration.zero);

void main() {
  test('log detail is one short line without serials', () {
    expect(
      hostLogDetail('Capture ended (1).\n usb_(56010042)  gone'),
      'Capture ended (1). usb_(…) gone',
    );
    expect(hostLogDetail('x' * 300).length, 161);
  });

  test('standby source values match the source list of the app', () {
    for (final phones in [false, true]) {
      final options = outputParams(
        Adi2Variant.dac,
        phones: phones,
      ).firstWhere((d) => d.index == OutIdx.source).options!;
      expect(options[dacSourceAuto], 'Auto');
      expect(options[dacSourceUsb], 'USB');
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final source in [null, -1, 0, 1, 2, 3, 4, 5, 6]) {
    for (final lock in [false, true]) {
      test('shared eligibility source=$source lock=$lock', () {
        final status = Adi2Status([0, lock ? 2 : 0, 0, 0, 0]);
        bool allowed({
          bool dac = true,
          bool connected = true,
          bool pending = false,
          Adi2Status? reported,
        }) => linuxCaptureStandbyAllowed(
          isDac: dac,
          connected: connected,
          status: reported ?? status,
          confirmedSource: source,
          sourceWritePending: pending,
        );
        expect(
          allowed(),
          source == dacSourceUsb || source == dacSourceAuto && !lock,
        );
        expect(allowed(dac: false), false);
        expect(allowed(connected: false), false);
        expect(allowed(pending: true), false);
        expect(allowed(reported: Adi2Status([])), false);
        expect(allowed(reported: Adi2Status([3, 0, 0, 0, 0])), false);
        if (source == dacSourceAuto) {
          expect(allowed(reported: Adi2Status([0])), false);
        }
      });
    }
  }

  test('root and child evaluate own confirmed output without audioRate; writes and loss reset', () async {
    final pairing = HostPairing();
    final rootMidi = _Midi(), childMidi = _Midi();
    final rootAnalyzer = _ObservedAnalyzer(),
        childAnalyzer = _ObservedAnalyzer();
    final root = HostServer(
      id: 'test',
      name: 'Test host',
      pairing: pairing,
      midi: rootMidi,
      persist: () async {},
      analyzer: rootAnalyzer,
    )..describeDevice('a', 'ADI-2 DAC A');
    final child = HostServer(
      id: 'test',
      name: 'Test host',
      pairing: pairing,
      midi: childMidi,
      persist: () async {},
      analyzer: childAnalyzer,
    )..describeDevice('b', 'ADI-2 DAC B');
    root.addDevice(child);
    Future<WebSocket> connect(Uri _) async {
      final client = FakeHostSocket(), server = FakeHostSocket();
      client.peer = server;
      server.peer = client;
      root.accept(server);
      return client;
    }

    final endpoint = HostEndpoint(
      id: 'test',
      name: 'Test host',
      address: '127.0.0.1',
      port: hostDefaultPort,
    );
    final a = HostClient(connectSocket: connect),
        b = HostClient(connectSocket: connect);
    try {
      final credentials = await HostClient.pair(
        endpoint,
        pairing.issue(),
        'Test',
        connectSocket: connect,
      );
      await a.connect(credentials.forDevice('a'));
      await b.connect(credentials.forDevice('b'));
      rootMidi.source(3, dacSourceUsb);
      rootMidi.status();
      childMidi.source(3, 1);
      childMidi.source(6, dacSourceAuto);
      childMidi.status();
      await _turn();
      expect(rootAnalyzer.allowed, true);
      expect(childAnalyzer.allowed, false);
      final count = rootAnalyzer.permissions.length;
      rootMidi.status();
      await _turn();
      expect(rootAnalyzer.permissions.length, count);
      childMidi.status(active: 1);
      await _turn();
      expect(childAnalyzer.allowed, true);
      childMidi.status(active: 1, lock: true);
      await _turn();
      expect(childAnalyzer.allowed, false);
      // A same-value USB write must revoke standby until device readback.
      a.sendMidi(
        buildSetParams(0x71, [
          const Adi2Param(3, OutIdx.source, dacSourceUsb),
        ]).single,
      );
      await _turn();
      expect(rootAnalyzer.allowed, false);
      rootMidi.status();
      await _turn();
      expect(rootAnalyzer.allowed, false);
      rootMidi.source(3, dacSourceUsb);
      await _turn();
      expect(rootAnalyzer.allowed, true);
      rootMidi.status(model: 0x72);
      await _turn();
      expect(rootAnalyzer.allowed, false);
      rootMidi.status();
      await _turn();
      expect(rootAnalyzer.allowed, true);
      childMidi.status(active: 1);
      await _turn();
      expect(childAnalyzer.allowed, true);
      root.usbLost();
      expect(rootAnalyzer.allowed, false);
      expect(childAnalyzer.allowed, true);
      child.usbLost();
      expect(childAnalyzer.allowed, false);
    } finally {
      a.dispose();
      b.dispose();
      await root.stop();
      await rootMidi.input.close();
      await childMidi.input.close();
      await (rootAnalyzer.capture as FakeAnalyzerCapture).input.close();
      await (childAnalyzer.capture as FakeAnalyzerCapture).input.close();
    }
  });

  test('worker forwards permission changes once and retains permission after worker replacement', () async {
    final observed = ReceivePort();
    final messages = <List>[];
    final pending = <Completer<List>>[];
    final sub = observed.listen((dynamic message) {
      messages.add(message as List);
      if (pending.isNotEmpty) pending.removeAt(0).complete(message);
    });
    Future<void> until(bool Function() check) async {
      while (!check()) {
        final next = Completer<List>();
        pending.add(next);
        await next.future.timeout(const Duration(seconds: 5));
      }
    }

    final analyzer = _worker(observed.sendPort);
    final failed = Completer<void>();
    void send(String type, Map<String, dynamic> _) {
      if (type == 'analyzer_error' && !failed.isCompleted) failed.complete();
    }

    try {
      analyzer.allowStandby(true);
      await analyzer.start('a', AnalyzerBandResolution.third, send);
      await until(() => messages.any((m) => m.first == 'start'));
      expect(messages.last, ['start', true]);
      analyzer.allowStandby(false);
      analyzer.allowStandby(false);
      await analyzer.restart();
      await until(() => messages.where((m) => m.first == 'start').length == 2);
      expect(messages.last, ['start', false]);
      analyzer.allowStandby(true);
      await analyzer.restart();
      await until(() => messages.where((m) => m.first == 'start').length == 3);
      expect(messages.last, ['start', true]);
      final control =
          messages.firstWhere((m) => m.first == 'control')[1] as SendPort;
      control.send('exit');
      await failed.future.timeout(const Duration(seconds: 5));
      await analyzer.start('a', AnalyzerBandResolution.third, send);
      await until(() => messages.where((m) => m.first == 'start').length == 4);
      expect(messages.last, ['start', true]);
      await analyzer.pauseCapture();
      await analyzer.resumeCapture();
      await until(() => messages.where((m) => m.first == 'start').length == 5);
      expect(messages.last, ['start', true]);
    } finally {
      await analyzer.dispose();
      await sub.cancel();
      observed.close();
    }
  });

  test('device rate change with standby keeps PCM closed and reports deferred rate', () {
    final language = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    try {
      fakeAsync((time) {
        final r = StandbyRig(time);
        final analyzer = HostAnalyzer(
          capture: LinuxHostAnalyzerCapture(capture: r.capture),
          now: () => time.elapsed,
        );
        final system = FakeAudioSystem()..enableDeviceRate(recording: false);
        final audio = LinuxAudioRate(
          system: system,
          configHome: '/config',
          saveForced: (_) async {},
          stopCaptures: () async {
            await analyzer.pauseCapture();
          },
          withCapturesPaused: (action) async {
            final changed = await analyzer.pauseCapture();
            try {
              await action();
            } finally {
              if (changed) await analyzer.resumeCapture();
            }
          },
        );
        unawaited(analyzer.start('a', AnalyzerBandResolution.third, (_, _) {}));
        unawaited(audio.detect());
        time.flushMicrotasks();
        unawaited(
          audio.deviceState(
            name: 'ADI-2 DAC (12345678)',
            dac: true,
            source: 0,
            spdifRate: null,
          ),
        );
        time.flushMicrotasks();
        var done = false;
        unawaited(
          audio
              .configure(rate: 96000, follow: false, confirmed: true)
              .then((_) => done = true),
        );
        r.tick(2500);
        expect(done, true);
        expect(audio.result, 'Eingestellt. Gilt, sobald Audio läuft.');
        expect(audio.abandoned, false);
        expect(system.nodeRate(20), 96000);
        expect(system.nodeRate(21), 96000);
        expect(r.launches, isEmpty);
        unawaited(audio.shutdown());
        r.tick(1000);
        audio.dispose();
        unawaited(analyzer.dispose());
        time.flushMicrotasks();
        expect(time.periodicTimerCount, 0);
      });
    } finally {
      AppLang.instance.language = language;
    }
  });

  test('pause/resume in standby keeps clients, emits no error and never starts a recorder', () {
    fakeAsync((time) {
      final r = StandbyRig(time);
      final capture = LinuxHostAnalyzerCapture(capture: r.capture);
      final analyzer = HostAnalyzer(capture: capture, now: () => time.elapsed);
      final types = <String>[];
      analyzer.allowStandby(true);
      expect(capture.standbyAllowed, true);
      unawaited(
        analyzer.start(
          'a',
          AnalyzerBandResolution.third,
          (type, _) => types.add(type),
        ),
      );
      time.flushMicrotasks();
      r.tick(300);
      expect(types, contains('analyzer_frame'));
      expect(r.launches, isEmpty);
      unawaited(analyzer.pauseCapture());
      time.flushMicrotasks();
      expect(time.periodicTimerCount, 0);
      final count = types.length;
      r.tick(200);
      expect(types.length, count);
      unawaited(analyzer.resumeCapture());
      time.flushMicrotasks();
      r.tick(300);
      expect(types.length, greaterThan(count));
      expect(types, isNot(contains('analyzer_error')));
      expect(r.launches, isEmpty);
      unawaited(analyzer.dispose());
      time.flushMicrotasks();
      expect(time.periodicTimerCount, 0);
    });
  });
}
