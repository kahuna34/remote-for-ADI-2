import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

class Recorder extends Fake implements Process {
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  final exited = Completer<int>();
  final signals = <ProcessSignal>[];
  bool ignoreTerm = false;
  @override
  int get pid => 12345;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exited.future;
  void finish(int code) {
    if (exited.isCompleted) return;
    exited.complete(code);
    unawaited(output.close());
    unawaited(errors.close());
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if (!ignoreTerm || signal == ProcessSignal.sigkill) finish(0);
    return true;
  }

  void data() => output.add(Uint8List(8));
}

class Rig {
  Rig(this.time) {
    capture = LinuxAnalyzerCapture(
      elapsed: () => time.elapsed,
      deviceName: 'ADI-2 DAC (56010042)',
      deviceRate: () => reportedRate,
      listCards: () async => [2],
      readFile: (path) async {
        if (path.endsWith('stream0')) return stream;
        if (path.endsWith('hw_params')) {
          return hardwareRate == null
              ? 'closed'
              : 'rate: $hardwareRate ($hardwareRate/1)';
        }
        if (path.endsWith('serial')) return '56010042';
        return '';
      },
      readDmi: (_) async => 'Test Linux',
      run: (command, args) async {
        calls.add([command, ...args]);
        if (command == 'pactl' && args.contains('sources')) {
          discoveries.add(time.elapsed);
          if (discoveryBarrier != null) await discoveryBarrier!.future;
          if (discoveryError) throw StateError('PipeWire unavailable');
          return ProcessResult(
            1,
            0,
            jsonEncode(
              sourcePresent
                  ? [
                      {
                        'name': 'alsa_input.usb-RME_ADI-2_DAC_56010042',
                        'description': 'ADI-2 DAC (56010042)',
                        'sample_specification': 'float32le 2ch 48000Hz',
                        'properties': {
                          'alsa.card': '2',
                          'device.serial': '56010042',
                        },
                      },
                    ]
                  : [],
            ),
            '',
          );
        }
        if (args.contains('source-outputs')) {
          return ProcessResult(
            1,
            0,
            jsonEncode([
              {
                'sample_specification': 'float32le 2ch 88200Hz',
                'properties': {'application.process.id': '12345'},
              },
            ]),
            '',
          );
        }
        return ProcessResult(1, 0, '', '');
      },
      startProcess: (command, args) async {
        launches.add([command, ...args]);
        if (spawnBarrier != null) return spawnBarrier!.future;
        final process = Recorder();
        processes.add(process);
        return process;
      },
    );
    capture.events.listen(events.add);
  }
  final FakeAsync time;
  late final LinuxAnalyzerCapture capture;
  int? hardwareRate = 44100, reportedRate;
  String stream =
      'RME ADI-2 DAC\nPlayback:\n  Status: Stop\nCapture:\n  Status: Stop';
  bool sourcePresent = true, discoveryError = false;
  Completer<void>? discoveryBarrier;
  Completer<Process>? spawnBarrier;
  final calls = <List<String>>[], launches = <List<String>>[];
  final processes = <Recorder>[];
  final discoveries = <Duration>[];
  final events = <Map<String, dynamic>>[];
  void start() {
    unawaited(capture.start());
    time.flushMicrotasks();
  }

  void dispose() {
    unawaited(capture.dispose());
    time.flushMicrotasks();
  }
}

