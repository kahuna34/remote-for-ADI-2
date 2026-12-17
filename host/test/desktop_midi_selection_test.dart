import 'dart:async';

import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/midi_helper_protocol.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hotplug_midi_fake.dart';
import 'midi_process_fake.dart';

MidiDevice port(String id, String name) =>
    MidiDevice(id, name, MidiDeviceType.serial, false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
    test(
      '$platform: selection closes first port, remembers serial and ignores old packets',
      () async {
        final first = port('first', 'ADI-2 DAC (99000001)');
        final second = port('second', 'ADI-2/4 Pro SE (99000002)');
        final command = HotplugMidiCommand()..ports = [first, second];
        String? saved;
        final midi = DesktopMidi(
          command: command,
          platform: platform,
          macNameQuery: () async => [],
          macPortNameQuery: () async => {},
          savePreferredDevice: (key) async {
            saved = key;
          },
        );
        final received = <Uint8List>[];
        final rx = midi.packets.listen(received.add);
        addTearDown(() async {
          await midi.close();
          await rx.cancel();
          await command.disposeFake();
        });
        await midi.detect();
        expect(midi.devices.map((d) => d.label), [
          'ADI-2 DAC …01',
          'ADI-2/4 Pro SE …02',
        ]);
        expect(command.connections, 0);
        await midi.open();
        expect(midi.selectedDevice, first.id);
        command.disconnecting = Completer<void>();
        final closing = midi.close();
        await midi.selectDevice(second.id);
        final opening = midi.open();
        midi.send(Uint8List.fromList([0xf0, 1, 0xf7]));
        await Future<void>.delayed(Duration.zero);
        expect(command.openedIds, [first.id]);
        expect(command.sent, isEmpty);
        command.disconnecting!.complete();
        await closing;
        expect(await opening, second.name);
        expect(command.closedIds, [first.id]);
        expect(command.openedIds, [first.id, second.id]);
        expect(saved, 'serial:99000002');
        command.receive([0xf0, 1, 0xf7], device: first);
        command.receive([0xf0, 2, 0xf7], device: second);
        await Future<void>.delayed(Duration.zero);
        expect(received, [
          Uint8List.fromList([0xf0, 2, 0xf7]),
        ]);
        midi.send(Uint8List.fromList([0xf0, 3, 0xf7]));
        expect(command.sentTo, [second.id]);
        await midi.close();
        // Re-enumeration changes session IDs and order, not the serial choice.
        command.ports = [
          port('new-first', first.name),
          port('new-second', second.name),
        ];
        final restored = DesktopMidi(
          command: command,
          platform: platform,
          preferredDevice: saved,
          macNameQuery: () async => [],
          macPortNameQuery: () async => {},
        );
        expect(await restored.open(), second.name);
        expect(command.openedIds.last, 'new-second');
        await restored.close();
        command.ports = [port('remaining', first.name)];
        expect(
          await midi.open(),
          first.name,
        ); // Preferred device absent: auto fallback.
        expect(midi.devices, hasLength(1));
        expect(
          midi.preferredDevice,
          saved,
        ); // The remembered choice survives fallback.
      },
    );
  }

  test('macOS: generic entities resolve by physical CoreMIDI device, not ioreg order', () async {
    final command = HotplugMidiCommand()
      ..ports = [
        port('101:0', 'Port 1'),
        port('101:1', 'Port 2'),
        port('202:0', 'Port 1'),
        port('303:0', 'Port 1'),
      ];
    final midi = DesktopMidi(
      command: command,
      platform: TargetPlatform.macOS,
      macNameQuery: () async => [
        'ADI-2 DAC (99000002)',
        'ADI-2 DAC (99000001)',
      ],
      macPortNameQuery: () async => {
        '101:0': 'ADI-2 DAC (99000001)',
        '101:1': 'ADI-2 DAC (99000001)',
        '202:0': 'ADI-2 DAC (99000002)',
        '303:0': 'Other synth',
      },
    );
    addTearDown(() async {
      await midi.close();
      await command.disposeFake();
    });
    await midi.detect();
    expect(midi.devices.map((d) => d.label), [
      'ADI-2 DAC …01',
      'ADI-2 DAC …02',
    ]);
    await midi.selectDevice('202:0');
    expect(await midi.open(), 'ADI-2 DAC (99000002)');
    expect(command.openedIds, ['202:0']);
  });

  test('port-name preference works without serial metadata', () async {
    final command = HotplugMidiCommand()
      ..ports = [port('a', 'ADI-2 DAC A'), port('b', 'ADI-2 DAC B')];
    String? saved;
    final midi = DesktopMidi(
      command: command,
      platform: TargetPlatform.linux,
      savePreferredDevice: (key) async {
        saved = key;
      },
    );
    addTearDown(() async {
      await midi.close();
      await command.disposeFake();
    });
    await midi.detect();
    expect(midi.devices.map((d) => d.label), [
      'ADI-2 DAC A #1',
      'ADI-2 DAC B #2',
    ]);
    await midi.selectDevice('b');
    expect(saved, 'port:ADI-2 DAC B');
    expect(await midi.open(), 'ADI-2 DAC B');
    await midi.close();
    command.ports = [port('c', 'ADI-2 DAC B'), port('d', 'ADI-2 DAC A')];
    expect(await midi.open(), 'ADI-2 DAC B');
    expect(command.openedIds.last, 'c');
  });

  test('Pro EX display label preserves the Pro transport name for protocol probing', () async {
    // Synthetic serial with an all-zero suffix, as in the existing label tests.
    final command = HotplugMidiCommand()
      ..ports = [port('pro', 'ADI-2 Pro (56010000)')];
    final midi = DesktopMidi(command: command, platform: TargetPlatform.linux);
    addTearDown(() async {
      await midi.close();
      await command.disposeFake();
    });
    expect(await midi.detect(), 'ADI-2 Pro EX (56010000)');
    expect(midi.devices.single.label, 'ADI-2 Pro EX …00');
    expect(await midi.open(), 'ADI-2 Pro (56010000)');
  });

  test(
    'Linux: a remembered port name survives a different ALSA client number',
    () async {
      final command = HotplugMidiCommand()
        ..ports = [
          port('20:0', 'ADI-2 DAC A:port A MIDI 1 20:0'),
          port('21:0', 'ADI-2 DAC B:port B MIDI 1 21:0'),
        ];
      final midi = DesktopMidi(
        command: command,
        platform: TargetPlatform.linux,
      );
      addTearDown(() async {
        await midi.close();
        await command.disposeFake();
      });
      await midi.detect();
      await midi.selectDevice('21:0');
      expect(await midi.open(), 'ADI-2 DAC B');
      await midi.close();
      command.ports = [
        port('40:0', 'ADI-2 DAC B:port B MIDI 1 40:0'),
        port('41:0', 'ADI-2 DAC A:port A MIDI 1 41:0'),
      ];
      expect(await midi.open(), 'ADI-2 DAC B');
      expect(command.openedIds.last, '40:0');
    },
  );

  test('Windows: a delayed detection cannot overwrite the device list during a switch', () async {
    final processes = FakeMidiProcesses()
      ..ports = ['ADI-2 DAC (99000001)', 'ADI-2/4 Pro SE (99000002)'];
    final stale = Completer<List<String>>();
    var pending = false;
    final midi = DesktopMidi(
      platform: TargetPlatform.windows,
      windowsNameQuery: () =>
          pending ? stale.future : Future.value(processes.ports),
      processStarter: (exe, args) async {
        if (args.first == 'open') processes.response = 'ok ${args[1]}';
        return processes.start(exe, args);
      },
    );
    addTearDown(midi.close);
    await midi.detect();
    final second = midi.devices.last;
    pending = true;
    final detection = midi.detect();
    await Future<void>.delayed(Duration.zero);
    await midi.close();
    await midi.selectDevice(second.id);
    pending = false;
    stale.complete(['ADI-2 DAC (99000001)']);
    await detection;
    expect(midi.devices, hasLength(2));
    expect(await midi.open(), second.name);
  });

  test('Windows: multiple PnP models map to their ports and reopen remembered device', () async {
    final processes = FakeMidiProcesses()
      ..ports = ['ADI-2 DAC Midi Port 1', 'ADI-2/4 Pro SE Midi Port 1'];
    String? saved;
    Future<List<String>> names() async => [
      'ADI-2/4 Pro SE (99000002)',
      'ADI-2 DAC FS (99000001)',
    ];
    final midi = DesktopMidi(
      platform: TargetPlatform.windows,
      windowsNameQuery: names,
      processStarter: (exe, args) async {
        if (args.first == 'open') processes.response = 'ok ${args[1]}';
        return processes.start(exe, args);
      },
      savePreferredDevice: (key) async {
        saved = key;
      },
    );
    addTearDown(midi.close);
    await midi.detect();
    expect(midi.devices.map((d) => d.label), [
      'ADI-2 DAC FS …01',
      'ADI-2/4 Pro SE …02',
    ]);
    await midi.open();
    final old = processes.sessions.single;
    final target = midi.devices.last;
    await midi.close();
    await midi.selectDevice(target.id);
    expect(await midi.open(), 'ADI-2/4 Pro SE (99000002)');
    expect(old.stdinClosed, isTrue);
    expect(saved, 'serial:99000002');
    midi.send(Uint8List.fromList([0xf0, 1, 0xf7]));
    await Future<void>.delayed(Duration.zero);
    expect(old.written, isEmpty);
    expect(processes.sessions.last.written, isNotEmpty);
    await midi.close();
    processes.ports = processes.ports.reversed.toList();
    expect(await midi.open(), 'ADI-2/4 Pro SE (99000002)');
  });

  test(
    'Windows: duplicate WinMM names retain separate native input/output IDs',
    () async {
      const name = 'ADI-2 DAC Midi Port 1';
      final pairs = const MidiHelperPorts(
        [MidiHelperPort(4, name), MidiHelperPort(7, name)],
        [MidiHelperPort(3, name), MidiHelperPort(9, name)],
      ).selectablePorts;
      expect(pairs.map((p) => (p.input.id, p.output.id)), [(4, 3), (7, 9)]);
      final processes = FakeMidiProcesses()..ports = [name, name];
      final midi = DesktopMidi(
        platform: TargetPlatform.windows,
        windowsNameQuery: () async => [],
        processStarter: processes.start,
      );
      addTearDown(midi.close);
      await midi.detect();
      expect(midi.devices.map((d) => d.label), ['$name #1', '$name #2']);
      await midi.selectDevice(midi.devices.last.id);
      await midi.open();
      expect(processes.calls.last.skip(1), ['open', name, '1', '1']);
    },
  );

  test('Windows: per-interface PnP serials pair identical names despite output reordering', () async {
    const name = 'ADI-2 DAC Midi Port 1';
    var listed = const MidiHelperPorts(
      [
        MidiHelperPort(4, name, usbName: 'ADI-2 DAC (99000001)'),
        MidiHelperPort(7, name, usbName: 'ADI-2 DAC (99000002)'),
      ],
      [
        MidiHelperPort(3, name, usbName: 'ADI-2 DAC (99000002)'),
        MidiHelperPort(9, name, usbName: 'ADI-2 DAC (99000001)'),
      ],
    );
    final pairs = MidiHelperPorts.parse(listed.encode()).selectablePorts;
    expect(pairs.map((p) => (p.input.id, p.output.id)), [(4, 9), (7, 3)]);
    final calls = <List<String>>[];
    final midi = DesktopMidi(
      platform: TargetPlatform.windows,
      windowsNameQuery: () async => [
        'ADI-2 DAC (99000001)',
        'ADI-2 DAC (99000002)',
      ],
      processStarter: (_, args) async {
        calls.add(args);
        final process = FakeMidiProcess();
        if (args.first == 'list') {
          process.line(listed.encode());
          process.finish();
        } else {
          process.line('ok $name');
        }
        return process;
      },
    );
    addTearDown(midi.close);
    await midi.detect();
    expect(midi.devices.map((d) => d.label), [
      'ADI-2 DAC …01',
      'ADI-2 DAC …02',
    ]);
    await midi.selectDevice(midi.devices.last.id);
    expect(await midi.open(), 'ADI-2 DAC (99000002)');
    expect(calls.last, ['open', name, '7', '3']);
    await midi.close();
    listed = const MidiHelperPorts(
      [
        MidiHelperPort(0, name, usbName: 'ADI-2 DAC (99000002)'),
        MidiHelperPort(1, name, usbName: 'ADI-2 DAC (99000001)'),
      ],
      [
        MidiHelperPort(0, name, usbName: 'ADI-2 DAC (99000002)'),
        MidiHelperPort(1, name, usbName: 'ADI-2 DAC (99000001)'),
      ],
    );
    expect(await midi.open(), 'ADI-2 DAC (99000002)');
    expect(calls.last, ['open', name, '0', '0']);
  });
}
