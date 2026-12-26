import 'dart:async';

import 'linux_audio_rate_fake.dart';

import 'package:adi2_host/linux_audio_rate.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AppLang.instance.set(AppLanguage.de));
  const pwPath = '/config/pipewire/pipewire.conf.d/remote-for-adi2-rate.conf';
  const pulsePath = '/config/pulse/daemon.conf';
  late FakeAudioSystem system;
  late LinuxAudioRate audio;
  var restarts = 0;
  setUp(() {
    system = FakeAudioSystem();
    restarts = 0;
    audio = LinuxAudioRate(
      system: system,
      configHome: '/config',
      restartCapture: () async {
        restarts++;
      },
    );
  });
  tearDown(() async {
    await audio.shutdown();
    audio.dispose();
  });

  for (final (version, method) in [
    ('0.3.30', LinuxAudioMethod.pipeWireConfig),
    ('0.3.31', LinuxAudioMethod.runtime),
    ('0.3.99', LinuxAudioMethod.runtime),
    ('1.6.2', LinuxAudioMethod.runtime),
  ]) {
    test('PipeWire $version selects $method', () async {
      system.info = 'Server Name: PulseAudio (on PipeWire $version)';
      await audio.detect();
      expect(audio.label, 'PipeWire $version');
      expect(audio.method, method);
    });
  }
  test(
    'running core supplies version, binary fallback when core omits it',
    () async {
      system.info = 'Server Name: PulseAudio (on PipeWire)';
      system.core = 'core.version = "1.6.2"';
      await audio.detect();
      expect(audio.label, 'PipeWire 1.6.2');
      system.core = 'PipeWire';
      system.pipewireVersion = '0.3.30';
      await audio.detect();
      expect(audio.method, LinuxAudioMethod.pipeWireConfig);
    },
  );
  test('unknown PipeWire version is disabled', () async {
    system.info = 'Server Name: PulseAudio (on PipeWire)';
    system.tools.remove('pipewire');
    await audio.detect();
    expect(audio.enabled, false);
    expect(audio.hint, contains('unbekannt'));
  });
  test('PulseAudio version comes from server or daemon', () async {
    system.info = 'Server Name: pulseaudio\nServer Version: 16.1';
    await audio.detect();
    expect(audio.label, 'PulseAudio 16.1');
    expect(audio.method, LinuxAudioMethod.pulseConfig);
    system.info = 'Server Name: pulseaudio';
    system.pulseVersion = '17.0';
    await audio.detect();
    expect(audio.label, 'PulseAudio 17.0');
  });
  test('PulseAudio used by pactl takes precedence over a separate running PipeWire core', () async {
    system.info = 'Server Name: pulseaudio\nServer Version: 16.1';
    system.core = 'core.version = "1.6.2"';
    await audio.detect();
    expect(audio.audioSystem, 'PulseAudio');
  });
  test('JACK running and ALSA only are disabled', () async {
    system.info = '';
    system.jack = true;
    await audio.detect();
    expect(audio.label, 'JACK 1.9.22');
    expect(audio.enabled, false);
    system.jack = false;
    await audio.detect();
    expect(audio.label, 'ALSA');
    expect(audio.enabled, false);
  });
  test('ALSA version is reported when aplay is installed', () async {
    system.info = '';
    system.tools.add('aplay');
    await audio.detect();
    expect(audio.label, 'ALSA 1.2.14');
    expect(audio.enabled, false);
  });
  test('missing tools disable controls and identify packages', () async {
    system.tools.remove('pw-metadata');
    await audio.detect();
    expect(audio.enabled, false);
    expect(audio.hint, contains('pipewire-bin'));
    system.tools.remove('pactl');
    system.core = 'core.version = "1.6.2"';
    await audio.detect();
    expect(audio.enabled, false);
    expect(audio.hint, contains('pulseaudio-utils'));
    system.tools.add('pactl');
    system.info = 'Server Name: PulseAudio (on PipeWire 0.3.30)';
    system.tools.remove('systemctl');
    await audio.detect();
    expect(audio.enabled, false);
    expect(audio.hint, contains('systemd'));
  });
  test(
    'default automatic does not change audio, reads actual USB device',
    () async {
      await audio.detect();
      system.commands.clear();
      await audio.deviceState(
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: 2,
        spdifRate: 44100,
      );
      expect(audio.followSpdif, false);
      expect(audio.selectedRate, 0);
      expect(system.commands, isEmpty);
      expect(audio.actualRate, 48000);
      expect(audio.result, 'USB läuft mit 48 kHz');
    },
  );
  test('force-rate, readback, capture restart and explicit reset', () async {
    await audio.detect();
    system.commands.clear();
    await audio.configure(rate: 44100, confirmed: true);
    expect(system.commands, [
      'pw-metadata -n settings 0 clock.force-rate 44100',
    ]);
    expect(audio.actualRate, 44100);
    expect(audio.result, 'USB läuft mit 44,1 kHz');
    expect(restarts, 1);
    await audio.configure(reset: true, confirmed: true);
    expect(
      system.commands.last,
      'pw-metadata -n settings 0 clock.force-rate 0',
    );
    expect(audio.selectedRate, 0);
    expect(audio.followSpdif, false);
  });
  test('shutdown and unplug release only a force set by the host', () async {
    await audio.detect();
    system.commands.clear();
    await audio.shutdown();
    expect(system.commands, isEmpty);
    audio = LinuxAudioRate(system: system, configHome: '/config');
    await audio.detect();
    await audio.configure(rate: 44100, confirmed: true);
    await audio.detached('unrelated');
    expect(system.commands.last, endsWith('44100'));
    await audio.detached(null);
    expect(system.commands.last, endsWith('clock.force-rate 0'));
    await audio.deviceState(
      name: 'ADI-2 DAC (12345678)',
      dac: true,
      source: 0,
      spdifRate: null,
    );
    expect(system.commands.last, endsWith('clock.force-rate 0'));
    await audio.configure(rate: 44100, confirmed: true);
    await audio.shutdown();
    expect(system.commands.last, endsWith('clock.force-rate 0'));
  });
  test('shutdown drains in-flight rate mutation before resetting', () async {
    await audio.detect();
    system.commands.clear();
    system.blocked = Completer<void>();
    final setting = audio.configure(rate: 44100, confirmed: true);
    await Future<void>.delayed(Duration.zero);
    final stopping = audio.shutdown();
    system.blocked!.complete();
    await Future.wait([setting, stopping]);
    expect(system.commands.last, endsWith('clock.force-rate 0'));
    await audio.configure(rate: 96000, confirmed: true);
    expect(system.commands.last, endsWith('clock.force-rate 0'));
  });
  test(
    'SPDIF changes only offer a newly confirmed rate, never restore on unlock',
    () async {
      await audio.detect();
      await audio.configure(rate: 48000, confirmed: true);
      await audio.deviceState(
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: 2,
        spdifRate: 44100,
      );
      await audio.configure(rate: 44100, follow: true, confirmed: true);
      expect(audio.actualRate, 44100);
      final writes = system.commands.length;
      for (final source in [1, 2, 4, 5]) {
        await audio.deviceState(
          name: 'ADI-2 DAC (12345678)',
          dac: true,
          source: source,
          spdifRate: 96000,
        );
        expect(audio.pendingRate, 96000);
        expect(system.commands.length, writes);
      }
      await audio.configure(
        rate: 96000,
        follow: true,
      ); // declined/no confirmation
      expect(system.commands.length, writes);
      await audio.configure(rate: 96000, follow: true, confirmed: true);
      expect(audio.actualRate, 96000);
      await audio.deviceState(
        name: 'ADI-2 DAC (12345678)',
        dac: true,
        source: 0,
        spdifRate: null,
      );
      expect(audio.pendingRate, isNull);
      expect(audio.actualRate, 96000);
      await audio.configure(follow: false, confirmed: true);
      expect(audio.actualRate, 96000);
    },
  );
  test('a different DAC cannot override the selected device clock or clear its force', () async {
    await audio.detect();
    await audio.deviceState(
      deviceId: 'dac-a',
      name: 'ADI-2 DAC (12345678)',
      dac: true,
      source: 2,
      spdifRate: 44100,
    );
    await audio.configure(
      rate: 44100,
      follow: true,
      deviceId: 'dac-a',
      deviceName: 'ADI-2 DAC (12345678)',
      confirmed: true,
    );
    await audio.deviceState(
      deviceId: 'dac-b',
      name: 'ADI-2 DAC (87654321)',
      dac: true,
      source: 2,
      spdifRate: 96000,
    );
    await audio.detached(null, deviceId: 'dac-b');
    expect(system.commands.last, endsWith('clock.force-rate 44100'));
    await audio.detached(null, deviceId: 'dac-a');
    expect(system.commands.last, endsWith('clock.force-rate 0'));
  });
  test(
    'automatic restores config defaults while leaving own markers until Reset',
    () async {
      system.info = 'Server Name: PulseAudio (on PipeWire 0.3.30)';
      await audio.detect();
      await audio.configure(rate: 44100, confirmed: true);
      await audio.configure(rate: 0, confirmed: true);
      expect(system.files[pwPath], contains('# Automatic'));
      expect(system.files[pwPath], isNot(contains('default.clock.rate')));
      await audio.configure(reset: true, confirmed: true);
      expect(system.files.containsKey(pwPath), false);
    },
  );

  test('PipeWire config only after confirmation, retained on exit, removed on reset', () async {
    system.info = 'Server Name: PulseAudio (on PipeWire 0.3.30)';
    await audio.detect();
    system.commands.clear();
    await audio.configure(rate: 44100);
    expect(system.files.containsKey(pwPath), false);
    expect(system.commands, isEmpty);
    await audio.configure(rate: 44100, confirmed: true);
    expect(system.files[pwPath], contains('default.clock.rate = 44100'));
    expect(
      system.files[pwPath],
      contains('default.clock.allowed-rates = [ 44100 ]'),
    );
    expect(
      system.commands,
      ['systemctl --user restart pipewire.service pipewire-pulse.service'],
    );
    await audio.configure(rate: 44100, confirmed: true);
    expect(system.commands, hasLength(1));
    await audio.configure(reset: true, confirmed: true);
    expect(system.files.containsKey(pwPath), false);
    await audio.configure(rate: 44100, confirmed: true);
    await audio.shutdown();
    expect(system.files.containsKey(pwPath), true);
    audio.dispose();
    // A fresh instance does not own the preceding session's file.
    audio = LinuxAudioRate(system: system, configHome: '/config');
    await audio.detect();
    await audio.configure(reset: true, confirmed: true);
    expect(system.files.containsKey(pwPath), true);
  });
  test('PulseAudio block is replaceable and reset preserves all foreign bytes', () async {
    system.info = 'Server Name: pulseaudio\nServer Version: 16.1';
    const foreign =
        '# User config\ndefault-sample-rate = 96000\nresample-method = soxr-vhq';
    system.files[pulsePath] = foreign;
    await audio.detect();
    await audio.configure(rate: 44100, confirmed: true);
    expect(system.files[pulsePath], startsWith(foreign));
    expect(system.files[pulsePath], contains('avoid-resampling = yes'));
    expect(system.commands.last, 'pulseaudio -k');
    await audio.configure(rate: 48000, confirmed: true);
    expect('BEGIN Remote'.allMatches(system.files[pulsePath]!).length, 1);
    await audio.detached(null);
    expect(system.files[pulsePath], contains('default-sample-rate = 48000'));
    await audio.configure(reset: true, confirmed: true);
    expect(system.files[pulsePath], foreign);
  });
  test(
    'foreign same-name PipeWire config is never overwritten or deleted',
    () async {
      system.info = 'Server Name: PulseAudio (on PipeWire 0.3.30)';
      system.files[pwPath] =
          '# My file\ncontext.properties = { default.clock.rate = 96000 }\n';
      final foreign = system.files[pwPath];
      await audio.detect();
      await audio.configure(rate: 44100, confirmed: true);
      expect(system.files[pwPath], foreign);
      expect(audio.result, 'Umstellen hat nicht gewirkt');
      await audio.configure(reset: true, confirmed: true);
      expect(system.files[pwPath], foreign);
    },
  );
  test('PipeWire config preserves additions outside the owned block', () async {
    system.info = 'Server Name: PulseAudio (on PipeWire 0.3.30)';
    await audio.detect();
    await audio.configure(rate: 44100, confirmed: true);
    system.files[pwPath] = '${system.files[pwPath]}# other setting\n';
    await audio.configure(reset: true, confirmed: true);
    expect(system.files[pwPath], contains('# other setting\n'));
  });
  test('hardware verification uses hw_params/playback/active stream, never Rates list', () async {
    await audio.detect();
    expect(await audio.hardwareRate(), 48000);
    system.rate = null;
    expect(await audio.hardwareRate(), isNull);
    system.files['/proc/asound/card2/pcm0p/sub0/hw_params'] =
        'rate: 88200 (88200/1)';
    expect(await audio.hardwareRate(), 88200);
    system.files.remove('/proc/asound/card2/pcm0p/sub0/hw_params');
    system.files['/proc/asound/card2/stream0'] = 'RME ADI-2 DAC (12345678)\nPlayback:\n Status: Running\n Momentary freq = 96000 Hz\n';
    expect(await audio.hardwareRate(), 96000);
    system.cardNumbers = [2, 3];
    system.files['/proc/asound/card3/stream0'] = 'RME ADI-2 Pro (87654321)';
    expect(await audio.hardwareRate(), isNull);
    await audio.deviceState(
      name: 'ADI-2 DAC (12345678)',
      dac: true,
      source: 0,
      spdifRate: null,
    );
    expect(await audio.hardwareRate(), 96000);
  });
  test(
    'failed rate readback and failed commands remain visible without throwing',
    () async {
      await audio.detect();
      system.changeWorks = false;
      await audio.configure(rate: 44100, confirmed: true);
      expect(audio.result, 'Umstellen hat nicht gewirkt');
      expect(audio.actualRate, 48000);
      system.failCommand = true;
      await audio.configure(rate: 96000, confirmed: true);
      expect(audio.result, 'Umstellen hat nicht gewirkt');
      expect(audio.busy, false);
    },
  );
  test(
    'invalid rates and repeat device readbacks never spawn commands',
    () async {
      await audio.detect();
      system.commands.clear();
      await audio.configure(rate: 12345, confirmed: true);
      expect(system.commands, isEmpty);
      for (var i = 0; i < 10; i++) {
        await audio.deviceState(
          name: 'ADI-2 DAC (12345678)',
          dac: true,
          source: 2,
          spdifRate: 44100,
        );
      }
      expect(system.commands, isEmpty);
    },
  );
}
