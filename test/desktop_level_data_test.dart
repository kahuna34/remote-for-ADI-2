import 'package:adi2_remote/ui/desktop/desktop_sync_data.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/protocol/usb_record_channels.dart';
import 'package:adi2_remote/analyzer/analyzer_multichannel.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/device/loopback_routing.dart';
import 'package:adi2_remote/ui/desktop/desktop_level_data.dart';
import 'package:flutter_test/flutter_test.dart';

class _Controller extends Adi2Controller {
  _Controller(this.deviceVariant) : values = offlineDefaults(deviceVariant) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.ph34;
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final missing = <int>{};
  final confirmed = <int, int>{};
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int? confirmedValue(int address, int index) =>
      missing.contains(address << 8 | index)
      ? null
      : confirmed[address << 8 | index] ?? value(address, index);
}

Adi2Status statusFrame({int mode = 2, int io = 0}) => Adi2Status([
  0,
  for (var byte = 0; byte < 4; byte++) (io >> (7 * byte)) & 127,
  0,
  0,
  0,
  0,
  mode,
  0,
  0,
  0,
]);

void main() {
  test('desktop meter numbers handle silence and invalid measurements', () {
    expect(desktopMeterNumber(double.negativeInfinity), '-inf');
    expect(desktopMeterNumber(double.infinity), '—');
    expect(desktopMeterNumber(double.nan), '—');
    expect(desktopMeterNumber(-100), '-100');
    expect(desktopMeterNumber(-99.95), '-100');
    expect(desktopMeterNumber(-99.9), '-99,9');
    expect(desktopMeterNumber(-6.5), '-6,5');
    expect(desktopMeterNumber(0), '0,0');
  });

  for (final variant in Adi2Variant.values) {
    test(
      'Round 71c ${variant.name}: Phones source follows Line only on Pro',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        for (var mode = 0; mode <= 5; mode++) {
          c.status = statusFrame(mode: mode);
          c.values[Adi2Addr.line << 8 | OutIdx.source] = 1;
          c.values[Adi2Addr.ph12 << 8 | OutIdx.source] = 1;
          expect(c.outputSourceFollowsLine(Adi2Addr.ph12), variant.hasInput);
          c.values[Adi2Addr.ph12 << 8 | OutIdx.source] = 2;
          expect(
            c.resolvedOutputSource(Adi2Addr.ph12),
            c.outputSourceDefinition.options![variant.isDac ? 2 : 1],
          );
          expect(
            c.resolvedOutputSource(Adi2Addr.line),
            c.outputSourceDefinition.options![1],
          );
          // The pre-existing Phones 3/4 DAC-mode rule remains unchanged.
          expect(
            c.outputSourceFollowsLine(Adi2Addr.ph34),
            !variant.isDac && mode == 5,
          );
        }
      },
    );
  }

  test('record input mapping is shared by capture, analyzer and status', () {
    expect(usbRecordInputs, [
      UsbRecordInput.analog,
      UsbRecordInput.aes,
      UsbRecordInput.spdif,
    ]);
    final previous = AppLang.instance.language;
    addTearDown(() => AppLang.instance.language = previous);
    AppLang.instance.language = AppLanguage.en;
    final c = _Controller(Adi2Variant.pro);
    addTearDown(c.dispose);
    final captures = resolveCapturePairs(6, {
      Adi2Addr.line: 0,
      Adi2Addr.ph34: 0,
    });
    final status = desktopInputStates(c);
    for (var pair = 0; pair < 3; pair++) {
      final input = usbRecordInputs[pair];
      expect(captures[pair].source, input.label);
      expect(captures[pair].usb, usbRecordPair(pair));
      // Round 51 shortens the face; the tooltip keeps the record input name.
      final shortSource = [tr('Eingang'), tr('AES'), tr('SPDIF')][pair];
      expect(
        analyzerCaptureSourceLabel(c, 6, pair),
        '${usbRecordPair(pair)} · $shortSource',
      );
      expect(
        analyzerDesktopCaptureSourceLabel(c, 6, pair),
        '${usbRecordPair(pair)} · $shortSource',
      );
      expect(
        analyzerCaptureSourceDescription(c, 6, pair),
        'USB ${usbRecordPair(pair)} · ${input.label}',
      );
      final rows = status.where(
        (row) => input == UsbRecordInput.spdif
            ? row.id == 'coax' || row.id == 'optical'
            : row.id == input.id,
      );
      expect(rows, hasLength(input == UsbRecordInput.spdif ? 2 : 1));
      for (final row in rows) {
        expect(row.recordPair, pair);
      }
    }
    final dac = _Controller(Adi2Variant.dac);
    addTearDown(dac.dispose);
    expect(
      desktopInputStates(dac).every((row) => row.recordPair == null),
      isTrue,
    );
  });

  test(
    'loopback display follows raw device pairs independently of capture',
    () {
      final c = _Controller(Adi2Variant.pro);
      addTearDown(c.dispose);
      for (final raw in [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]) {
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = raw;
        final expected = raw == 0
            ? (tap: 0, pair: 0)
            : (tap: (raw - 1) % 3 + 1, pair: (raw - 1) ~/ 3);
        expect(desktopOutputLoopback(c, Adi2Addr.line), expected);
        // Round 44: Phones has no loopback route; its meter uses Line.
        expect(desktopOutputLoopback(c, Adi2Addr.ph12), isNull);
      }
      c.values.remove(Adi2Addr.line << 8 | OutIdx.loopback);
      expect(desktopOutputLoopback(c, Adi2Addr.line), isNull);
      c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 10;
      expect(desktopOutputLoopback(c, Adi2Addr.line), isNull);
    },
  );

  test('Round 31 digital Sync uses only the selected, reported receiver', () {
    final c = _Controller(Adi2Variant.pro4ex);
    addTearDown(c.dispose);
    const a = Adi2Addr.line;
    for (final source in [3, 4, 5]) {
      c.values[a << 8 | OutIdx.source] = source;
      c.status = statusFrame(io: 15);
      expect(desktopOutputSync(c, a), isNull); // Analog / USB.
    }
    c.values[a << 8 | OutIdx.source] = 1;
    c.status = statusFrame(mode: 4, io: 1);
    expect(desktopOutputSync(c, a), (source: 'AES', synced: false));
    c.status = statusFrame(mode: 4, io: 5);
    expect(desktopOutputSync(c, a), (source: 'AES', synced: true));
    c.values[a << 8 | OutIdx.source] = 2;
    expect(desktopOutputSync(c, a), isNull); // AES bits cannot prove SPDIF.
    c.status = statusFrame(mode: 4, io: 2 | 16);
    expect(desktopOutputSync(c, a), (source: 'SPDIF', synced: false));
    c.values[a << 8 | OutIdx.source] = 6;
    expect(desktopOutputSync(c, a), isNull); // ADAT not detected.
    c.status = statusFrame(mode: 0, io: 2 | 16 | 32);
    // ADAT 3/4 is only available to Phones 3/4, never Line Out.
    expect(desktopOutputSync(c, a), isNull);
    c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 6;
    expect(desktopOutputSync(c, Adi2Addr.ph34), (
      source: 'ADAT',
      synced: false,
    ));
    c.status = statusFrame(mode: 0, io: 2 | 8 | 16 | 32);
    expect(desktopOutputSync(c, Adi2Addr.ph34), (source: 'ADAT', synced: true));
    c.values[a << 8 | OutIdx.source] = 0;
    c.status = statusFrame(mode: 4, io: 3);
    expect(desktopOutputSync(c, a), isNull); // Ambiguous Auto.
    c.status = statusFrame(mode: 4, io: 1);
    expect(desktopOutputSync(c, a), (source: 'AES', synced: false));
    c.status = statusFrame(mode: 2, io: 1);
    expect(desktopOutputSync(c, a), isNull); // Auto -> USB.
    c.status = Adi2Status([0, 15]);
    expect(desktopOutputSync(c, a), isNull);
    expect(desktopClockColor(c), isNull);
    c.status = statusFrame(io: 1 | (1 << 6));
    expect(desktopClockColor(c), desktopLockColor);
    c.status = statusFrame(io: 5 | (1 << 6));
    expect(desktopClockColor(c), Palette.green);
    final dac = _Controller(Adi2Variant.dac);
    addTearDown(dac.dispose);
    dac.values[a << 8 | OutIdx.source] = 1; // Coax selected.
    dac.status = statusFrame(io: 2 | 16); // Only optical telemetry.
    expect(desktopOutputSync(dac, a), isNull);
    dac.values[a << 8 | OutIdx.source] = 2;
    expect(desktopOutputSync(dac, a), (source: 'SPDIF', synced: false));
  });

  test('Round 36 SRC uses valid readbacks on supported models only', () {
    const key = Adi2Addr.device << 8 | DevIdx.srcMode;
    for (final variant in Adi2Variant.values) {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      for (final mode in [0, 1, 2, -1, 3]) {
        c.values[key] = mode;
        expect(
          desktopSrcMode(c),
          variant.hasInput && mode >= 0 && mode <= 2 ? mode : null,
          reason: '${variant.name}/$mode',
        );
      }
      c.values[key] = 2; // An optimistic change is not a readback.
      c.confirmed[key] = 1;
      expect(desktopSrcMode(c), variant.hasInput ? 1 : null);
      expect(desktopSourceUsesSrc(c, 'AES'), variant.hasInput);
      expect(desktopSourceUsesSrc(c, 'SPDIF'), isFalse);
      c.missing.add(key);
      expect(desktopSrcMode(c), isNull);
      expect(desktopSourceUsesSrc(c, 'AES'), isFalse);
    }
  });

  test('Round 36 SRC exempts only its receiver from used Lock warnings', () {
    final c = _Controller(Adi2Variant.pro4ex);
    addTearDown(c.dispose);
    const key = Adi2Addr.device << 8 | DevIdx.srcMode;
    c.values[Adi2Addr.line << 8 | OutIdx.source] = 1; // AES.
    c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 2; // SPDIF.
    c.status = statusFrame(mode: 4, io: 3); // Both receivers only locked.
    c.values[key] = 0;
    expect(desktopUsedDigitalLocks(c), ['AES', 'SPDIF']);
    c.values[key] = 1;
    expect(desktopUsedDigitalLocks(c), ['SPDIF']);
    c.values[key] = 2;
    expect(desktopUsedDigitalLocks(c), ['AES']);
    c.missing.add(key);
    expect(desktopUsedDigitalLocks(c), ['AES', 'SPDIF']);
    c.missing.clear();

    // DAC basic mode distinguishes coax/optical but shares the SPDIF SRC.
    c.status = statusFrame(mode: 5, io: 2);
    c.values[Adi2Addr.line << 8 | OutIdx.source] = 2;
    expect(desktopOutputSync(c, Adi2Addr.line)?.source, 'SPDIF');
    expect(desktopUsedDigitalLocks(c), isEmpty);
    c.values[Adi2Addr.line << 8 | OutIdx.source] = 3;
    c.status = statusFrame(mode: 5, io: 2 | 16);
    expect(desktopOutputSync(c, Adi2Addr.line)?.source, 'SPDIF');
    expect(desktopUsedDigitalLocks(c), isEmpty);

    // Optical ADAT is not SPDIF and must retain its warning.
    c.values[Adi2Addr.line << 8 | OutIdx.source] = 4; // USB.
    c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 6;
    c.status = statusFrame(mode: 0, io: 2 | 16 | 32);
    expect(desktopUsedDigitalLocks(c), ['ADAT']);
    // Auto with two locked receivers stays unresolved even with SRC.
    c.values[Adi2Addr.line << 8 | OutIdx.source] = 0;
    c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 4; // USB.
    c.status = statusFrame(mode: 4, io: 3);
    expect(desktopOutputSync(c, Adi2Addr.line), isNull);
    expect(desktopUsedDigitalLocks(c), isEmpty);
  });

  test(
    'Round 31 meter readbacks include missing physical routes and Dual Phones',
    () {
      final c = _Controller(Adi2Variant.pro);
      addTearDown(c.dispose);
      c.values.remove(Adi2Addr.ph34 << 8 | OutIdx.loopback);
      final keys = desktopOutputMeterReadbackKeys(c);
      expect(keys, contains(Adi2Addr.ph34 << 8 | OutIdx.loopback));
      expect(keys, contains(Adi2Addr.device << 8 | 8));
      expect(keys, isNot(contains(Adi2Addr.ph12 << 8 | OutIdx.loopback)));
      expect(keys, contains(Adi2Addr.ph12 << 8 | OutIdx.dim));
    },
  );

  test('Round 31 unknown-loopback tooltips distinguish readback, pending writes and collisions', () {
    final c = _Controller(Adi2Variant.pro);
    addTearDown(c.dispose);
    c.missing.add(Adi2Addr.ph34 << 8 | OutIdx.loopback);
    expect(desktopLoopbackUncertainty(c), 'Loopback-Bestaetigungen fehlen');
    c.missing.clear();
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
    c.confirmed[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
    expect(
      desktopLoopbackUncertainty(c),
      'Loopback-Aenderung noch nicht bestaetigt',
    );
    c.confirmed.clear();
    c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 2;
    expect(
      desktopLoopbackUncertainty(c),
      'Mehrere Loopbacks auf demselben USB-Paar',
    );
  });

  for (final channels in [2, 6, 8]) {
    test(
      'Round 31 Pro FS R/$channels: Dual Phones does not need downstream Line Dim',
      () {
        final c = _Controller(Adi2Variant.pro);
        addTearDown(c.dispose);
        c.values[Adi2Addr.device << 8 | 8] = 1;
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
        c.values.remove(Adi2Addr.line << 8 | OutIdx.dim);
        c.values.remove(Adi2Addr.line << 8 | OutIdx.volume);
        expect(desktopPhones12MeterRoute(c, channels: channels), (
          pair: 0,
          tap: 2,
        ));
        c.missing.add(Adi2Addr.device << 8 | 8);
        expect(
          desktopOutputMeterHint(c, Adi2Addr.ph12, channels: channels),
          'Dual Phones noch nicht bestaetigt',
        );
        c.missing.clear();
        c.values[Adi2Addr.line << 8 | OutIdx.mute] = 1;
        expect(
          desktopOutputMeterHint(c, Adi2Addr.ph12, channels: channels),
          isNull, // Line Mute is downstream of the captured measurement.
        );
        c.values.remove(Adi2Addr.line << 8 | OutIdx.mute);
        expect(
          desktopOutputMeterHint(c, Adi2Addr.ph12, channels: channels),
          isNull, // No Line Mute readback is needed for Phones.
        );
      },
    );
  }

  for (final variant in Adi2Variant.values) {
    test(
      '${variant.name}: only physically present input rows and reported values',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        final rows = desktopInputStates(c);
        expect(
          rows.map((r) => r.id),
          variant.isDac
              ? ['usb', 'coax', 'optical']
              : ['usb', 'coax', 'optical', 'aes', 'analog'],
        );
        expect(rows.first.lock, isNull); // MIDI has no USB signal/lock field.
        c.status = null;
        c.values.remove(Adi2Addr.device << 8 | DevIdx.sampleRate);
        for (final row in desktopInputStates(c)) {
          expect(row.rate, isNull);
          expect(row.lock, isNull);
        }
      },
    );
  }

  test('SPDIF rate/lock belongs only to the reported receiver, AES stays independent', () {
    final c = _Controller(Adi2Variant.pro4ex);
    addTearDown(c.dispose);
    c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 2;
    // AES lock at 44.1k, optical SPDIF Sync at 96k.
    c.status = statusFrame(io: 1 | 2 | 8 | 16 | (1 << 8) | (6 << 12));
    final rows = {for (final row in desktopInputStates(c)) row.id: row};
    expect(rows['coax']!.rate, isNull);
    expect(rows['coax']!.lock, isNull);
    expect(rows['coax']!.selected, isFalse);
    expect(rows['optical']!.rate, '96k');
    expect(rows['optical']!.lock, 'Sync');
    expect(rows['optical']!.selected, isTrue);
    expect(rows['aes']!.rate, '44.1k');
    expect(rows['aes']!.lock, 'Lock');
    c.status = statusFrame(io: 16);
    expect(
      desktopInputStates(c).firstWhere((r) => r.id == 'optical').rate,
      isNull,
    );
  });

  for (final variant in [
    Adi2Variant.pro,
    Adi2Variant.pro4se,
    Adi2Variant.pro4ex,
  ]) {
    test(
      '${variant.name}: meters follow confirmed capture, independently of selected output',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
        expect(c.selectedOutput, Adi2Addr.ph34);
        expect(desktopOutputMeterTap(c, Adi2Addr.line), 2);
        expect(desktopOutputMeterTap(c, Adi2Addr.ph34), isNull);
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 3;
        expect(desktopOutputMeterTap(c, Adi2Addr.line), 3);
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 2;
        expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull); // collision
        expect(desktopOutputMeterTap(c, Adi2Addr.ph34), isNull);
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 5;
        expect(
          desktopOutputMeterTap(c, Adi2Addr.line),
          3,
        ); // USB 3/4 is separate
        for (final invalid in [0, 1, 4, 5, 6, 7, 8, 9, 10]) {
          c.values[Adi2Addr.line << 8 | OutIdx.loopback] = invalid;
          expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull);
        }
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
        c.missing.add(Adi2Addr.ph34 << 8 | OutIdx.loopback);
        expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull);
        c.missing.clear();
        for (final mode in [6, 7, 127]) {
          c.status = statusFrame(mode: mode);
          expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull);
        }
        for (var length = 0; length < 10; length++) {
          c.status = Adi2Status(List.filled(length, 0));
          expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull);
        }
        c.status = null;
        expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull);
        c.status = statusFrame();
        expect(desktopOutputMeterTap(c, Adi2Addr.line), 2);
        c.state = ConnState.offline;
        expect(desktopOutputMeterTap(c, Adi2Addr.line), isNull);
      },
    );
  }
  test('Multi-channel meters follow each output pair and expose Analog In replacement', () {
    final c = _Controller(Adi2Variant.pro);
    addTearDown(c.dispose);
    for (var line = 1; line <= 9; line++) {
      for (var phones = 1; phones <= 9; phones++) {
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = line;
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = phones;
        final collision = (line - 1) ~/ 3 == (phones - 1) ~/ 3;
        expect(
          desktopOutputMeterPair(c, Adi2Addr.line, channels: 6),
          collision ? null : (line - 1) ~/ 3,
        );
        expect(
          desktopOutputMeterPair(c, Adi2Addr.ph34, channels: 6),
          collision ? null : (phones - 1) ~/ 3,
        );
      }
    }
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
    c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 5;
    expect(
      desktopInputStates(c).firstWhere((r) => r.id == 'analog').lock,
      'Loopback aktiv',
    );
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
    expect(
      desktopInputStates(c).firstWhere((r) => r.id == 'analog').lock,
      isNull,
    );
  });

  for (final mode in [0, 1, 2, 3, 4, 5]) {
    for (final variant in [
      Adi2Variant.pro,
      Adi2Variant.pro4se,
      Adi2Variant.pro4ex,
    ]) {
      test(
        '${variant.name}: Basic Mode $mode records inputs and independent loopbacks',
        () {
          final c = _Controller(variant)..status = statusFrame(mode: mode);
          addTearDown(c.dispose);
          // A pending Basic Mode write is not a substitute for current status.
          c.values[Adi2Addr.device << 8 | 6] = 7;
          expect(desktopUsbCaptureAvailable(c), isTrue);
          c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
          c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
          final routes = resolveCapturePairs(6, {
            for (final a in [Adi2Addr.line, Adi2Addr.ph34])
              a: c.confirmedValue(a, OutIdx.loopback),
          });
          expect(routes.map((r) => r.source), [
            'Analog In',
            'AES In',
            'SPDIF In',
          ]);
          expect(desktopOutputMeterTap(c, Adi2Addr.line, channels: 6), isNull);
          expect(
            desktopOutputMeterHint(c, Adi2Addr.line, channels: 6),
            mode == 3 ? isNull : 'Pegel nur mit Loopback',
          );
          c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
          c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 9;
          expect(desktopOutputMeterPair(c, Adi2Addr.line, channels: 6), 0);
          expect(desktopOutputMeterPair(c, Adi2Addr.ph34, channels: 6), 2);
          expect(desktopOutputMeterTap(c, Adi2Addr.line, channels: 6), 2);
          expect(desktopOutputMeterTap(c, Adi2Addr.ph34, channels: 6), 3);
          expect(desktopOutputMeterHint(c, Adi2Addr.line, channels: 6), isNull);
          expect(
            desktopInputStates(c).firstWhere((r) => r.id == 'analog').lock,
            'Loopback aktiv',
          );
          // Stereo exposes only 1/2; never use that pair for Phones' 5/6.
          expect(desktopOutputMeterPair(c, Adi2Addr.line), 0);
          expect(desktopOutputMeterPair(c, Adi2Addr.ph34), isNull);
          expect(desktopOutputMeterHint(c, Adi2Addr.ph34), 'USB-Paar fehlt');
          c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 2;
          expect(desktopOutputMeterPair(c, Adi2Addr.line, channels: 6), isNull);
          expect(desktopOutputMeterPair(c, Adi2Addr.ph34, channels: 6), isNull);
          c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 9;
          c.missing.add(Adi2Addr.line << 8 | OutIdx.loopback);
          expect(desktopOutputMeterPair(c, Adi2Addr.line, channels: 6), isNull);
          expect(desktopOutputMeterPair(c, Adi2Addr.ph34, channels: 6), isNull);
        },
      );
    }
  }
  test(
    'unknown current modes stay blank even with a confirmed USB setting',
    () {
      final c = _Controller(Adi2Variant.pro);
      addTearDown(c.dispose);
      c.values[Adi2Addr.device << 8 | 6] = 2;
      c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
      for (final status in [
        null,
        Adi2Status(List.filled(9, 0)),
        statusFrame(mode: 6),
        statusFrame(mode: 7),
      ]) {
        c.status = status;
        expect(desktopUsbCaptureAvailable(c), isFalse);
        expect(desktopOutputMeterPair(c, Adi2Addr.line, channels: 6), isNull);
        expect(
          desktopOutputMeterHint(c, Adi2Addr.line, channels: 6),
          'Kein USB-Pegel',
        );
      }
    },
  );

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    test('${variant.name}: Analog capture checks every confirmed loopback', () {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      final outputs = loopbackOutputs(c);
      for (final address in outputs) {
        c.values[address << 8 | OutIdx.loopback] = 0;
      }
      expect(desktopAnalogCaptureRoute(c).analog, isTrue);
      for (final address in outputs) {
        final key = address << 8 | OutIdx.loopback;
        final before = desktopMeterRouteSignature(c);
        c.confirmed[key] = 0;
        c.values[key] = 1; // Optimistic routing write; readback still says off.
        expect(desktopAnalogCaptureRoute(c).analog, isFalse);
        expect(desktopMeterRouteSignature(c), isNot(before));
        c.confirmed.remove(key);
        for (var raw = 1; raw <= 9; raw++) {
          c.values[address << 8 | OutIdx.loopback] = raw;
          final route = desktopAnalogCaptureRoute(c);
          expect(route.analog, raw > 3);
          expect(route.loopbacks, raw <= 3 ? [address] : isEmpty);
        }
        c.values[address << 8 | OutIdx.loopback] = 0;
        c.missing.add(address << 8 | OutIdx.loopback);
        expect(desktopAnalogCaptureRoute(c).analog, isFalse);
        c.missing.clear();
        c.values[address << 8 | OutIdx.loopback] = 10;
        expect(desktopAnalogCaptureRoute(c).analog, isFalse);
        c.values[address << 8 | OutIdx.loopback] = 0;
      }
      c.status = null;
      expect(desktopAnalogCaptureRoute(c).analog, isFalse);
      c.status = statusFrame(mode: 127);
      expect(desktopAnalogCaptureRoute(c).analog, isFalse);
    });

    test(
      '${variant.name}: Analog derivation requires confirmed, permitted input and free pair 1/2',
      () {
        final c = _Controller(variant)..status = statusFrame(mode: 3);
        addTearDown(c.dispose);
        for (final address in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          c.values[address << 8 | OutIdx.loopback] = 0;
          c.values[address << 8 | OutIdx.source] = 3;
        }
        expect(desktopOutputMeterDerived(c, Adi2Addr.line), isTrue);
        expect(desktopOutputMeterDerived(c, Adi2Addr.ph34), isTrue);
        c.values[Adi2Addr.line << 8 | OutIdx.source] = 0;
        expect(
          desktopOutputMeterDerived(c, Adi2Addr.line),
          isTrue,
        ); // Auto -> Analog.
        expect(desktopOutputMeterHint(c, Adi2Addr.line), isNull);
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 5;
        expect(
          desktopOutputMeterDerived(c, Adi2Addr.line),
          isTrue,
        ); // Other pair.
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 2;
        expect(desktopOutputMeterDerived(c, Adi2Addr.line), isFalse);
        expect(
          desktopOutputMeterHint(c, Adi2Addr.line),
          'Pegel nur mit Loopback',
        );
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
        c.missing.add(Adi2Addr.ph34 << 8 | OutIdx.loopback);
        expect(desktopOutputMeterDerived(c, Adi2Addr.line), isFalse);
        c.missing.clear();
        for (final index in [OutIdx.loopback, OutIdx.source]) {
          c.missing.add(Adi2Addr.line << 8 | index);
          expect(desktopOutputMeterDerived(c, Adi2Addr.line), isFalse);
          c.missing.clear();
        }
        c.values[Adi2Addr.line << 8 | OutIdx.source] = 3;
        for (final mode in [2, 4]) {
          c.status = statusFrame(mode: mode);
          expect(desktopOutputMeterDerived(c, Adi2Addr.line), isFalse);
        }
        c.status = null;
        expect(desktopOutputMeterDerived(c, Adi2Addr.line), isFalse);
        c.status = statusFrame(mode: 5);
        c.values[Adi2Addr.line << 8 | OutIdx.source] = 4;
        expect(
          desktopOutputMeterDerived(c, Adi2Addr.ph34),
          isTrue,
        ); // Follows Line.
      },
    );
  }

  test(
    'Round 71c DAC: independent Phones source controls meters and status',
    () {
      final c = _Controller(Adi2Variant.dac);
      addTearDown(c.dispose);
      c.selectedOutput = Adi2Addr.ph12;
      for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
        c.values[a << 8 | OutIdx.loopback] = 2;
        c.values[a << 8 | OutIdx.source] = 1;
      }
      c.values[Adi2Addr.ph12 << 8 | OutIdx.source] = 2;
      expect(desktopOutputMeterTap(c, Adi2Addr.ph12), isNull);
      expect(desktopOutputMeterHint(c, Adi2Addr.ph12), 'andere Quelle');
      expect(desktopOutputMeterTap(c, Adi2Addr.line), 2);
      final inputs = {for (final row in desktopInputStates(c)) row.id: row};
      expect(inputs['coax']!.selected, isFalse);
      expect(inputs['optical']!.selected, isTrue);
      c.values[Adi2Addr.line << 8 | OutIdx.source] = 3;
      expect(
        desktopInputStates(c).firstWhere((row) => row.id == 'usb').selected,
        isFalse,
      );
      c.status = statusFrame(io: 2 | 8 | 16); // Optical receiver locked/synced.
      expect(desktopOutputSync(c, Adi2Addr.ph12), (
        source: 'SPDIF',
        synced: true,
      ));
      expect(desktopOutputSync(c, Adi2Addr.line), isNull);
      c.values[Adi2Addr.ph12 << 8 | OutIdx.source] = 3;
      expect(desktopOutputMeterTap(c, Adi2Addr.ph12), 2);
      expect(desktopOutputMeterHint(c, Adi2Addr.ph12), isNull);
      expect(
        desktopInputStates(c).firstWhere((row) => row.id == 'usb').selected,
        isTrue,
      );
    },
  );

  test('DAC: gemeinsamer Loopback für alle Ausgänge mit gleicher Quelle', () {
    final c = _Controller(Adi2Variant.dac);
    addTearDown(c.dispose);
    const outputs = [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34];
    for (final a in outputs) {
      c.values[a << 8 | OutIdx.loopback] = 2;
      c.values[a << 8 | OutIdx.source] = 1;
    }
    final active = dacLoopbackAddress(c)!;
    for (final a in outputs) {
      expect(desktopOutputMeterDerived(c, a), isFalse);
      expect(desktopOutputMeterTap(c, a), 2);
      expect(desktopOutputMeterPair(c, a), 0);
      expect(desktopOutputMeterHint(c, a), isNull);
    }
    // Andere Quelle als der aktive Ausgang: kein Pegel, Hinweis.
    for (final other in outputs.where((a) => a != active)) {
      c.values[other << 8 | OutIdx.source] = 2;
      expect(desktopOutputMeterTap(c, other), isNull);
      expect(desktopOutputMeterHint(c, other), 'andere Quelle');
      expect(desktopOutputMeterTap(c, active), 2);
      c.values[other << 8 | OutIdx.source] = 1;
    }
    // pre FX bildet EQ/Lautstärke nicht ab.
    for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
      c.values[a << 8 | OutIdx.loopback] = 1;
    }
    expect(desktopOutputMeterTap(c, active), isNull);
    expect(desktopOutputMeterHint(c, active), 'Pegel nur vor FX');
    for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
      c.values[a << 8 | OutIdx.loopback] = 0;
    }
    // Seit Runde 72b liefert Aus bei SPDIF/Rec das Eingangssignal über USB.
    for (final source in [1, 2, 4, 5]) {
      for (final a in outputs) {
        c.values[a << 8 | OutIdx.source] = source;
      }
      for (final a in outputs) {
        expect(desktopOutputMeterInput(c, a), isTrue);
        expect(desktopOutputMeterDerived(c, a), isFalse);
        expect(desktopOutputMeterTap(c, a), 0);
        expect(desktopOutputMeterPair(c, a), 0);
        expect(desktopOutputMeterHint(c, a), isNull);
      }
    }
    // USB/Auto ohne Loopback liefert weiterhin keinen zuordenbaren Pegel.
    for (final source in [0, 3]) {
      for (final a in outputs) {
        c.values[a << 8 | OutIdx.source] = source;
      }
      for (final a in outputs) {
        expect(desktopOutputMeterInput(c, a), isFalse);
        expect(desktopOutputMeterTap(c, a), isNull);
        expect(desktopOutputMeterPair(c, a), isNull);
        expect(desktopOutputMeterHint(c, a), 'Pegel nur mit Loopback');
      }
    }
  });

  for (final variant in Adi2Variant.values) {
    test('${variant.name}: loopback-off hint requires device readback', () {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      c.values[Adi2Addr.device << 8 | 8] = 1;
      final outputs = [
        Adi2Addr.line,
        Adi2Addr.ph12,
        if (variant.hasPhones34) Adi2Addr.ph34,
      ];
      for (final output in outputs) {
        c.values[output << 8 | OutIdx.loopback] = 0;
        c.values[output << 8 | OutIdx.source] = variant.isDac ? 3 : 1;
      }
      for (final output in outputs) {
        expect(desktopOutputMeterDerived(c, output), isFalse);
        expect(desktopOutputMeterHint(c, output), 'Pegel nur mit Loopback');
      }
      // Line's confirmed route also supplies the Pro Phones measurement.
      c.missing.add(Adi2Addr.line << 8 | OutIdx.loopback);
      expect(desktopOutputMeterHint(c, Adi2Addr.line), 'Loopback unbekannt');
      c.missing.clear();
      c.confirmed[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
      expect(desktopOutputMeterHint(c, Adi2Addr.line), 'Loopback unbekannt');
      c.confirmed.clear();
      c.status = null;
      expect(desktopOutputMeterHint(c, Adi2Addr.line), 'Kein USB-Pegel');
    });
  }

  test('specific meter hints take precedence over loopback guidance', () {
    final c = _Controller(Adi2Variant.pro);
    addTearDown(c.dispose);
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
    c.status = statusFrame(io: 1 << 6);
    expect(c.usbClockWarning, isTrue);
    expect(
      desktopOutputMeterHint(c, Adi2Addr.line),
      desktopEmptyUsbMeterHint(c),
    );
    c.status = statusFrame();
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 8;
    expect(desktopOutputMeterHint(c, Adi2Addr.line), 'USB-Paar fehlt');
    expect(desktopOutputMeterHint(c, Adi2Addr.line, channels: 6), isNull);
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 1;
    expect(desktopOutputMeterHint(c, Adi2Addr.line), 'Pegel nur vor FX');
    c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
    expect(desktopOutputMeterHint(c, Adi2Addr.line), isNull);
  });

  for (final variant in Adi2Variant.values) {
    test(
      '${variant.name}: Phones measurement uses Line independently of Dual Phones',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        for (final address in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          c.values[address << 8 | OutIdx.loopback] = 0;
          c.values[address << 8 | OutIdx.source] = 1;
          c.values[address << 8 | OutIdx.mute] = 0;
          c.values[address << 8 | OutIdx.dim] = 0;
        }
        c.values[Adi2Addr.device << 8 | 8] = 1;
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 5;
        expect(
          desktopPhones12MeterRoute(c, channels: 6),
          variant.isDac ? isNull : (pair: 1, tap: 2),
        );
        expect(desktopPhones12MeterRoute(c), isNull); // Pair not captured.
        if (variant.isDac) return;
        expect(desktopOutputMeterHint(c, Adi2Addr.ph12), 'USB-Paar fehlt');
        expect(desktopOutputMeterHint(c, Adi2Addr.ph12, channels: 6), isNull);
        final signature = desktopMeterRouteSignature(c);
        c.values[Adi2Addr.device << 8 | 8] = 0;
        expect(desktopMeterRouteSignature(c), isNot(signature));
        expect(desktopPhones12MeterRoute(c, channels: 6), (pair: 1, tap: 2));
        c.values[Adi2Addr.device << 8 | 8] = 1;
        c.missing.add(Adi2Addr.device << 8 | 8);
        expect(desktopPhones12MeterRoute(c, channels: 6), (pair: 1, tap: 2));
        c.missing.clear();
        c.confirmed[Adi2Addr.device << 8 | 8] = 0; // Optimistic on only.
        expect(desktopPhones12MeterRoute(c, channels: 6), (pair: 1, tap: 2));
        c.confirmed.clear();
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
        expect(desktopPhones12MeterRoute(c, channels: 6), isNull);
        expect(
          desktopOutputMeterHint(c, Adi2Addr.ph12),
          'Pegel nur mit Loopback',
        );
        c.status = statusFrame(mode: 3);
        c.values[Adi2Addr.line << 8 | OutIdx.source] = 3;
        expect(desktopPhones12MeterRoute(c), (pair: 0, tap: 0));
        c.values[Adi2Addr.line << 8 | OutIdx.mute] = 1;
        expect(desktopPhones12MeterRoute(c), (pair: 0, tap: 0));
      },
    );
  }
}
