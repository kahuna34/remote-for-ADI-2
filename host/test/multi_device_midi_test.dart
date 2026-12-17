import 'dart:convert';

import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/host_server.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hotplug_midi_fake.dart';
import 'midi_process_fake.dart';

MidiDevice port(String id, String model, String serial) =>
    MidiDevice(id, '$model ($serial)', MidiDeviceType.serial, false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
    test(
      '$platform: pinned Pro and DAC run in parallel across DAC replug',
      () async {
        final pro = port('pro', 'ADI-2 Pro', '99000001');
        final dac = port('dac', 'ADI-2 DAC', '99000002');
        final command = HotplugMidiCommand()..ports = [pro, dac];
        final a = DesktopMidi(
          command: command,
          platform: platform,
          enumerateAll: true,
          macNameQuery: () async => [],
          macPortNameQuery: () async => {},
        );
        await a.detect();
        a.preferredDevice = a.devices.first.key;
        a.pinned = true;
        final b = a.forDevice(a.devices.last);
        final rxA = <Uint8List>[], rxB = <Uint8List>[];
        final subA = a.packets.listen(rxA.add),
            subB = b.packets.listen(rxB.add);
        addTearDown(() async {
          await a.close();
          await b.close();
          await subA.cancel();
          await subB.cancel();
          await command.disposeFake();
        });
        await Future.wait([a.open(), b.open()]);
        expect(command.openedIds.toSet(), {'pro', 'dac'});
        command.receive([0xf0, 1, 0xf7], device: pro);
        command.receive([0xf0, 2, 0xf7], device: dac);
        await Future<void>.delayed(Duration.zero);
        expect(rxA, [
          [0xf0, 1, 0xf7],
        ]);
        expect(rxB, [
          [0xf0, 2, 0xf7],
        ]);
        a.send(Uint8List.fromList([0xf0, 3, 0xf7]));
        b.send(Uint8List.fromList([0xf0, 4, 0xf7]));
        expect(command.sentTo, ['pro', 'dac']);
        command.ports = [pro];
        await b.detect();
        expect(a.portInUse, isTrue);
        expect(b.portInUse, isFalse);
        await expectLater(b.open(), throwsA(isA<HostUsbException>()));
        expect(command.openedIds, ['pro', 'dac']); // No fallback to Pro.
        final replugged = port('new-dac', 'ADI-2 DAC', '99000002');
        command.ports = [replugged, pro];
        await b.detect();
        await b.open();
        b.send(Uint8List.fromList([0xf0, 5, 0xf7]));
        expect(command.sentTo.last, 'new-dac');
        expect(command.closedIds, isNot(contains('pro')));
      },
    );
  }

  test('Windows: separate helper sessions route Pro/DAC and survive one helper loss', () async {
    final processes = FakeMidiProcesses()
      ..ports = ['ADI-2 Pro Midi Port 1', 'ADI-2 DAC Midi Port 1'];
    final a = DesktopMidi(
      platform: TargetPlatform.windows,
      enumerateAll: true,
      windowsNameQuery: () async => [
        'ADI-2 Pro (99000001)',
        'ADI-2 DAC (99000002)',
      ],
      processStarter: processes.start,
    );
    await a.detect();
    a.preferredDevice = a.devices.first.key;
    a.pinned = true;
    final b = a.forDevice(a.devices.last);
    addTearDown(() async {
      await a.close();
      await b.close();
    });
    await Future.wait([a.open(), b.open()]);
    expect(processes.sessions, hasLength(2));
    final opens = processes.calls.where((c) => c.contains('open')).toList();
    final proIndex = opens.indexWhere(
      (c) => c.contains('ADI-2 Pro Midi Port 1'),
    );
    final dacIndex = opens.indexWhere(
      (c) => c.contains('ADI-2 DAC Midi Port 1'),
    );
    expect(proIndex, isNonNegative);
    expect(dacIndex, isNonNegative);
    expect(proIndex, isNot(dacIndex));
    final proSession = processes.sessions[proIndex],
        dacSession = processes.sessions[dacIndex];
    a.send(Uint8List.fromList([0xf0, 1, 0xf7]));
    b.send(Uint8List.fromList([0xf0, 2, 0xf7]));
    await Future<void>.delayed(Duration.zero);
    expect(utf8.decode(proSession.written), 'f001f7\n');
    expect(utf8.decode(dacSession.written), 'f002f7\n');
    dacSession.finish(1);
    await Future<void>.delayed(Duration.zero);
    expect(a.portInUse, isTrue);
    expect(b.portInUse, isFalse);
    await b.open();
    expect(processes.sessions, hasLength(3));
    expect(a.portInUse, isTrue);
  });
}