void main() {
  test('rate safety exemption contains only live analyzer capture PIDs', () {
    fakeAsync((time) {
      final rig = Rig(time);
      expect(isLinuxAnalyzerCapture(12345), false);
      rig.start();
      expect(isLinuxAnalyzerCapture(rig.processes.single.pid), true);
      expect(isLinuxAnalyzerCapture(54321), false);
      rig.dispose();
      expect(isLinuxAnalyzerCapture(12345), false);
    });
  });
  test('ALSA parser uses active clock, never the advertised rate list', () {
    expect(
      parseLinuxAlsaState(
        'Playback:\n Rates: 48000, 96000\nCapture:\n Status: Running\n Momentary freq = 88200 Hz',
        'closed',
        'closed',
      ).rate,
      88200,
    );
    expect(
      parseLinuxAlsaState(
        'Capture:\n Momentary freq = 48000 Hz',
        'closed',
        'rate: 44100 (44100/1)',
      ).rate,
      44100,
    );
    expect(
      parseLinuxAlsaState(
        'Playback:\n Rates: 44100, 48000',
        'closed',
        'closed',
      ).rate,
      isNull,
    );
  });

  test('ALSA clock precedes device rate and PipeWire default; route rate changes restart silently', () {
    fakeAsync((time) {
      final rig = Rig(time)..reportedRate = 192000;
      rig.start();
      expect(rig.launches.single, contains('--rate=44100'));
      expect(rig.launches.single, isNot(contains('--rate=48000')));
      time.elapse(const Duration(milliseconds: 1900));
      rig.processes.single.data();
      time.flushMicrotasks();
      rig.hardwareRate = 96000;
      time.elapse(const Duration(milliseconds: 100));
      expect(rig.launches, hasLength(2));
      expect(rig.launches.last, contains('--rate=96000'));
      expect(rig.processes.first.signals, [ProcessSignal.sigterm]);
      expect(rig.events.where((e) => e.containsKey('status')), isEmpty);
      rig.dispose();
    });
  });

  test('device rate fallback and unknown rate never use source.rate', () {
    fakeAsync((time) {
      final rig = Rig(time)
        ..hardwareRate = null
        ..reportedRate = 176400;
      rig.start();
      expect(rig.launches.single, contains('--rate=176400'));
      rig.dispose();
      final unknown = Rig(time)..hardwareRate = null;
      unknown.start();
      final args = unknown.launches.single;
      expect(args.any((s) => s.startsWith('--rate')), isFalse);
      expect(args.join(' '), isNot(contains('node.rate')));
      expect(args.join(' '), isNot(contains('node.force-rate')));
      expect(args, contains('--fix-rate'));
      unknown.processes.single.data();
      time.flushMicrotasks();
      time.elapse(const Duration(milliseconds: 100));
      expect(
        unknown.events.where((e) => e['pcm'] != null).first['sampleRate'],
        88200,
      );
      unknown.dispose();
    });
  });

  test('a stalled live recorder is suspended/resumed once then restarted after >2s', () {
    fakeAsync((time) {
      final rig = Rig(time);
      rig.start();
      time.elapse(const Duration(seconds: 2));
      expect(rig.launches, hasLength(1));
      time.elapse(const Duration(milliseconds: 250));
      expect(rig.launches, hasLength(2));
      final suspend = rig.calls
          .where((c) => c.contains('suspend-source'))
          .toList();
      expect(suspend.map((c) => c.last), ['1', '0']);
      expect(rig.processes.first.signals, [ProcessSignal.sigterm]);
      rig.dispose();
    });
  });

  test(
    'errors retry after 1, 2, 4, then 5 seconds; stop/dispose cancel retries',
    () {
      fakeAsync((time) {
        final rig = Rig(time)..discoveryError = true;
        rig.start();
        for (final seconds in [1, 2, 4, 5, 5]) {
          final before = rig.discoveries.length;
          time.elapse(Duration(milliseconds: seconds * 1000 - 1));
          expect(rig.discoveries.length, before);
          time.elapse(const Duration(milliseconds: 1));
          expect(rig.discoveries.length, before + 1);
        }
        unawaited(rig.capture.stop());
        time.flushMicrotasks();
        final before = rig.discoveries.length;
        time.elapse(const Duration(seconds: 30));
        expect(rig.discoveries.length, before);
        rig.start();
        rig.dispose();
        final disposed = rig.discoveries.length;
        time.elapse(const Duration(seconds: 30));
        expect(rig.discoveries.length, disposed);
      });
    },
  );

  test('missing source with active ALSA is deviceBusy and probes only every 10 seconds', () {
    fakeAsync((time) {
      final rig = Rig(time)..sourcePresent = false;
      rig.start();
      expect(rig.events.single['status'], 'deviceBusy');
      expect(rig.launches, isEmpty);
      time.elapse(const Duration(milliseconds: 9999));
      expect(rig.discoveries, hasLength(1));
      time.elapse(const Duration(milliseconds: 1));
      expect(rig.discoveries, hasLength(2));
      rig.dispose();
    });
  });

  test('busy stderr uses the same 10 second backoff', () {
    fakeAsync((time) {
      final rig = Rig(time);
      rig.start();
      rig.processes.single.errors.add(utf8.encode('Device or resource busy'));
      time.flushMicrotasks();
      rig.processes.single.finish(1);
      time.flushMicrotasks();
      expect(rig.events.single['status'], 'deviceBusy');
      time.elapse(const Duration(seconds: 9));
      expect(rig.launches, hasLength(1));
      time.elapse(const Duration(seconds: 1));
      expect(rig.launches, hasLength(2));
      rig.dispose();
    });
  });

  test(
    'stop during discovery prevents spawning, including overlapping starts',
    () {
      fakeAsync((time) {
        final barrier = Completer<void>();
        final rig = Rig(time)..discoveryBarrier = barrier;
        rig.start();
        rig.start();
        var stopped = false;
        unawaited(rig.capture.stop().then((_) => stopped = true));
        time.flushMicrotasks();
        barrier.complete();
        time.flushMicrotasks();
        expect(stopped, isTrue);
        expect(rig.launches, isEmpty);
        time.elapse(const Duration(seconds: 30));
        expect(rig.launches, isEmpty);
        rig.dispose();
      });
    },
  );

  test(
    'stop waits for a pending Process.start and kills its late recorder',
    () {
      fakeAsync((time) {
        final spawned = Completer<Process>();
        final rig = Rig(time)..spawnBarrier = spawned;
        rig.start();
        var stopped = false;
        unawaited(rig.capture.stop().then((_) => stopped = true));
        time.flushMicrotasks();
        expect(stopped, isFalse);
        final process = Recorder();
        spawned.complete(process);
        time.flushMicrotasks();
        expect(process.signals, [ProcessSignal.sigterm]);
        expect(stopped, isTrue);
        expect(rig.events, isEmpty);
        rig.dispose();
      });
    },
  );

  test('pw-record fallback without a known rate follows its WAV/AU clock', () {
    fakeAsync((time) {
      final process = Recorder();
      final argsSeen = <String>[];
      final events = <Map<String, dynamic>>[];
      final capture = LinuxAnalyzerCapture(
        elapsed: () => time.elapsed,
        listCards: () async => [],
        readDmi: (_) async => 'Test Linux',
        run: (_, _) async => ProcessResult(
          1,
          0,
          '[{"name":"RME_ADI-2","sample_specification":"float32le 2ch 48000Hz"}]',
          '',
        ),
        startProcess: (command, args) async {
          if (command == 'parec') {
            throw ProcessException(command, args, 'missing', 2);
          }
          expect(command, 'pw-record');
          argsSeen.addAll(args);
          return process;
        },
      );
      capture.events.listen(events.add);
      unawaited(capture.start());
      time.flushMicrotasks();
      expect(argsSeen, isNot(contains('--rate')));
      expect(argsSeen.join(' '), isNot(contains('node.rate')));
      expect(argsSeen.join(' '), isNot(contains('node.force-rate')));
      final header = ByteData(24)
        ..setUint32(0, 0x2e736e64)
        ..setUint32(4, 24)
        ..setUint32(8, 0xffffffff)
        ..setUint32(12, 6)
        ..setUint32(16, 96000)
        ..setUint32(20, 2);
      process.output.add([...header.buffer.asUint8List(), ...Uint8List(8)]);
      time.flushMicrotasks();
      time.elapse(const Duration(milliseconds: 100));
      expect(events.first['sampleRate'], 96000);
      unawaited(capture.dispose());
      time.flushMicrotasks();
    });
  });

  test(
    'usbUnavailable retries automatically and stops probing after dispose',
    () {
      fakeAsync((time) {
        final rig = Rig(time)
          ..sourcePresent = false
          ..hardwareRate = null;
        rig.start();
        expect(rig.events.single['status'], 'usbUnavailable');
        for (final seconds in [1, 2, 4, 5]) {
          final before = rig.discoveries.length;
          time.elapse(Duration(seconds: seconds));
          expect(rig.discoveries.length, before + 1);
        }
        rig.dispose();
        final before = rig.discoveries.length;
        time.elapse(const Duration(seconds: 30));
        expect(rig.discoveries.length, before);
      });
    },
  );

  test('a recorder ignoring SIGTERM receives SIGKILL after 500ms', () {
    fakeAsync((time) {
      final rig = Rig(time);
      rig.start();
      rig.processes.single.ignoreTerm = true;
      unawaited(rig.capture.stop());
      time.flushMicrotasks();
      time.elapse(const Duration(milliseconds: 499));
      expect(rig.processes.single.signals, [ProcessSignal.sigterm]);
      time.elapse(const Duration(milliseconds: 1));
      expect(rig.processes.single.signals, [
        ProcessSignal.sigterm,
        ProcessSignal.sigkill,
      ]);
      rig.dispose();
    });
  });
}
