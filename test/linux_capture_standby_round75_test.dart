import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'linux_capture_round71_test.dart' show Recorder;

class _Sink extends Fake implements IOSink {
  @override
  void add(List<int> data) {}
  @override
  Future<void> flush() async {}
  @override
  Future<void> close() async {}
}

class _Tone extends Recorder {
  @override
  final IOSink stdin = _Sink();
}

class StandbyRig {
  StandbyRig(this.time) {
    capture = LinuxAnalyzerCapture(
      allowStandby: () => allowed,
      onStandbyChanged: changes.add,
      deviceRate: () => fallbackRate,
      elapsed: () => time.elapsed,
      readDmi: (_) async {
        dmiReads++;
        return 'Test Linux';
      },
      listCards: () async => [],
      readFile: (path) async {
        reads.add(path);
        if (path.endsWith('pcm0p/sub0/status')) {
          await readBarrier?.future;
          if (unreadable) throw const FileSystemException('unreadable');
          return playback == 'closed' ? 'closed\n' : 'state: $playback\n';
        }
        if (path.endsWith('pcm0c/sub0/status')) return captureStatus;
        if (path.endsWith('hw_params')) {
          return hardwareRate == null ? 'closed' : 'rate: $hardwareRate';
        }
        return '';
      },
      run: (command, args) async {
        calls.add([command, ...args]);
        if (args.contains('sources') || args.contains('sinks')) {
          if (sourcesFailure) throw TimeoutException('pactl');
          return ProcessResult(
            1,
            0,
            jsonEncode(
              present
                  ? [
                      {
                        'index': 42,
                        'name': 'alsa_input.usb-RME_ADI-2_DAC_test',
                        'description': 'ADI-2 DAC test',
                        'sample_specification':
                            'float32le ${channels}ch 48000Hz',
                        'properties': {if (card) cardKey: '2'},
                      },
                    ]
                  : [],
            ),
            '',
          );
        }
        if (args.contains('source-outputs')) {
          await outputsBarrier?.future;
          if (outputsFailure) throw StateError('pactl failed');
          return ProcessResult(
            1,
            shortFallback && args.contains('json') ? 1 : 0,
            args.contains('short') ? shortOutputs : jsonEncode(outputs),
            '',
          );
        }
        if (args.contains('suspend-source')) {
          if (args.last == '1') {
            expect(recorders.every((r) => r.exited.isCompleted), true);
            await suspendBarrier?.future;
          }
          if (suspendFailure) throw StateError('suspend failed');
        }
        return ProcessResult(1, 0, '', '');
      },
      startProcess: (command, args) async {
        launches.add([command, ...args]);
        if (command == 'pacat') {
          if (toneFailure) throw StateError('tone failed');
          final tone = _Tone();
          tones.add(tone);
          return tone;
        }
        if (spawnFailure) throw StateError('spawn failed');
        final recorder = await spawnBarrier?.future ?? Recorder();
        recorders.add(recorder);
        return recorder;
      },
    );
    capture.events.listen(events.add);
  }
  final FakeAsync time;
  late final LinuxAnalyzerCapture capture;
  bool allowed = true, card = true, present = true, unreadable = false;
  bool sourcesFailure = false;
  bool outputsFailure = false, suspendFailure = false, shortFallback = false;
  bool toneFailure = false, spawnFailure = false;
  String playback = 'closed', captureStatus = 'state: RUNNING';
  String cardKey = 'alsa.card', shortOutputs = '';
  int channels = 2, dmiReads = 0;
  int? hardwareRate = 48000, fallbackRate = 48000;
  List<dynamic> outputs = [];
  Completer<void>? readBarrier, outputsBarrier, suspendBarrier;
  Completer<Recorder>? spawnBarrier;
  final recorders = <Recorder>[], tones = <_Tone>[];
  final calls = <List<String>>[], launches = <List<String>>[];
  final events = <Map<String, dynamic>>[];
  final changes = <bool>[];
  final reads = <String>[];
  Iterable<Map<String, dynamic>> get pcm =>
      events.where((e) => e['pcm'] != null);
  Iterable<Map<String, dynamic>> get errors =>
      events.where((e) => e['status'] != null);
  List<String> get suspends => calls
      .where((c) => c.contains('suspend-source'))
      .map((c) => c.last)
      .toList();
  void start() {
    unawaited(capture.start());
    time.flushMicrotasks();
  }

