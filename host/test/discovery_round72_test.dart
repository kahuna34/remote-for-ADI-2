import 'dart:async';

import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/host_server.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hotplug_midi_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('initial status pause and full answer fit into five seconds; steady cycle unchanged', () {
    const ms = Duration(milliseconds: 1);
    expect(
      DesktopMidi.discoveryInterval,
      lessThanOrEqualTo(const Duration(seconds: 3)),
    );
    // The old ten-second cadence could not deliver the first status in 5 s.
    expect(HostServer.pollActiveAt(ms * 1700), isTrue);
    expect(HostServer.pollActiveAt(ms * 1700, initial: true), isFalse);
    expect(HostServer.pollActiveAt(ms * 2999, initial: true), isFalse);
    expect(HostServer.pollActiveAt(ms * 3000, initial: true), isTrue);
    expect(HostServer.initialPollCycle, lessThan(const Duration(seconds: 5)));
    // A long gap between response blocks is no invitation to abort the first
    // response, even if quietBeforePoll has passed.
    expect(
      HostServer.pollDue(
        ms * 500,
        ms * 200,
        ms * 100,
        initial: true,
        protectResponse: true,
      ),
      isFalse,
    );
    expect(
      HostServer.pollDue(
        ms * 1100,
        ms * 800,
        ms * 100,
        initial: true,
        protectResponse: true,
      ),
      isTrue,
    );
    // The first complete response also needs silence for status. A preset
    // request at 900 ms would cancel a status scheduled for 1000/1700 ms.
    for (final elapsed in [900, 1000, 1700, 2100]) {
      expect(
        HostServer.pollDue(
          ms * elapsed,
          ms * 800,
          ms * 100,
          initial: true,
          protectResponse: true,
          responseWindow: HostServer.fullResponseWindow + HostServer.pollPause,
        ),
        isFalse,
      );
    }
    expect(HostServer.pollActiveAt(ms * 8600), isTrue);
    expect(HostServer.pollActiveAt(ms * 8700), isFalse);
    expect(HostServer.pollActiveAt(ms * 10000), isTrue);
  });

  void discoveryTest(
    String name,
    Future<void> Function(
      FakeAsync,
      HotplugMidiCommand,
      DesktopMidi,
      void Function(bool),
    )
    body, {
    bool genericPort = false,
  }) {
    test(name, () async {
      await _withFakeTime((time) async {
        final command = HotplugMidiCommand();
        if (genericPort) {
          command.ports = [
            MidiDevice('adi', 'Port 1', MidiDeviceType.serial, false),
          ];
        }
        var namesAvailable = true;
        var usbQueries = 0;
        final midi = DesktopMidi(
          command: command,
          platform: TargetPlatform.macOS,
          macPortNameQuery: () async =>
              namesAvailable ? {'adi': 'ADI-2 DAC (99000001)'} : {},
          macNameQuery: () async {
            usbQueries++;
            return [];
          },
        );
        try {
          await body(
            time,
            command,
            midi,
            (available) => namesAvailable = available,
          );
          expect(usbQueries, 0, reason: 'Known CoreMIDI identity avoids ioreg');
        } finally {
          await midi.close();
          // Drain any outstanding setup recheck after generation invalidation.
          time.elapse(DesktopMidi.setupSettle);
          await command.disposeFake();
          time.flushMicrotasks();
          expect(time.periodicTimerCount, 0);
          expect(time.nonPeriodicTimerCount, 0);
        }
      });
    }, timeout: const Timeout(Duration(seconds: 5)));
  }

  discoveryTest(
    'Mac detects MIDI port appearing after USB without Search again',
    (time, command, midi, _) async {
      command.ports = [];
      final timer = Timer.periodic(
        DesktopMidi.discoveryInterval,
        (_) => unawaited(midi.detect()),
      );
      try {
        time.elapse(const Duration(seconds: 2));
        expect(midi.devices, isEmpty);
        // USB was already present, but its MIDI entity only now exists.
        command.ports = [
          MidiDevice('adi', 'Port 1', MidiDeviceType.serial, false),
        ];
        time.elapse(DesktopMidi.discoveryInterval);
        expect(midi.devices.single.key, 'serial:99000001');
      } finally {
        timer.cancel();
      }
    },
  );

  discoveryTest(
    'Mac keeps opened generic Port 1 when parent metadata briefly disappears',
    (time, command, midi, setNamesAvailable) async {
      var lost = 0;
      midi.onLost = () => lost++;
      expect(await midi.open(), 'ADI-2 DAC (99000001)');
      setNamesAvailable(false);
      expect(await midi.detect(), 'ADI-2 DAC (99000001)');
      expect(midi.devices.single.key, 'serial:99000001');
      expect(midi.portInUse, isTrue);
      expect(lost, 0);
      setNamesAvailable(true);
      expect(await midi.detect(), 'ADI-2 DAC (99000001)');
      expect(command.connections, 1);
    },
    genericPort: true,
  );

  for (final setupEvent in [true, false]) {
    discoveryTest(
      setupEvent
          ? 'Mac setup change settles before declaring USB lost'
          : 'Mac periodic discovery settles before declaring USB lost',
      (time, command, midi, _) async {
        var lost = 0;
        midi.onLost = () => lost++;
        expect(await midi.open(), 'ADI-2 DAC (99000001)');

        Future<String?>? detection;
        void missing() {
          command.ports = [];
          if (setupEvent) {
            command.setup.add(MidiSetupChange.deviceDisconnected);
          } else {
            detection = midi.detect();
          }
          time.flushMicrotasks();
        }

        missing();
        time.elapse(DesktopMidi.setupSettle - const Duration(milliseconds: 1));
        expect(lost, 0);
        expect(midi.portInUse, isTrue);
        command.ports = [HotplugMidiCommand.device()];
        time.elapse(const Duration(milliseconds: 1));
        if (detection != null) await detection!;
        expect(lost, 0);
        expect(midi.portInUse, isTrue);

        missing();
        time.elapse(DesktopMidi.setupSettle - const Duration(milliseconds: 1));
        expect(lost, 0);
        time.elapse(const Duration(milliseconds: 1));
        if (detection != null) expect(await detection!, isNull);
        expect(lost, 1);
        expect(midi.portInUse, isFalse);
        // Loss detaches the port synchronously; native teardown also awaits
        // stream cancellations whose completion may use the real zone.
        await midi.close();
        expect(command.disconnections, 1);
      },
    );
  }

  discoveryTest('Mac close invalidates a pending setup recheck', (
    time,
    command,
    midi,
    _,
  ) async {
    var lost = 0;
    midi.onLost = () => lost++;
    await midi.open();
    command.ports = [];
    command.setup.add(MidiSetupChange.deviceDisconnected);
    time.flushMicrotasks();
    await midi.close();
    time.elapse(DesktopMidi.setupSettle);
    expect(lost, 0);
    expect(command.disconnections, 1);
  });
}

// Stream cancellation can return Dart's cached Future from the real zone.
// Drain both that zone and the fake microtasks; only the test body advances
// fake time, so the 249/250 ms boundaries and timer-leak checks stay exact.
Future<void> _withFakeTime(Future<void> Function(FakeAsync) body) async {
  final time = FakeAsync();
  var completed = false;
  Object? failure;
  StackTrace? stack;
  time.run((_) {
    unawaited(
      body(time).then(
        (_) {
          completed = true;
        },
        onError: (Object error, StackTrace trace) {
          failure = error;
          stack = trace;
          completed = true;
        },
      ),
    );
  });
  final deadline = Stopwatch()..start();
  while (!completed && deadline.elapsed < const Duration(seconds: 4)) {
    time.flushMicrotasks();
    await Future<void>.delayed(Duration.zero);
  }
  expect(completed, isTrue, reason: 'MIDI lifecycle must finish within 4 s');
  if (failure != null) Error.throwWithStackTrace(failure!, stack!);
}
