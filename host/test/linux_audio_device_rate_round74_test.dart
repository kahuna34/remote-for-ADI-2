import 'dart:convert';

import 'package:adi2_host/linux_audio_rate.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'linux_audio_rate_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeAudioSystem system;
  late LinuxAudioRate audio;
  late List<String?> marks;
  var starts = 0;
  LinuxAudioRate session({Future<void> Function(int, bool)? save}) =>
      LinuxAudioRate(
        system: system,
        configHome: '/config',
        isOwnCapture: (pid) => pid == 456,
        save: save,
        saveForced: (mark) async => marks.add(mark),
        stopCaptures: () async => system.stopRecording(),
        withCapturesPaused: (action) async {
          final running = system.captureRunning;
          try {
            system.stopRecording();
            await action();
          } finally {
            if (running) {
              starts++;
              system.startRecording();
            }
          }
        },
      );
  Future<void> observe([int? source = 2, int? rate = 44100]) =>
      audio.deviceState(
        deviceId: 'dac-a',
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: source,
        spdifRate: rate,
      );
  Future<void> setRate([int rate = 44100, bool follow = true]) =>
      audio.configure(rate: rate, follow: follow, confirmed: true);
  void clearPlayer() =>
      system.nodes.removeWhere((r) => r['id'] == 80 || r['id'] == 180);
  setUp(() async {
    AppLang.instance.language = AppLanguage.de;
    marks = [];
    starts = 0;
    system = FakeAudioSystem()..enableDeviceRate();
    audio = session();
    await audio.detect();
    await observe();
    system.commands.clear();
    system.events.clear();
  });
  tearDown(() async {
    await audio.shutdown();
    audio.dispose();
    AppLang.instance.language = AppLanguage.en;
  });

  test('stop, set both, suspend both, settle, resume, verify; force-rate untouched', () async {
    system.forceRate = 96000;
    system.client('own capture', dac: 20, pid: 456, monitor: true);
    await setRate();
    expect(system.commands, [
      'pw-cli s 20 Props { params = [ "audio.rate" 44100 ] }',
      'pw-cli s 21 Props { params = [ "audio.rate" 44100 ] }',
      'pw-cli c 20 Suspend {}',
      'pw-cli c 21 Suspend {}',
    ]);
    final changes = system.events
        .where(
          (e) =>
              e == 'stop' ||
              e == 'start' ||
              e.startsWith('pw-cli s ') ||
              e.startsWith('pw-cli c '),
        )
        .toList();
    expect(changes.first, 'stop');
    expect(changes.last, 'start');
    expect(starts, 1);
    expect(system.forceRate, 96000);
    expect(audio.state['deviceOnly'], true);
    expect(audio.deviceRate, 44100);
    expect(audio.result, 'USB läuft mit 44,1 kHz');
    final mark = jsonDecode(marks.last!) as Map;
    expect(mark['cookie'], '111');
    expect(mark['nodes'], hasLength(2));
  });
  test('without an existing recording no new recording is started', () async {
    system.captureRunning = false;
    await setRate(44100, false);
    expect(starts, 0);
    expect(system.captureRunning, false);
    expect(system.nodeRate(20), 44100);
    expect(audio.deviceRate, isNull);
    expect(audio.result, 'Eingestellt. Gilt, sobald Audio läuft.');
    system.startRecording();
    await audio.poll();
    expect(audio.deviceRate, 44100);
  });

  test('both nodes settle for 300 ms before capture resumes', () {
    fakeAsync((time) {
      final tracked = session();
      tracked.detect();
      time.flushMicrotasks();
      tracked.deviceState(
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: 2,
        spdifRate: 44100,
      );
      time.flushMicrotasks();
      system.commands.clear();
      var complete = false;
      tracked
          .configure(rate: 44100, follow: true, confirmed: true)
          .then((_) => complete = true);
      time.elapse(const Duration(milliseconds: 299));
      expect(system.commands, hasLength(4));
      expect(system.captureRunning, false);
      expect(complete, false);
      time.elapse(const Duration(milliseconds: 1));
      expect(system.captureRunning, true);
      expect(complete, true);
      tracked.shutdown();
      time.elapse(const Duration(seconds: 1));
      tracked.dispose();
      expect(time.periodicTimerCount, 0);
    });
  });

  test('no confirmation, stale target, new SPDIF target', () async {
    await audio.configure(rate: 44100, follow: true);
    expect(system.commands, isEmpty);
    await setRate();
    await observe(2, 96000);
    expect(audio.pendingRate, 96000);
    final count = system.commands.length;
    await audio.configure(rate: 96000, follow: true);
    await setRate(44100);
    expect(system.commands.length, count);
    await setRate(96000);
    expect(audio.deviceRate, 96000);
  });
  for (final monitor in [false, true]) {
    test(
      'running DAC ${monitor ? 'monitor capture' : 'effect/player'} blocks',
      () async {
        system.client('Effect rack', monitor: monitor);
        await setRate();
        expect(system.commands, isEmpty);
        expect(
          audio.result,
          'Andere Programme nutzen gerade den DAC (Effect rack). Die App ändert die Rate nicht.',
        );
      },
    );
  }
  test('paused DAC and running other-output clients do not block; later music does not abandon', () async {
    system.client('Paused', state: 'idle');
    system.client('Other output', id: 81, dac: 99);
    system.sinkInputs.add({
      'properties': {'application.name': 'Other Pulse player'},
    });
    await setRate();
    expect(audio.deviceRate, 44100);
    system.client('New DAC player', id: 82);
    await audio.poll();
    expect(audio.abandoned, false);
    expect(audio.followSpdif, true);
    expect(audio.deviceRate, 44100);
  });
  test('open PCM and suspended node identifies direct ALSA user', () async {
    system.nodes[0]['info']['state'] = 'suspended';
    system.directCapture = true;
    await setRate();
    expect(system.commands, isEmpty);
    expect(audio.result, contains('ALSA (card2, capture)'));
  });
  test('unreadable PCM and failed dump never authorize writes', () async {
    system.files['/proc/asound/card2/pcm0p/sub0/hw_params'] = '';
    await setRate();
    expect(system.commands, isEmpty);
    expect(audio.result, contains('konnten nicht geprüft'));
    system.files.remove('/proc/asound/card2/pcm0p/sub0/hw_params');
    system.failInspection = true;
    await setRate();
    expect(system.commands, isEmpty);
  });
  test(
    'player appearing during preference save blocks immediately before write',
    () async {
      audio.dispose();
      audio = session(save: (_, _) async => system.client('Late player'));
      await audio.detect();
      await observe();
      system.commands.clear();
      await setRate();
      expect(system.commands, isEmpty);
      expect(audio.result, contains('(Late player)'));
    },
  );
  for (final source in [0, 3]) {
    test(
      'USB/Auto $source releases follow rate, return to SPDIF offers confirmation',
      () async {
        await setRate();
        await observe(source, null);
        expect(system.nodeRate(20), 0);
        expect(system.nodeRate(21), 0);
        expect(audio.deviceRate, isNull);
        expect(audio.followSpdif, true);
        expect(marks.last, isNull);
        await observe();
        expect(audio.pendingRate, 44100);
        expect(system.nodeRate(20), 0);
      },
    );
  }
  test('busy USB waits and switching back to SPDIF cancels release', () async {
    await setRate();
    system.client('Music');
    await observe(3, null);
    expect(system.nodeRate(20), 44100);
    clearPlayer();
    await observe();
    await audio.poll();
    expect(system.nodeRate(20), 44100);
    await observe(3, null);
    expect(system.nodeRate(20), 0);
  });
  test('timer releases after music stops without busy flicker and stops on shutdown', () {
    fakeAsync((time) {
      final tracked = session();
      Future<void> state(int source) => tracked.deviceState(
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: source,
        spdifRate: 44100,
      );
      tracked.detect();
      time.flushMicrotasks();
      state(2);
      time.flushMicrotasks();
      tracked.configure(rate: 44100, follow: true, confirmed: true);
      time.elapse(const Duration(seconds: 1));
      system.client('Music');
      state(3);
      time.flushMicrotasks();
      clearPlayer();
      var busySeen = false;
      tracked.addListener(() => busySeen |= tracked.busy);
      time.elapse(const Duration(seconds: 4));
      expect(system.nodeRate(20), 0);
      expect(busySeen, false);
      tracked.shutdown();
      time.elapse(const Duration(seconds: 1));
      tracked.dispose();
      expect(time.periodicTimerCount, 0);
    });
  });
  test('unknown source and manual fixed rate remain', () async {
    await setRate();
    await observe(null, null);
    await audio.poll();
    expect(system.nodeRate(20), 44100);
    await setRate(96000, false);
    await observe(3, null);
    await audio.poll();
    expect(system.nodeRate(20), 96000);
    expect(audio.followSpdif, false);
  });
  test(
    'foreign node value permanently wins over reset, new setting and shutdown',
    () async {
      await setRate();
      system.setNodeRate(21, 88200);
      final count = system.commands.length;
      await audio.poll();
      expect(audio.abandoned, true);
      expect(audio.deviceRate, isNull);
      await audio.configure(reset: true, confirmed: true);
      await setRate(96000, false);
      await audio.shutdown();
      expect(system.commands.length, count);
      expect(system.nodeRate(21), 88200);
      expect(system.nodeRate(20), 44100);
      expect(marks.last, isNull);
    },
  );
  test(
    'unplug loses volatile setting without treating it as foreign',
    () async {
      await setRate();
      final pair = system.nodes.toList();
      system.nodes.clear();
      await audio.poll();
      expect(audio.abandoned, false);
      expect(audio.deviceRate, isNull);
      system.nodes = pair;
      system.setNodeRate(20, 0);
      system.setNodeRate(21, 0);
      await observe();
      expect(audio.pendingRate, 44100);
      expect(system.nodeRate(20), 0);
    },
  );
  test('free shutdown stops capture and releases without restarting', () async {
    await setRate();
    final count = starts;
    await audio.shutdown();
    expect(system.captureRunning, false);
    expect(starts, count);
    expect(system.nodeRate(20), 0);
    expect(marks.last, isNull);
  });
  test('blocked shutdown retains mark; next session later cleans up', () async {
    await setRate();
    system.client('Music');
    await audio.shutdown();
    expect(system.nodeRate(20), 44100);
    final mark = marks.last!;
    audio.dispose();
    audio = session();
    await audio.detect();
    await audio.resumeLeftover(mark);
    expect(system.nodeRate(20), 44100);
    expect(audio.busy, false);
    clearPlayer();
    await audio.shutdown();
    expect(system.nodeRate(20), 0);
    expect(marks.last, isNull);
  });
  for (final foreign in [false, true]) {
    test(
      'leftover discarded after ${foreign ? 'foreign value' : 'server restart'}',
      () async {
        await setRate();
        final mark = marks.last!;
        audio.dispose();
        if (foreign) {
          system.setNodeRate(21, 96000);
        } else {
          system.core = 'cookie: 222';
        }
        audio = session();
        await audio.detect();
        final count = system.commands.length;
        await audio.resumeLeftover(mark);
        expect(system.commands.length, count);
        expect(marks.last, isNull);
      },
    );
  }
  test('partial crash marks clean only known owned values', () async {
    final names = [
      for (final row in system.nodes) row['info']['props']['node.name'],
    ];
    final mark = jsonEncode({
      'deviceRate': 1,
      'cookie': '111',
      'nodes': names,
      'rate': 44100,
      'pending': true,
      'previousRate': 0,
    });
    system.setNodeRate(20, 44100);
    await audio.resumeLeftover(mark);
    expect(system.nodeRate(20), 0);
    expect(system.nodeRate(21), 0);
    expect(marks.last, isNull);
  });
  test('partial crash mark with a foreign value is never reset', () async {
    final names = [
      for (final row in system.nodes) row['info']['props']['node.name'],
    ];
    final mark = jsonEncode({
      'deviceRate': 1,
      'cookie': '111',
      'nodes': names,
      'rate': 44100,
      'pending': true,
      'previousRate': 0,
    });
    system.setNodeRate(20, 44100);
    system.setNodeRate(21, 96000);
    await audio.resumeLeftover(mark);
    expect(system.commands, isEmpty);
    expect(system.nodeRate(20), 44100);
    expect(system.nodeRate(21), 96000);
    expect(marks.last, isNull);
  });
  test(
    'old own force-rate is released before switching to device-only',
    () async {
      system.tools.remove('pw-dump');
      await setRate(44100, false);
      expect(system.forceRate, 44100);
      system.tools.add('pw-dump');
      await setRate(96000, false);
      expect(system.forceRate, 0);
      expect(audio.deviceRate, 96000);
      expect(
        system.commands.where((c) => c.contains('clock.force-rate')).toList(),
        [
          'pw-metadata -n settings 0 clock.force-rate 44100',
          'pw-metadata -n settings 0 clock.force-rate 0',
        ],
      );
    },
  );
  test(
    'capability change invalidates an already open device-only dialog',
    () async {
      final revision = audio.state['revision'] as int;
      system.nodes[0]['info']['params'] = {};
      await audio.configure(rate: 44100, confirmed: true, revision: revision);
      expect(system.commands, isEmpty);
      expect(system.forceRate, 0);
      expect(audio.state['deviceOnly'], false);
    },
  );
  test(
    'return to SPDIF while capture stops cancels automatic release',
    () async {
      await setRate();
      var switched = false;
      system.onProbe = (command) {
        if (command == 'pw-dump ' && !system.captureRunning && !switched) {
          switched = true;
          observe().ignore();
        }
      };
      await observe(3, null);
      await audio.poll();
      expect(system.nodeRate(20), 44100);
      expect(audio.followSpdif, true);
    },
  );
  test('ten-second leftover timer releases later and cancels itself', () {
    final names = [
      for (final row in system.nodes) row['info']['props']['node.name'],
    ];
    final mark = jsonEncode({
      'deviceRate': 1,
      'cookie': '111',
      'nodes': names,
      'rate': 44100,
    });
    system.setNodeRate(20, 44100);
    system.setNodeRate(21, 44100);
    system.client('Music');
    fakeAsync((time) {
      final next = session();
      next.detect();
      time.flushMicrotasks();
      next.resumeLeftover(mark);
      time.flushMicrotasks();
      expect(system.nodeRate(20), 44100);
      clearPlayer();
      time.elapse(const Duration(seconds: 11));
      expect(system.nodeRate(20), 0);
      expect(marks.last, isNull);
      expect(time.periodicTimerCount, 0);
      next.shutdown();
      time.flushMicrotasks();
      next.dispose();
    });
  });

  test(
    'old force-rate mark works and releases before device setting',
    () async {
      system.forceRate = 44100;
      await audio.resumeLeftover('111 44100');
      expect(system.forceRate, 0);
      await setRate();
      expect(audio.deviceRate, 44100);
      expect(
        system.commands.first,
        'pw-metadata -n settings 0 clock.force-rate 0',
      );
    },
  );
  for (final failure in ['s', 'c', 'readback']) {
    test(
      '$failure failure rolls back both parameters and always resumes',
      () async {
        if (failure == 'readback') {
          system.changeWorks = false;
        } else {
          system.failNext = failure;
        }
        await setRate();
        expect(system.captureRunning, true);
        expect(starts, greaterThan(0));
        expect(system.nodeRate(20), 0);
        expect(system.nodeRate(21), 0);
        expect(audio.deviceRate, isNull);
        expect(audio.result, 'Umstellen hat nicht gewirkt');
        expect(system.forceRate, 0);
      },
    );
  }
  test('IDs are resolved again; a second ADI-2 remains untouched', () async {
    system.cardNumbers.add(3);
    system.files['/proc/asound/card3/stream0'] = 'RME ADI-2 DAC (99000001)';
    system.nodes.addAll([
      system.dacNode(30, true, card: 3, unit: '99000001'),
      system.dacNode(31, false, card: 3, unit: '99000001'),
    ]);
    await setRate();
    expect(system.nodeRate(30), 0);
    expect(system.nodeRate(31), 0);
    system.nodes[0]['id'] = 40;
    system.nodes[1]['id'] = 41;
    await audio.configure(rate: 0, follow: false, confirmed: true);
    expect(
      system.commands,
      contains('pw-cli s 40 Props { params = [ "audio.rate" 0 ] }'),
    );
    expect(
      system.commands.where((c) => c.contains(' 30 ') || c.contains(' 31 ')),
      isEmpty,
    );
  });
  for (final missing in [
    'pw-dump',
    'pw-cli',
    'audio.rate',
    'Pro',
    'ambiguous',
  ]) {
    test('$missing keeps established system path', () async {
      if (missing == 'pw-dump' || missing == 'pw-cli') {
        system.tools.remove(missing);
      }
      if (missing == 'audio.rate') system.nodes[0]['info']['params'] = {};
      if (missing == 'ambiguous') system.nodes.add(system.dacNode(22, true));
      await audio.deviceState(
        deviceId: 'dac-a',
        name: 'ADI-2 DAC (12345678)',
        dac: missing != 'Pro',
        source: 2,
        spdifRate: 44100,
      );
      await setRate(44100, false);
      expect(audio.state['deviceOnly'], false);
      expect(system.forceRate, 44100);
    });
  }
}
