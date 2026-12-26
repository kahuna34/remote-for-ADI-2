import 'dart:async';

import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/eq/eq_history.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/desktop/desktop_device_choice.dart';
import 'package:adi2_remote/ui/desktop/desktop_eq_preset_guard.dart';
import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Midi implements MidiCommand {
  final packets = StreamController<MidiPacket>.broadcast(sync: true);
  final setup = StreamController<MidiSetupChange>.broadcast(sync: true);
  final unit = MidiDevice(
    'a',
    'ADI-2 Pro (99000001)',
    MidiDeviceType.serial,
    true,
  );
  List<MidiDevice> found = [];
  final sent = <Uint8List>[];
  @override
  Future<List<MidiDevice>> get devices async => found;
  @override
  Stream<MidiPacket> get onMidiPacketReceived => packets.stream;
  @override
  Stream<MidiSetupChange> get onMidiSetupChanged => setup.stream;
  @override
  Future<void> connectToDevice(
    MidiDevice device, {
    Duration? awaitConnectionTimeout,
  }) async {}
  @override
  void sendData(Uint8List data, {String? deviceId, int? timestamp}) =>
      sent.add(data);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;

  void params(List<Adi2Param> params) {
    for (final data in buildSetParams(Adi2Model.pro.id, params)) {
      data[5] = Adi2Cmd.paramsToRemote;
      packets.add(MidiPacket(data, 0, unit));
    }
  }

  void status(int outputs) => packets.add(
    MidiPacket(
      Uint8List.fromList([
        0xf0,
        ...rmeVendor,
        Adi2Model.pro.id,
        Adi2Cmd.status,
        outputs,
        ...List.filled(9, 0),
        0xf7,
      ]),
      0,
      unit,
    ),
  );
  Future<void> close() async {
    await packets.close();
    await setup.close();
    unit.dispose();
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Toggle command and physical output status request fresh volumes/mutes',
    (tester) async {
      final midi = _Midi();
      final c = Adi2Controller(midi: midi);
      await c.start();
      c.device = midi.unit;
      c.model = Adi2Model.pro;
      c.state = ConnState.connected;
      midi.params([const Adi2Param(12, 10, 2)]);
      midi.status(0);
      midi.sent.clear();
      c.toggleOutputs();
      expect(
        midi.sent.where((b) => parseSysex(b) is Adi2ParamsMessage),
        hasLength(1),
      );
      final command = parseSysex(midi.sent.single) as Adi2ParamsMessage;
      expect(command.params.single.index, DevIdx.doToggleOutputs);
      await tester.pump(const Duration(milliseconds: 401));
      expect(
        midi.sent.any((b) => listEquals(b, buildRequestAll(Adi2Model.pro.id))),
        isTrue,
      );
      midi.sent.clear();
      midi.status(64); // Pro: Phones 3/4 active; activeOutput alone stays zero.
      await tester.pump(const Duration(milliseconds: 401));
      expect(
        midi.sent.any((b) => listEquals(b, buildRequestAll(Adi2Model.pro.id))),
        isTrue,
      );
      midi.params([
        const Adi2Param(9, OutIdx.volume, -420),
        const Adi2Param(9, OutIdx.mute, 1),
      ]);
      expect(c.value(9, OutIdx.volume), -420);
      expect(c.value(9, OutIdx.mute), 1);
      // Merely polling an unchanged status must not create another request loop.
      midi.sent.clear();
      midi.status(64);
      await tester.pump(const Duration(milliseconds: 401));
      expect(midi.sent, isEmpty);
      c.dispose();
      await midi.close();
    },
  );

  for (final realCount in [0, 1, 2]) {
    testWidgets('Demo + $realCount real devices share the existing chooser', (
      tester,
    ) async {
      final midi = _Midi();
      final c = Adi2Controller(midi: midi);
      await c.startOffline(Adi2Variant.pro, label: 'ADI-2 Pro');
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopHostActions(
            clientCount: 0,
            onPair: null,
            devices: [
              for (var i = 0; i < realCount; i++)
                DesktopHostDevice(id: '$i', label: 'Real $i'),
            ],
            onSelectDevice: (id) async {
              selected = id;
            },
            child: Scaffold(
              body: SizedBox(
                width: 260,
                child: DesktopDeviceChoice(
                  local: true,
                  controller: c,
                  child: const Text('ADI-2 Pro'),
                ),
              ),
            ),
          ),
        ),
      );
      final menu = find.byKey(const ValueKey('desktop-device-menu-button'));
      expect(menu, realCount == 0 ? findsNothing : findsOneWidget);
      if (realCount > 0) {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ListTile),
            matching: find.textContaining('Demo'),
          ),
          findsOneWidget,
        );
        for (var i = 0; i < realCount; i++) {
          expect(find.textContaining('Real $i'), findsOneWidget);
        }
        await tester.tap(find.textContaining('Real 0'));
        await tester.pumpAndSettle();
        expect(selected, '0');
      }
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await midi.close();
    });
  }

  testWidgets('USB hotplug stays visible in demo; choosing USB leaves demo', (
    tester,
  ) async {
    final midi = _Midi();
    final c = Adi2Controller(midi: midi);
    await c.start();
    await c.startOffline(Adi2Variant.pro);
    midi.found = [midi.unit];
    midi.setup.add(MidiSetupChange.deviceAppeared);
    await tester.pump();
    expect(c.offline, isTrue);
    expect(c.devices, [midi.unit]);
    await c.connect(midi.unit);
    expect(c.offline, isFalse);
    expect(c.device, midi.unit);
    c.dispose();
    await midi.close();
  });

  testWidgets(
    'Accelerated wheel keeps the 6 dB movement budget at medium volume',
    (tester) async {
      var raw = -250;
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopScrollStepper(
            maxUpStepsAtStart: () => desktopWheelRaiseLimit(raw),
            onStep: (d) => raw += d,
            child: const SizedBox.expand(),
          ),
        ),
      );
      Future<void> wheel(double dy) => tester.sendEventToBinding(
        PointerScrollEvent(
          position: const Offset(100, 100),
          scrollDelta: Offset(0, dy),
        ),
      );
      for (var i = 0; i < 50; i++) {
        await wheel(-120);
      }
      expect(raw, -190);
      await wheel(120);
      await wheel(-120);
      expect(
        raw,
        -191,
        reason: 'Changing direction does not reset the upward budget',
      );
      await tester.pump(DesktopScrollStepper.upPause);
      await wheel(-120);
      expect(raw, -190);
      for (var i = 0; i < 100; i++) {
        await wheel(120);
      }
      expect(raw, lessThan(-450), reason: 'Attenuation has no movement cap');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Windows: 120 native units and small deltas each form one notch',
    (tester) async {
      const channel = MethodChannel('adi2/host_window');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => throw MissingPluginException(),
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final steps = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopScrollStepper(
            onStep: steps.add,
            child: const SizedBox.expand(),
          ),
        ),
      );
      // Complete the asynchronous platform capability query before checking
      // the native-unit fallback. The delayed-query case is tested below.
      await tester.pump();
      Future<void> wheel(double delta) => tester.sendEventToBinding(
        PointerScrollEvent(
          position: const Offset(100, 100),
          scrollDelta: Offset(0, delta),
        ),
      );
      await wheel(-120);
      expect(steps, [1]);
      await tester.pump(const Duration(milliseconds: 60));
      for (var i = 0; i < 23; i++) {
        await wheel(-5);
      }
      expect(steps, [1]);
      await wheel(-5);
      expect(steps, [1, 1]);
      await tester.pump(const Duration(milliseconds: 59));
      await wheel(-120);
      expect(steps, [1, 1, 1, 1, 1]);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Windows: native Flutter normalization and display DPI preserve wheel notches',
    (tester) async {
      const channel = MethodChannel('adi2/host_window');
      final normalization = Completer<double>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'wheelNotchPixels'
            ? await normalization.future
            : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      final steps = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopScrollStepper(
            onStep: steps.add,
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump();
      Future<void> wheel(double delta) => tester.sendEventToBinding(
        PointerScrollEvent(
          position: const Offset(100, 100),
          scrollDelta: Offset(0, delta),
        ),
      );
      await wheel(-50); // A physical 100-pixel notch at 200% Windows scaling.
      expect(steps, isEmpty);
      normalization.complete(100);
      await tester.pump();
      expect(steps, [
        1,
      ], reason: 'The first event survives an outstanding platform query');
      await tester.pump(const Duration(milliseconds: 60));
      for (var i = 0; i < 9; i++) {
        await wheel(-5);
      }
      expect(steps, [1]);
      await wheel(-5);
      expect(steps, [1, 1]);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.macOS]) {
    testWidgets(
      'EQ history in untouched value field, native text undo after typing: $platform',
      (tester) async {
        var raw = 0;
        final history = EqHistory(
          read: () => {1: raw},
          restore: (s) => raw = s[1]!,
          canWrite: () => true,
        );
        final text = TextEditingController(text: '10');
        final focus = FocusNode();
        history.change(() => raw = 1);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DesktopEqTextHistory(
                history: history,
                controller: text,
                focusNode: focus,
                child: TextField(controller: text, focusNode: focus),
              ),
            ),
          ),
        );
        focus.requestFocus();
        await tester.pump();
        Future<void> shortcut(
          LogicalKeyboardKey key, {
          bool shift = false,
        }) async {
          final modifier = platform == TargetPlatform.macOS
              ? LogicalKeyboardKey.metaLeft
              : LogicalKeyboardKey.controlLeft;
          await tester.sendKeyDownEvent(modifier);
          if (shift) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.sendKeyEvent(key);
          if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(modifier);
          await tester.pump();
        }

        await shortcut(LogicalKeyboardKey.keyZ);
        expect(raw, 0);
        await shortcut(
          platform == TargetPlatform.macOS
              ? LogicalKeyboardKey.keyZ
              : LogicalKeyboardKey.keyY,
          shift: platform == TargetPlatform.macOS,
        );
        expect(raw, 1);
        await tester.enterText(find.byType(TextField), '42');
        await shortcut(LogicalKeyboardKey.keyZ);
        expect(raw, 1, reason: 'Edited field retains native text undo');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(focus.hasFocus, isFalse);
        focus.requestFocus();
        await tester.pump();
        await shortcut(LogicalKeyboardKey.keyZ);
        expect(raw, 0, reason: 'A new focus session is untouched again');
        await tester.pumpWidget(const SizedBox());
        focus.dispose();
        text.dispose();
        history.dispose();
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}