  void tick([int ms = 100]) => time.elapse(Duration(milliseconds: ms));
  void feed() {
    final data = ByteData(4800 * channels * 4);
    for (var i = 0; i < data.lengthInBytes; i += 4) {
      data.setFloat32(i, .25, Endian.little);
    }
    recorders.last.output.add(data.buffer.asUint8List());
    time.flushMicrotasks();
    tick();
  }

  void dispose() {
    unawaited(capture.dispose());
    time.flushMicrotasks();
    expect(recorders.every((r) => r.exited.isCompleted), true);
    expect(isLinuxAnalyzerCapture(12345), false);
    expect(time.periodicTimerCount, 0);
  }
}

void main() {
  test('idle start sends near-zero silence with metadata, no recorder or polling processes', () {
    fakeAsync((time) {
      final r = StandbyRig(time)..channels = 6;
      r.start();
      expect(r.launches, isEmpty);
      expect(r.suspends, ['1', '0']);
      final calls = r.calls.length;
      r.tick(1000);
      expect(r.pcm.length, inInclusiveRange(59, 60));
      final e = r.pcm.first;
      expect(e['channels'], 6);
      expect(e['sampleRate'], 48000);
      expect(e['routeVerified'], true);
      expect(e['device'], 'ADI-2 DAC test');
      expect((e['calibrationIdentity'] as Map)['hostModel'], 'Test Linux');
      expect(
        (e['pcm'] as List).every((v) => v.abs() <= LinuxStandbySilence.peak),
        true,
      );
      expect((e['pcm'] as List).any((v) => v != 0), true);
      expect(r.calls.length, calls);
      expect(r.errors, isEmpty);
      expect(r.changes, [true]);
      r.dispose();
    });
  });

  for (final (rate, fallback, expected) in [
    (null, 96000, 96000),
    (null, null, 48000),
  ]) {
    test('standby rate fallback $expected', () {
      fakeAsync((time) {
        final r = StandbyRig(time)
          ..hardwareRate = rate
          ..fallbackRate = fallback;
        r.start();
        r.tick();
        expect(r.pcm.first['sampleRate'], expected);
        r.dispose();
      });
    });
  }

  for (final state in ['RUNNING', 'DRAINING']) {
    test(
      '$state resumes known route at fresh rate, sends silence until real PCM',
      () {
        fakeAsync((time) {
          final r = StandbyRig(time)..cardKey = 'api.alsa.card';
          r.start();
          r.tick();
          final identity = r.pcm.first['calibrationIdentity'];
          final calls = r.calls.length;
          r.hardwareRate = 96000;
          r.playback = state;
          r.tick();
          expect(r.launches.single, contains('--rate=96000'));
          expect(r.calls.length, calls);
          expect(r.dmiReads, 2);
          expect(isLinuxAnalyzerCapture(12345), true);
          final before = r.pcm.length;
          r.tick();
          expect(r.pcm.length, greaterThan(before));
          expect(
            (r.pcm.last['pcm'] as List).every(
              (v) => v.abs() <= LinuxStandbySilence.peak,
            ),
            true,
          );
          // Without an earlier recording the silence takes the fresh rate.
          expect(r.pcm.last['sampleRate'], 96000);
          r.feed();
          expect((r.pcm.last['pcm'] as List).first, .25);
          expect(r.pcm.last['sampleRate'], 96000);
          expect(r.pcm.last['calibrationIdentity'], identity);
          expect(r.errors, isEmpty);
          expect(r.changes, [true, false]);
          r.dispose();
        });
      },
    );
  }

  for (final state in ['closed', 'OPEN', 'SETUP']) {
    test('$state immediately ends recorder before suspend/resume', () {
      fakeAsync((time) {
        final r = StandbyRig(time)..playback = 'RUNNING';
        r.start();
        r.playback = state;
        r.tick();
        expect(r.recorders.single.exited.isCompleted, true);
        expect(r.suspends, ['1', '0']);
        expect(isLinuxAnalyzerCapture(12345), false);
        expect(r.errors, isEmpty);
        r.tick();
        expect(r.pcm, isNotEmpty);
        r.dispose();
      });
    });
  }

  for (final state in ['PREPARED', 'XRUN', 'PAUSED', 'SUSPENDED']) {
    test(
      '$state needs uninterrupted 500ms, playback resets the grace period',
      () {
        fakeAsync((time) {
          final r = StandbyRig(time)..playback = 'RUNNING';
          r.start();
          r.playback = state;
          r.tick(400);
          expect(r.recorders.single.exited.isCompleted, false);
          r.playback = 'RUNNING';
          r.tick();
          r.playback = state;
          r.tick(500);
          expect(r.suspends, isEmpty);
          r.tick();
          expect(r.suspends, ['1', '0']);
          r.dispose();
        });
      },
    );
  }

  test('OPEN/SETUP/PREPARED never open a recorder in standby; permission change does', () {
    fakeAsync((time) {
      final r = StandbyRig(time);
      r.start();
      for (final state in ['OPEN', 'SETUP', 'PREPARED']) {
        r.playback = state;
        r.tick(300);
        expect(r.launches, isEmpty);
      }
      r.allowed = false;
      r.tick();
      expect(r.launches, hasLength(1));
      r.dispose();
    });
  });

  for (final reason in ['disabled', 'no card', 'unreadable']) {
    test('$reason never enters standby', () {
      fakeAsync((time) {
        final r = StandbyRig(time)
          ..allowed = reason != 'disabled'
          ..card = reason != 'no card'
          ..unreadable = reason == 'unreadable';
        r.start();
        r.tick(700);
        expect(r.launches, hasLength(1));
        expect(r.recorders.single.exited.isCompleted, false);
        expect(r.suspends, isEmpty);
        r.dispose();
      });
    });
  }

  test(
    'unreadable status breaks grace period and leaves running capture alone',
    () {
      fakeAsync((time) {
        final r = StandbyRig(time)..playback = 'RUNNING';
        r.start();
        r.playback = 'XRUN';
        r.tick(400);
        r.unreadable = true;
        r.tick(600);
        expect(r.suspends, isEmpty);
        r.unreadable = false;
        r.tick(500);
        expect(r.suspends, isEmpty);
        r.tick();
        expect(r.suspends, ['1', '0']);
        r.dispose();
      });
    },
  );

  for (final ref in [
    42,
    '42',
    'alsa_input.usb-RME_ADI-2_DAC_test',
    null,
    {'index': 42},
    42.0,
    '',
  ]) {
    test('another recording or unknown source $ref prevents suspend', () {
      fakeAsync((time) {
        final r = StandbyRig(time)
          ..outputs = [
            {'source': ref},
          ];
        r.start();
        expect(r.launches, isEmpty);
        expect(r.suspends, isEmpty);
        r.tick();
        expect(r.pcm, isNotEmpty);
        r.dispose();
      });
    });
  }

  for (final occupied in [false, true]) {
    test('short source-output fallback occupied=$occupied', () {
      fakeAsync((time) {
        final r = StandbyRig(time)
          ..shortFallback = true
          ..shortOutputs = occupied
              ? '7\t42\t9\tprotocol-native'
              : '7\t43\t9\tprotocol-native';
        r.start();
        expect(r.suspends, occupied ? isEmpty : ['1', '0']);
        r.dispose();
      });
    });
  }

  for (final failure in ['outputs', 'suspend', 'closed PCM', 'unknown PCM']) {
    test('$failure is best effort, no capture error', () {
      fakeAsync((time) {
        final r = StandbyRig(time)
          ..outputsFailure = failure == 'outputs'
          ..suspendFailure = failure == 'suspend'
          ..captureStatus = failure == 'closed PCM'
              ? 'closed'
              : failure == 'unknown PCM'
              ? '?'
              : 'state: RUNNING';
        r.start();
        r.tick();
        expect(r.suspends, failure == 'suspend' ? ['1', '0'] : isEmpty);
        expect(r.errors, isEmpty);
        expect(r.pcm, isNotEmpty);
        r.dispose();
      });
    });
  }

  for (final disposing in [false, true]) {
    test('stop/dispose during suspend always resumes and waits for entry', () {
      fakeAsync((time) {
        final r = StandbyRig(time)..suspendBarrier = Completer<void>();
        r.start();
        expect(r.suspends, ['1']);
        var done = false;
        unawaited(
          (disposing ? r.capture.dispose() : r.capture.stop()).then(
            (_) => done = true,
          ),
        );
        time.flushMicrotasks();
        expect(done, false);
        r.tick();
        final count = r.events.length;
        r.suspendBarrier!.complete();
        time.flushMicrotasks();
        expect(done, true);
        expect(r.suspends, ['1', '0']);
        r.tick(3000);
        expect(r.events.length, count);
        expect(time.periodicTimerCount, 0);
        if (!disposing) r.dispose();
      });
    });
    test(
      'stop/dispose during resume kills delayed recorder and stops silence',
      () {
        fakeAsync((time) {
          final r = StandbyRig(time);
          r.start();
          r.spawnBarrier = Completer<Recorder>();
          r.playback = 'RUNNING';
          r.tick();
          var done = false;
          unawaited(
            (disposing ? r.capture.dispose() : r.capture.stop()).then(
              (_) => done = true,
            ),
          );
          time.flushMicrotasks();
          expect(done, false);
          final recorder = Recorder();
          r.spawnBarrier!.complete(recorder);
          time.flushMicrotasks();
          expect(done, true);
          expect(recorder.exited.isCompleted, true);
          final count = r.events.length;
          r.tick(3000);
          expect(r.events.length, count);
          expect(time.periodicTimerCount, 0);
          if (!disposing) r.dispose();
        });
      },
    );
  }

  test(
    'stop before suspend rechecks token; late playback also prevents suspend',
    () {
      fakeAsync((time) {
        final r = StandbyRig(time)..outputsBarrier = Completer<void>();
        r.start();
        unawaited(r.capture.stop());
        time.flushMicrotasks();
        r.outputsBarrier!.complete();
        time.flushMicrotasks();
        expect(r.suspends, isEmpty);
        r.dispose();
        final late = StandbyRig(time)..outputsBarrier = Completer<void>();
        late.start();
        late.playback = 'RUNNING';
        late.outputsBarrier!.complete();
        time.flushMicrotasks();
        expect(late.suspends, isEmpty);
        late.tick();
        expect(late.launches, hasLength(1));
        late.dispose();
      });
    },
  );

  test(
    'standby ignores rate changes, restarts on channel changes, detects unplug',
    () {
      fakeAsync((time) {
        final r = StandbyRig(time);
        r.start();
        r.hardwareRate = 96000;
        r.tick(2000);
        expect(r.launches, isEmpty);
        expect(r.changes, [true]);
        expect(r.pcm.last['sampleRate'], 48000);
        r.channels = 8;
        r.tick(2000);
        r.tick(); // The restarted session needs its first timer turn.
        expect(r.pcm.last['channels'], 8);
        expect(r.changes, [true, true]);
        r.present = false;
        r.tick(2000);
        expect(r.errors.last['status'], 'usbUnavailable');
        r.dispose();
      });
    },
  );

  test(
    'poll does not overlap or spawn commands while status read is pending',
    () {
      fakeAsync((time) {
        final r = StandbyRig(time);
        r.start();
        r.readBarrier = Completer<void>();
        r.tick();
        final reads = r.reads.length;
        r.tick(500);
        expect(r.reads.length, reads);
        r.readBarrier!.complete();
        time.flushMicrotasks();
        r.dispose();
      });
    },
  );

  test('failed resume uses normal failure/retry path', () {
    fakeAsync((time) {
      final r = StandbyRig(time);
      r.start();
      r.spawnFailure = true;
      r.playback = 'RUNNING';
      r.tick();
      expect(r.errors.single['status'], 'captureFailed');
      r.spawnFailure = false;
      r.tick(1000);
      expect(r.recorders, hasLength(1));
      r.dispose();
    });
  });

  for (final failed in [false, true]) {
    test(
      'calibration resumes capture first, locks standby, releases on stop/error=$failed',
      () {
        fakeAsync((time) {
          final r = StandbyRig(time)..toneFailure = failed;
          r.start();
          Object? error;
          unawaited(
            r.capture.startCalibrationTone().catchError((Object e) {
              error = e;
            }),
          );
          time.flushMicrotasks();
          expect(r.launches.map((l) => l.first), ['parec', 'pacat']);
          if (failed) {
            expect(error, isA<StateError>());
          } else {
            r.tick(300);
            expect(r.recorders.single.exited.isCompleted, false);
            unawaited(r.capture.stopCalibrationTone());
            time.flushMicrotasks();
            expect(r.tones.single.exited.isCompleted, true);
          }
          r.tick();
          expect(r.recorders.single.exited.isCompleted, true);
          r.dispose();
        });
      },
    );
  }

  test('unknown recording rate never delays entry when playback ends', () {
    fakeAsync((time) {
      final r = StandbyRig(time)
        ..playback = 'RUNNING'
        ..hardwareRate = null
        ..fallbackRate = null;
      r.start();
      expect(r.launches.single, contains('--fix-rate'));
      r.playback = 'closed';
      r.tick();
      expect(r.recorders.single.exited.isCompleted, true);
      expect(r.errors, isEmpty);
      expect(r.suspends, ['1', '0']);
      r.dispose();
    });
  });

  test('standby keeps last recording rate after hardware rate changes', () {
    fakeAsync((time) {
      final r = StandbyRig(time)
        ..playback = 'RUNNING'
        ..hardwareRate = 44100;
      r.start();
      r.feed();
      r.playback = 'closed';
      r.hardwareRate = 96000;
      r.fallbackRate = 192000;
      r.tick(200);
      expect(r.pcm.last['sampleRate'], 44100);
      expect(
        (r.pcm.last['pcm'] as List).every(
          (v) => v.abs() <= LinuxStandbySilence.peak,
        ),
        true,
      );
      r.dispose();
    });
  });

  for (final ending in ['exit', 'expiry']) {
    test('tone $ending releases standby lock', () {
      fakeAsync((time) {
        final r = StandbyRig(time);
        r.start();
        unawaited(r.capture.startCalibrationTone());
        time.flushMicrotasks();
        if (ending == 'exit') {
          r.tones.single.finish(0);
          time.flushMicrotasks();
        } else {
          for (var i = 0; i < 38; i++) {
            r.recorders.single.data();
            time.flushMicrotasks();
            r.tick();
            if (r.recorders.single.exited.isCompleted) break;
          }
        }
        r.tick();
        expect(r.recorders.single.exited.isCompleted, true);
        expect(r.tones.single.exited.isCompleted, true);
        expect(r.errors, isEmpty);
        r.dispose();
      });
    });
  }

  for (final playing in [true, false]) {
    test('single failed route checks keep the session, playing=$playing', () {
      fakeAsync((time) {
        final r = StandbyRig(time);
        if (playing) r.playback = 'RUNNING';
        r.start();
        void pass(int seconds) {
          for (var i = 0; i < seconds * 10; i++) {
            if (playing && !r.recorders.last.exited.isCompleted) {
              r.recorders.last.data();
            }
            r.tick();
          }
        }

        for (var i = 0; i < 2; i++) {
          r.sourcesFailure = true;
          pass(4);
          r.sourcesFailure = false;
          pass(2);
        }
        expect(r.errors, isEmpty);
        expect(r.launches, hasLength(playing ? 1 : 0));
        r.sourcesFailure = true;
        pass(6);
        expect(r.errors.first['status'], 'usbUnavailable');
        r.dispose();
      });
    });
  }

  test(
    'rapid playback changes do not self-trigger or leave processes/timers',
    () {
      fakeAsync((time) {
        final r = StandbyRig(time);
        r.start();
        for (var i = 0; i < 5; i++) {
          r.playback = 'RUNNING';
          r.tick();
          r.feed();
          expect(r.recorders.last.exited.isCompleted, false);
          r.playback = 'closed';
          r.tick();
          expect(r.recorders.last.exited.isCompleted, true);
        }
        expect(r.launches, hasLength(5));
        expect(r.changes.length, 11);
        expect(r.errors, isEmpty);
        r.dispose();
      });
    },
  );
}
