import 'package:adi2_host/linux_audio_rate.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'linux_audio_rate_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeAudioSystem system;
  late LinuxAudioRate audio;
  Future<void> spdif(int rate) => audio.deviceState(
    name: 'ADI-2 DAC (12345678)',
    dac: true,
    source: 2,
    spdifRate: rate,
  );
  Map<String, dynamic> stream(String name, {int pid = 123}) => {
    'properties': {'application.name': name, 'application.process.id': '$pid'},
  };
  setUp(() async {
    AppLang.instance.language = AppLanguage.de;
    system = FakeAudioSystem();
    audio = LinuxAudioRate(
      system: system,
      configHome: '/config',
      isOwnCapture: (pid) => pid == 456,
    );
    await audio.detect();
    system.commands.clear();
  });
  tearDown(() async {
    await audio.shutdown();
    audio.dispose();
    AppLang.instance.language = AppLanguage.en;
  });

  test('no confirmation means no runtime write or tracking opt-in', () async {
    await spdif(44100);
    await audio.configure(rate: 44100);
    await audio.configure(rate: 44100, follow: true);
    await audio.configure(reset: true);
    expect(system.commands, isEmpty);
    expect(audio.selectedRate, 0);
    expect(audio.followSpdif, false);
  });
  for (final capture in [false, true]) {
    test(
      'foreign ${capture ? 'recording' : 'playback'} prevents every write and service restart',
      () async {
        (capture ? system.sourceOutputs : system.sinkInputs).add(
          stream('Music Player'),
        );
        await audio.configure(rate: 44100, confirmed: true);
        expect(system.commands, isEmpty);
        expect(
          audio.result,
          'Andere Programme nutzen gerade Audio (Music Player). Die App ändert die Rate nicht.',
        );
        system.info = 'Server Name: pulseaudio\nServer Version: 16.1';
        await audio.detect();
        await audio.configure(rate: 44100, confirmed: true);
        expect(system.files.keys.any((p) => p.startsWith('/config')), false);
        expect(system.commands.where((c) => c == 'pulseaudio -k'), isEmpty);
      },
    );
  }
  test(
    'only own exact capture PID is exempt; a matching app name is not',
    () async {
      system.sourceOutputs.add(stream('parec', pid: 456));
      await audio.configure(rate: 44100, confirmed: true);
      expect(audio.actualRate, 44100);
      system.sourceOutputs.add(stream('parec', pid: 999));
      await audio.configure(rate: 96000, confirmed: true);
      expect(system.forceRate, 44100);
      expect(audio.result, contains('(parec)'));
    },
  );
  for (final dump in [false, true]) {
    test(
      'native PipeWire stream blocks rate changes (${dump ? 'dump' : 'cli'})',
      () async {
        if (dump) {
          system.tools.add('pw-dump');
          system.nodes.add({
            'type': 'PipeWire:Interface:Node',
            'info': {
              'props': {
                'media.class': 'Stream/Output/Audio',
                'application.name': 'DAW',
              },
            },
          });
        } else {
          system.cliNodes = 'id 43, type PipeWire:Interface:Node\n media.class = "Stream/Output/Audio"\n application.name = "DAW"';
        }
        await audio.configure(rate: 96000, confirmed: true);
        expect(system.commands, isEmpty);
        expect(audio.result, contains('(DAW)'));
      },
    );
  }
  test('failed stream inspection cannot authorize a change', () async {
    system.failInspection = true;
    await audio.configure(rate: 44100, confirmed: true);
    expect(system.commands, isEmpty);
    expect(audio.result, contains('konnten nicht geprüft'));
  });
  test(
    'an audio client appearing while preferences save blocks the write',
    () async {
      await audio.shutdown();
      audio.dispose();
      audio = LinuxAudioRate(
        system: system,
        configHome: '/config',
        save: (_, _) async {
          system.sinkInputs.add(stream('New Player'));
        },
      );
      await audio.detect();
      system.commands.clear();
      await audio.configure(rate: 44100, confirmed: true);
      expect(system.commands, isEmpty);
      expect(system.forceRate, 0);
      expect(audio.result, contains('(New Player)'));
    },
  );
  test('force-rate changed during cleanup inspection is not reset', () async {
    await audio.configure(rate: 44100, confirmed: true);
    final count = system.commands.length;
    system.onProbe = (key) {
      if (key == 'pw-cli ls Node') system.forceRate = 96000;
    };
    await audio.shutdown();
    expect(system.forceRate, 96000);
    expect(system.commands.length, count);
    expect(audio.abandoned, true);
  });
  test(
    'old pactl fallback identifies foreign clients and own capture',
    () async {
      system.noJson = true;
      system.sourceOutputs.add(stream('parec', pid: 456));
      await audio.configure(rate: 44100, confirmed: true);
      expect(audio.actualRate, 44100);
      system.sinkInputs.add(stream('Legacy Player'));
      await audio.configure(rate: 96000, confirmed: true);
      expect(system.forceRate, 44100);
      expect(audio.result, contains('(Legacy Player)'));
      expect(system.probes, contains('pactl list short source-outputs'));
    },
  );
  for (final cleanup in ['reset', 'detach', 'shutdown']) {
    test(
      'foreign force-rate wins during $cleanup and is never reset',
      () async {
        await spdif(44100);
        await audio.configure(rate: 44100, follow: true, confirmed: true);
        system.forceRate = 96000;
        system.rate = 96000;
        final count = system.commands.length;
        if (cleanup == 'reset') {
          await audio.configure(reset: true, confirmed: true);
        }
        if (cleanup == 'detach') await audio.detached(null);
        if (cleanup == 'shutdown') await audio.shutdown();
        expect(audio.abandoned, true);
        expect(audio.followSpdif, false);
        expect(audio.result, 'Rate von einem anderen Programm geändert');
        expect(system.forceRate, 96000);
        expect(system.commands.length, count);
        await spdif(192000);
        await audio.poll();
        expect(system.commands.length, count);
      },
    );
  }
  for (final pipewire in [false, true]) {
    test(
      'foreign ${pipewire ? 'PipeWire' : 'PulseAudio'} config remains byte-identical',
      () async {
        system.info = pipewire
            ? 'Server Name: PulseAudio (on PipeWire 0.3.30)'
            : 'Server Name: pulseaudio\nServer Version: 16.1';
        await audio.detect();
        await audio.configure(rate: 44100, confirmed: true);
        final path = pipewire
            ? '/config/pipewire/pipewire.conf.d/remote-for-adi2-rate.conf'
            : '/config/pulse/daemon.conf';
        final foreign = system.files[path]!.replaceAll('44100', '96000');
        system.files[path] = foreign;
        final count = system.commands.length;
        await audio.configure(reset: true, confirmed: true);
        await audio.detached(null);
        await audio.shutdown();
        expect(audio.abandoned, true);
        expect(system.files[path], foreign);
        expect(system.commands.length, count);
      },
    );
  }
  test(
    'persistent different hardware rate abandons even unchanged force-rate',
    () async {
      await spdif(44100);
      await audio.configure(rate: 44100, follow: true, confirmed: true);
      system.rate = 48000;
      await audio.poll();
      await audio.poll();
      expect(audio.abandoned, false);
      await audio.poll();
      expect(audio.abandoned, true);
      expect(audio.followSpdif, false);
      final count = system.commands.length;
      await spdif(96000);
      await audio.poll();
      await audio.detached(null);
      expect(system.commands.length, count);
      expect(system.forceRate, 44100); // Even cleanup relinquishes ownership.
    },
  );
  test('stopped tracking has no timer retry after clients go idle', () {
    fakeAsync((time) {
      // Construct, use and close the serial queue in one fake-time zone.
      // Crossing between setUp/tearDown and testWidgets can strand the queue's
      // microtasks when the widget test is no longer advancing its fake clock.
      final trackedAudio = LinuxAudioRate(
        system: system,
        configHome: '/config',
      );
      void complete(Future<void> work) {
        var completed = false;
        work.then((_) => completed = true);
        time.elapse(Duration.zero);
        expect(
          completed,
          true,
          reason: 'Operation must finish without waiting',
        );
      }

      Future<void> observe(int rate) => trackedAudio.deviceState(
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: 2,
        spdifRate: rate,
      );

      try {
        complete(trackedAudio.detect());
        complete(observe(44100));
        complete(
          trackedAudio.configure(rate: 44100, follow: true, confirmed: true),
        );
        expect(trackedAudio.actualRate, 44100);
        expect(trackedAudio.followSpdif, true);
        expect(time.periodicTimerCount, 1);

        system.sinkInputs.add(stream('DAW'));
        time.elapse(const Duration(seconds: 2)); // Let the monitor detect it.
        expect(trackedAudio.followSpdif, false);
        expect(trackedAudio.abandoned, true);
        expect(time.periodicTimerCount, 0);

        final count = system.commands.length;
        system.sinkInputs.clear();
        complete(observe(96000));
        final probes = system.probes.length;
        time.elapse(const Duration(minutes: 1));
        expect(system.commands.length, count);
        expect(system.probes.length, probes);
        expect(trackedAudio.abandoned, true);
        expect(trackedAudio.pendingRate, isNull);
      } finally {
        try {
          complete(trackedAudio.shutdown());
        } finally {
          trackedAudio.dispose();
        }
      }
      expect(time.periodicTimerCount, 0);
      expect(time.nonPeriodicTimerCount, 0);
      expect(time.microtaskCount, 0);
    });
  });
  test('another audio client permanently stops tracking; idle later does not retry', () async {
    await spdif(44100);
    await audio.configure(rate: 44100, follow: true, confirmed: true);
    system.sinkInputs.add(stream('Browser'));
    await audio.poll();
    expect(audio.followSpdif, false);
    expect(audio.abandoned, true);
    final count = system.commands.length;
    system.sinkInputs.clear();
    await spdif(96000);
    for (var i = 0; i < 5; i++) {
      await audio.poll();
    }
    expect(system.commands.length, count);
    expect(audio.pendingRate, isNull);
    await audio.configure(rate: 96000, follow: true); // no new confirmation
    expect(system.commands.length, count);
    await audio.configure(rate: 96000, follow: true, confirmed: true);
    expect(audio.followSpdif, true);
    expect(audio.abandoned, false);
    expect(audio.actualRate, 96000);
  });
  test(
    'a dialog opened before foreign intervention cannot re-enable tracking',
    () async {
      await spdif(44100);
      await audio.configure(rate: 44100, follow: true, confirmed: true);
      final oldRevision = audio.state['revision'] as int;
      system.forceRate = 48000;
      system.rate = 48000;
      await audio.poll();
      final count = system.commands.length;
      await audio.configure(
        rate: 44100,
        follow: true,
        confirmed: true,
        revision: oldRevision,
      );
      expect(audio.followSpdif, false);
      expect(system.commands.length, count);
      await audio.configure(
        rate: 44100,
        follow: true,
        confirmed: true,
        revision: audio.state['revision'] as int,
      );
      expect(audio.followSpdif, true);
      expect(system.forceRate, 44100);
    },
  );
  test(
    'every new SPDIF target requires a matching fresh confirmation',
    () async {
      await spdif(44100);
      await audio.configure(rate: 44100, follow: true, confirmed: true);
      await spdif(96000);
      expect(audio.pendingRate, 96000);
      final count = system.commands.length;
      await audio.poll();
      await audio.configure(rate: 96000, follow: true); // declined
      await audio.configure(
        rate: 44100,
        follow: true,
        confirmed: true,
      ); // stale dialog
      expect(system.commands.length, count);
      await audio.configure(rate: 96000, follow: true, confirmed: true);
      expect(audio.actualRate, 96000);
      expect(audio.pendingRate, isNull);
    },
  );
  test('the unit number in the card name wins over a hex USB serial', () async {
    system.files['/sys/class/sound/card2/device/serial'] = 'AF0D584C5B602C8';
    await spdif(44100);
    expect(audio.actualRate, 48000);
    await audio.configure(rate: 44100, follow: true, confirmed: true);
    expect(audio.actualRate, 44100);
    expect(audio.result, 'USB läuft mit 44,1 kHz');
  });
  test('equal device messages do not queue work or toggle busy', () async {
    await spdif(44100);
    var notified = 0;
    void count() => notified++;
    audio.addListener(count);
    for (var i = 0; i < 1000; i++) {
      await spdif(44100);
    }
    expect(notified, 0);
    await spdif(48000);
    expect(notified, greaterThan(0));
    expect(audio.state['spdifRate'], 48000);
    audio.removeListener(count);
  });
  test('an unknown USB rate is looked up again now and then', () async {
    system.rate = null;
    await spdif(44100);
    expect(audio.actualRate, isNull);
    system.rate = 48000;
    for (var i = 0; i < 100; i++) {
      await spdif(44100);
    }
    expect(audio.actualRate, 48000);
  });
  test('a DAC that needs 1.5 s to settle is not reported as failure', () async {
    await spdif(44100);
    system.changeWorks = false;
    Future<void>.delayed(
      const Duration(milliseconds: 1500),
      () => system.rate = 44100,
    ).ignore();
    await audio.configure(rate: 44100, follow: true, confirmed: true);
    expect(audio.result, 'USB läuft mit 44,1 kHz');
  });
  test('a closed device is reported as set, not as failed', () async {
    await spdif(44100);
    system
      ..changeWorks = false
      ..rate = null;
    await audio.configure(rate: 44100, follow: true, confirmed: true);
    expect(audio.result, 'Eingestellt. Gilt, sobald Audio läuft.');
  });
  group('rate left in force because another program used audio', () {
    late List<String?> marks;
    LinuxAudioRate session() => LinuxAudioRate(
      system: system,
      configHome: '/config',
      saveForced: (mark) async => marks.add(mark),
    );
    // First session: force 44.1 kHz, then quit while a browser plays.
    Future<String> quitWhilePlaying() async {
      marks = [];
      system.core = 'cookie: 111';
      final first = session();
      await first.detect();
      await first.configure(rate: 44100, confirmed: true);
      system.sinkInputs.add(stream('Browser'));
      await first.shutdown();
      first.dispose();
      expect(system.forceRate, 44100);
      expect(marks.last, '111 44100');
      return marks.last!;
    }

    test('is kept while audio plays and released once it is silent', () async {
      final mark = await quitWhilePlaying();
      final next = session();
      await next.detect();
      await next.resumeLeftover(mark);
      expect(system.forceRate, 44100);
      expect(next.result, isNull);
      expect(next.busy, false);
      await next.shutdown(); // Still playing: stays marked.
      next.dispose();
      expect(system.forceRate, 44100);
      expect(marks.last, mark);
      system.sinkInputs.clear();
      final third = session();
      await third.detect();
      await third.resumeLeftover(mark);
      expect(system.forceRate, 0);
      expect(marks.last, isNull);
      await third.shutdown();
      third.dispose();
    });
    test('is released by the timer after the other program stops', () async {
      final mark = await quitWhilePlaying();
      fakeAsync((time) {
        final next = session();
        next.detect();
        time.elapse(Duration.zero);
        next.resumeLeftover(mark);
        time.elapse(const Duration(seconds: 25));
        expect(system.forceRate, 44100);
        system.sinkInputs.clear();
        time.elapse(const Duration(seconds: 10));
        expect(system.forceRate, 0);
        expect(time.periodicTimerCount, 0);
        next.shutdown();
        time.elapse(Duration.zero);
        next.dispose();
      });
    });
    for (final (name, change) in [
      ('another value', () => system.forceRate = 96000),
      ('another PipeWire instance', () => system.core = 'cookie: 222'),
    ]) {
      test('belongs to someone else after $name', () async {
        final mark = await quitWhilePlaying();
        system.sinkInputs.clear();
        change();
        final force = system.forceRate;
        final next = session();
        await next.detect();
        await next.resumeLeftover(mark);
        await next.shutdown();
        next.dispose();
        expect(system.forceRate, force);
        expect(marks.last, isNull);
      });
    }
    test('is released although a paused browser tab stays open', () async {
      final mark = await quitWhilePlaying();
      system.sinkInputs.clear();
      system.tools.add('pw-dump');
      Map<String, dynamic> tab(String state) => {
        'type': 'PipeWire:Interface:Node',
        'info': {
          'state': state,
          'props': {
            'media.class': 'Stream/Output/Audio',
            'application.name': 'Browser',
          },
        },
      };
      system.nodes = [tab('running')];
      final next = session();
      await next.detect();
      await next.resumeLeftover(mark);
      expect(system.forceRate, 44100);
      system.nodes = [tab('idle')];
      await next.shutdown();
      next.dispose();
      expect(system.forceRate, 0);
      expect(marks.last, isNull);
    });
    test('is released on reset and replaced by a new confirmed rate', () async {
      var mark = await quitWhilePlaying();
      final next = session();
      await next.detect();
      await next.resumeLeftover(mark);
      system.sinkInputs.clear();
      await next.configure(rate: 96000, confirmed: true);
      expect(system.forceRate, 96000);
      expect(marks.last, '111 96000');
      await next.shutdown();
      next.dispose();
      expect(system.forceRate, 0);
      mark = await quitWhilePlaying();
      final last = session();
      await last.detect();
      await last.resumeLeftover(mark);
      system.sinkInputs.clear();
      await last.configure(reset: true, confirmed: true);
      expect(system.forceRate, 0);
      expect(last.result, 'USB läuft mit 48 kHz');
      await last.shutdown();
      last.dispose();
    });
  });
}
