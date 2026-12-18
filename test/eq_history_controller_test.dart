import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/eq/eq_history.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Midi implements MidiCommand {
  final sent = <Uint8List>[];
  @override
  void sendData(Uint8List data, {String? deviceId, int? timestamp}) =>
      sent.add(data);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('History keeps 100 steps, clears redo only on a real edit', () {
    var raw = 0;
    final history = EqHistory(
      read: () => {4: raw},
      restore: (state) => raw = state[4]!,
      canWrite: () => true,
    );
    addTearDown(history.dispose);
    for (var i = 1; i <= 105; i++) {
      history.change(() => raw = i);
    }
    for (var i = 0; i < 100; i++) {
      expect(history.canUndo, isTrue);
      history.undo();
    }
    expect(raw, 5);
    expect(history.canUndo, isFalse);
    history.change(() => raw = 5);
    expect(history.canRedo, isTrue);
    history.change(() => raw = 12);
    expect(history.canRedo, isFalse);
    history.markSaved();
    expect(history.dirty, isFalse);
    history.undo();
    expect(history.dirty, isTrue);
    history.redo();
    expect(history.dirty, isFalse);
  });

  testWidgets(
    'Gain undo/redo sends old/new raw values through existing MIDI ramp',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final midi = _Midi();
      final c = Adi2Controller(midi: midi);
      final device = MidiDevice(
        'history-test',
        'ADI-2 Pro (123)',
        MidiDeviceType.serial,
        true,
      );
      // The widget binding checks timers before addTearDown callbacks run.
      // Dispose inside the test body, including when an expectation fails.
      try {
        await c.startOffline(Adi2Variant.pro);
        c.device = device;
        c.state = ConnState.connected;
        c.setMany([const Adi2Param(4, 4, 0)]);
        final history = c.eqHistory(3);
        midi.sent.clear();
        c.setEq(4, 4, 3);
        await tester.pump(const Duration(milliseconds: 150));
        expect(c.value(4, 4), 3);
        List<int> gains() => [
          for (final data in midi.sent)
            if (parseSysex(data) case Adi2ParamsMessage(:final params))
              for (final p in params)
                if (p.address == 4 && p.index == 4) p.value,
        ];
        expect(gains(), [1, 2, 3]);
        history.undo();
        expect(c.eqValue(4, 4), 0);
        await tester.pump(const Duration(milliseconds: 50));
        expect(gains().last, 0);
        expect(history.canUndo, isFalse, reason: 'Ramp ticks are not edits');
        history.redo();
        await tester.pump(const Duration(milliseconds: 150));
        expect(gains(), [1, 2, 3, 0, 1, 2, 3]);
        expect(history.canRedo, isFalse);
        history.undo();
        expect(history.canUndo, isFalse);
      } finally {
        c.dispose();
        device.dispose();
      }
    },
  );

  testWidgets(
    'Grouped EQ edits, toggles, clear and store have correct baselines',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final c = Adi2Controller(midi: _Midi());
      try {
        await c.startOffline(Adi2Variant.pro);
        final history = c.eqHistory(3);
        final initialFreq = c.eqValue(4, 5);
        history.begin();
        c.setEq(4, 4, -2);
        c.setEq(4, 4, -4);
        c.setEq(4, 5, 333);
        c.setEq(4, 6, 14);
        c.setEq(4, 3, 0);
        history.end();
        history.undo();
        expect(c.eqValue(4, 4), 0);
        expect(c.eqValue(4, 5), initialFreq);
        expect(history.canUndo, isFalse);
        history.redo();
        c.set(4, EqIdx2.enable, 1);
        history.undo();
        expect(c.eqValue(4, EqIdx2.enable), 0);
        history.redo();
        c.resetEq(3);
        history.undo();
        expect(c.eqValue(4, 4), -4);
        expect(c.eqValue(4, 5), 333);
        await c.storeEqPreset(4, 5, 0, 'Saved', false);
        expect(history.dirty, isFalse);
        c.setEq(4, 4, -6);
        expect(history.dirty, isTrue);
        history.undo();
        expect(history.dirty, isFalse);
        c.set(4, EqIdx2.presetSelect, 7);
        expect(history.dirty, isFalse, reason: 'Slot metadata is not sound');
        await tester.pump(const Duration(seconds: 1));
      } finally {
        c.dispose();
      }
    },
  );

  testWidgets('Undo to stereo cancels queued writes to the right EQ', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final midi = _Midi();
    final c = Adi2Controller(midi: midi);
    final device = MidiDevice(
      'stereo-test',
      'ADI-2 Pro (123)',
      MidiDeviceType.serial,
      true,
    );
    try {
      await c.startOffline(Adi2Variant.pro);
      c.device = device;
      c.state = ConnState.connected;
      final history = c.eqHistory(3);
      history.change(() {
        c.set(3, OutIdx.dualEq, 1);
        c.setEq(5, 4, 8);
      });
      history.undo();
      midi.sent.clear();
      await tester.pump(const Duration(milliseconds: 100));
      final sent = [
        for (final data in midi.sent)
          if (parseSysex(data) case Adi2ParamsMessage(:final params)) ...params,
      ];
      expect(sent.where((p) => p.address == 5), isEmpty);
      expect(c.value(3, OutIdx.dualEq), 0);
      expect(c.eqValue(4, 4), 0);
    } finally {
      c.dispose();
      device.dispose();
    }
  });
}
