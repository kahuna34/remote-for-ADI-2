import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/usb_cc_mode.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/ui/param_tile.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/ui/source_option.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:flutter/material.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/desktop/desktop_level_data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Controller extends Adi2Controller {
  _Controller(this.deviceVariant) : values = offlineDefaults(deviceVariant);
  final Adi2Variant deviceVariant;
  UsbCcMode mode = UsbCcMode.unknown;
  @override
  UsbCcMode get ccMode => mode;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    values[address << 8 | index] = raw;
    notifyListeners();
  }

  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int? confirmedValue(int address, int index) => value(address, index);
}

Adi2Status sourceStatus({
  int mode = 2,
  bool multi = false,
  int clock = 0,
  bool aes = false,
  bool spdif = false,
}) {
  final io = (clock << 6) | (aes ? 1 : 0) | (spdif ? 2 : 0);
  return Adi2Status([
    0,
    for (var byte = 0; byte < 4; byte++) (io >> (byte * 7)) & 127,
    0,
    0,
    0,
    0,
    mode,
    multi ? 16 : 0,
    0,
    0,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final language = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    addTearDown(() => AppLang.instance.language = language);
  });

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    test('$variant: Main source availability follows reported Basic Mode', () {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      for (final mode in [0, 1, 2, 3, 4, 5]) {
        c.status = sourceStatus(mode: mode, multi: true);
        // A pending device parameter is never substituted for current status.
        c.values[Adi2Addr.device << 8 | 6] = (mode + 1) % 6;
        final def = c.outputSourceDefinition;
        final allowed = switch (mode) {
          1 =>
            def.options!.where((source) => !source.startsWith('USB')).toSet(),
          2 => {'Auto', 'USB 1/2'},
          3 => {'Auto', 'Analog'},
          4 => {'Auto', 'AES', 'SPDIF'},
          _ => def.options!.toSet(),
        };
        for (var raw = def.min; raw <= def.max; raw++) {
          expect(
            c.isParamValueDisabled(Adi2Addr.line, OutIdx.source, raw),
            !allowed.contains(def.options![raw]),
            reason: '$variant mode=$mode source=${def.options![raw]}',
          );
          expect(
            c.isParamValueDisabled(Adi2Addr.ph34, OutIdx.source, raw),
            mode == 5,
          );
        }
      }
    });

    test('$variant: AD/DA blocks both USB writes only on Line Out', () async {
      final c = Adi2Controller();
      addTearDown(c.dispose);
      await c.startOffline(variant);
      c.status = sourceStatus(mode: 1, multi: true);
      final def = c.outputSourceDefinition;
      for (var raw = def.min; raw <= def.max; raw++) {
        c.set(Adi2Addr.line, OutIdx.source, 0);
        c.set(Adi2Addr.line, OutIdx.source, raw);
        expect(
          c.value(Adi2Addr.line, OutIdx.source),
          def.options![raw].startsWith('USB') ? 0 : raw,
        );
        c.set(Adi2Addr.ph34, OutIdx.source, raw);
        expect(c.value(Adi2Addr.ph34, OutIdx.source), raw);
      }
    });

    test('$variant: disabled reasons match reported mode and language', () {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        for (final mode in [0, 1, 2, 3, 4, 5]) {
          c.status = sourceStatus(mode: mode, multi: true);
          final modeName = deviceParams(variant)
              .firstWhere((d) => d.index == 6)
              .options![mode];
          for (var raw = 0; raw <= c.outputSourceDefinition.max; raw++) {
            final disabled = c.isParamValueDisabled(
              Adi2Addr.line,
              OutIdx.source,
              raw,
            );
            expect(
              c.sourceDisabledReason(Adi2Addr.line, raw),
              disabled
                  ? (language == AppLanguage.de
                        ? 'Im Modus $modeName nicht verfügbar'
                        : 'Unavailable in $modeName mode')
                  : isNull,
            );
            expect(
              c.sourceDisabledReason(Adi2Addr.ph34, raw),
              mode == 5
                  ? (language == AppLanguage.de
                        ? 'Folgt Line Out'
                        : 'Follows Line Out')
                  : isNull,
            );
          }
        }
        for (final mode in [0, 1, 2, 3, 4]) {
          c.status = sourceStatus(mode: mode);
          expect(c.sourceDisabledReason(Adi2Addr.ph34, 5), isNull);
        }
        c.status = null;
        expect(c.sourceDisabledReason(Adi2Addr.line, 4), isNull);
        c.status = sourceStatus(mode: 7);
        expect(c.sourceDisabledReason(Adi2Addr.line, 4), isNull);
        c.status = Adi2Status(sourceStatus().raw.take(10).toList());
        expect(c.sourceDisabledReason(Adi2Addr.ph34, 5), isNull);
        expect(c.sourceDisabledReason(Adi2Addr.line, 4), isNull);
      }
    });

    test(
      '$variant: USB layout overrides status; Stereo USB 3/4 stays selectable',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        for (final basic in [0, 1, 2, 3, 4]) {
          c.status = sourceStatus(mode: basic); // Unreliable bit stays off.
          for (final mode in UsbCcMode.values) {
            c.mode = mode;
            for (final channels in <int?>[null, 2, 6, 8]) {
              c.updateAnalyzerCaptureChannels(channels);
              final expected = mode == UsbCcMode.multi
                  ? true
                  : mode == UsbCcMode.stereo
                  ? false
                  : channels == null
                  ? null
                  : channels > 2;
              expect(c.usbMultichannel, expected);
              expect(
                c.isParamValueDisabled(Adi2Addr.ph34, OutIdx.source, 5),
                isFalse,
              );
              expect(c.sourceDisabledReason(Adi2Addr.ph34, 5), isNull);
              c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 5;
              expect(
                c.formatOutputSource(Adi2Addr.ph34),
                expected == false ? 'USB 3/4 → USB 1/2' : 'USB 3/4',
              );
            }
          }
        }
        c.mode = UsbCcMode.unknown;
        c.updateAnalyzerCaptureChannels(null);
        c.status = sourceStatus(multi: true);
        expect(c.usbMultichannel, isNull); // A set bit is no evidence either.
        expect(c.formatOutputSource(Adi2Addr.ph34), 'USB 3/4');
      },
    );

    test(
      '$variant: absent, truncated and reserved modes imply no restrictions',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        for (final status in <Adi2Status?>[
          null,
          for (var size = 0; size < 10; size++)
            Adi2Status(List.filled(size, 0)),
          sourceStatus(mode: 6),
          sourceStatus(mode: 7),
        ]) {
          c.status = status;
          c.values[Adi2Addr.device << 8 | 6] = 5;
          expect(c.reportedBasicMode, isNull);
          for (final output in [Adi2Addr.line, Adi2Addr.ph34]) {
            for (var raw = 0; raw <= c.outputSourceDefinition.max; raw++) {
              expect(
                c.isParamValueDisabled(output, OutIdx.source, raw),
                isFalse,
              );
            }
            c.values[output << 8 | OutIdx.source] = 0;
            expect(c.formatOutputSource(output), 'Auto');
          }
          expect(c.usbClockWarning, isFalse);
        }
      },
    );

    test('$variant: DAC-mode list maps Analog=4, USB 1/2=5 and caps at 6', () {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      c.status = sourceStatus(mode: 5);
      final def = c.outputSourceDefinition;
      expect(def.options, [
        'Auto',
        'AES',
        'SPDIF coax',
        'Optical',
        'Analog',
        'USB 1/2',
        'USB 3/4',
      ]);
      expect(def.max, 6);
      expect(def.format(4), 'Analog');
      expect(def.format(5), 'USB 1/2');
      expect(c.isParamValueDisabled(Adi2Addr.line, OutIdx.source, 7), isTrue);
      for (var raw = 0; raw <= def.max; raw++) {
        c.values[Adi2Addr.line << 8 | OutIdx.source] = raw;
        c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 2; // deliberately stale
        expect(
          c.isParamValueDisabled(Adi2Addr.ph34, OutIdx.source, raw),
          isTrue,
        );
        expect(
          c.isParamValueDisabled(Adi2Addr.ph34, OutIdx.volume, -300),
          isFalse,
        );
        expect(
          c.isParamValueDisabled(Adi2Addr.ph34, OutIdx.loudness, 1),
          isFalse,
        );
        expect(
          c.formatOutputSource(Adi2Addr.ph34),
          raw == 0 ? 'wie Line Out' : 'wie Line Out → ${def.format(raw)}',
        );
        final inputs = {for (final row in desktopInputStates(c)) row.id: row};
        c.selectedOutput = Adi2Addr.ph34;
        final following = {
          for (final row in desktopInputStates(c)) row.id: row,
        };
        expect(following['analog']!.selected, raw == 4);
        expect(following['usb']!.selected, raw == 5 || raw == 6);
        // Keep the receiver's lock metadata independent of explicit source.
        expect(inputs['optical']!.rate, isNull);
        expect(following['optical']!.selected, raw == 3);
        expect(following['coax']!.selected, raw == 2);
      }
      c.status = sourceStatus(mode: 1);
      expect(c.outputSourceDefinition.options![3], 'Analog');
      expect(c.outputSourceDefinition.options![4], 'USB 1/2');
    });
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    testWidgets(
      '$variant: desktop parameter choices keep disabled source reasons',
      (tester) async {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        c.status = sourceStatus(mode: 1);
        Future<void> show({required bool buttons}) => tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: ParamTile(
                ctrl: c,
                address: Adi2Addr.line,
                def: c.outputSourceDefinition,
                desktop: true,
                choiceButtons: buttons,
              ),
            ),
          ),
        );
        await show(buttons: true);
        await tester.pumpAndSettle();
        final selection = tester.widget<DesktopSelection<int>>(
          find.byType(DesktopSelection<int>),
        );
        for (final raw in [4, 5]) {
          expect(selection.items[raw].enabled, isFalse);
          expect(
            selection.items[raw].disabledReason,
            'Im Modus AD/DA nicht verfügbar',
          );
          final label = find.text(c.outputSourceDefinition.format(raw));
          expect(
            tester.widget<Text>(label).style!.decoration,
            TextDecoration.lineThrough,
          );
          final button = tester.widget<OutlinedButton>(
            find
                .ancestor(of: label, matching: find.byType(OutlinedButton))
                .first,
          );
          expect(button.onPressed, isNull);
          await tester.tap(label);
          await tester.pumpAndSettle();
          expect(c.writes, isEmpty);
        }
        await show(buttons: false);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DesktopDropdown<int>));
        await tester.pumpAndSettle();
        for (final raw in [4, 5]) {
          final label = find.text(c.outputSourceDefinition.format(raw));
          final row = tester.widget<ListTile>(
            find.ancestor(of: label, matching: find.byType(ListTile)).first,
          );
          expect(row.enabled, isFalse);
          expect(row.onTap, isNull);
          expect((row.subtitle as Text).data, 'Im Modus AD/DA nicht verfügbar');
          expect(
            tester.widget<Text>(label).style!.decoration,
            TextDecoration.lineThrough,
          );
          await tester.tap(label);
          await tester.pumpAndSettle();
          expect(c.writes, isEmpty);
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      '$variant: app source choices explain and reject disabled taps',
      (tester) async {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        for (final (mode, address) in [
          for (final mode in [1, 2, 3, 4]) (mode, Adi2Addr.line),
          (2, Adi2Addr.ph34),
        ]) {
          c.status = sourceStatus(mode: mode);
          // Even a stale selected USB source must look disabled, without a fill.
          c.values[address << 8 | OutIdx.source] = 4;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: ParamTile(
                    ctrl: c,
                    address: address,
                    def: c.outputSourceDefinition,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final choices = tester.widget<ParamChoices>(
            find.byType(ParamChoices),
          );
          for (final raw in choices.disabledIndices) {
            final label = find.text(choices.labels[raw]);
            await tester.ensureVisible(label);
            final reason = c.sourceDisabledReason(address, raw)!;
            expect(
              tester.widget<Text>(label).style!.decoration,
              TextDecoration.lineThrough,
            );
            final option = find
                .ancestor(of: label, matching: find.byType(SourceOption))
                .first;
            expect(tester.widget<SourceOption>(option).reason, reason);
            expect(
              find.descendant(of: option, matching: find.text(reason)),
              findsOneWidget,
            );
            final opacity = find
                .descendant(of: option, matching: find.byType(Opacity))
                .first;
            expect(tester.widget<Opacity>(opacity).opacity, 0.33);
            final ink = tester.widget<InkWell>(
              find.ancestor(of: label, matching: find.byType(InkWell)).first,
            );
            expect(ink.onTap, isNull);
            final before = c.writes.length;
            await tester.tap(label);
            await tester.pumpAndSettle();
            expect(c.writes.length, before);
          }
          expect(tester.takeException(), isNull);
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      '$variant: app settings use DAC-mode indices and lock only Phones source',
      (tester) async {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        c.status = sourceStatus(mode: 5);
        Future<void> show(int address) => tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: c,
                builder: (context, _) => ParamTile(
                  ctrl: c,
                  address: address,
                  // Even a definition retained by a caller must follow current status.
                  def: outputParams(
                    variant,
                    phones: address != Adi2Addr.line,
                  ).firstWhere((d) => d.index == OutIdx.source),
                ),
              ),
            ),
          ),
        );
        await show(Adi2Addr.line);
        for (final (raw, label) in [(4, 'Analog'), (5, 'USB 1/2')]) {
          final choices = tester.widget<ParamChoices>(
            find.byType(ParamChoices),
          );
          expect(choices.labels[raw], label);
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
          expect(c.writes.last, (Adi2Addr.line, OutIdx.source, raw));
        }
        await show(Adi2Addr.ph34);
        expect(find.text('wie Line Out → USB 1/2'), findsOneWidget);
        expect(find.byType(ParamChoices), findsNothing);
        expect(tester.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);
        expect(find.byTooltip('Folgt Line Out'), findsOneWidget);
        c.status = sourceStatus(mode: 2);
        c.notifyListeners();
        await tester.pumpAndSettle();
        final choices = tester.widget<ParamChoices>(find.byType(ParamChoices));
        expect(choices.labels[3], 'Analog');
        expect(choices.labels[4], 'USB 1/2');
        expect(choices.disabledIndices, isNot(contains(5)));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  for (final language in AppLanguage.values) {
    testWidgets(
      'Stereo USB 3/4 is labelled and selectable in app (${language.name})',
      (tester) async {
        AppLang.instance.language = language;
        final c = _Controller(Adi2Variant.pro)
          ..status = sourceStatus()
          ..mode = UsbCcMode.stereo;
        addTearDown(c.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: ParamTile(
                ctrl: c,
                address: Adi2Addr.ph34,
                def: c.outputSourceDefinition,
              ),
            ),
          ),
        );
        final choices = tester.widget<ParamChoices>(find.byType(ParamChoices));
        expect(choices.labels[5], 'USB 3/4 → USB 1/2');
        expect(choices.disabledIndices, isNot(contains(5)));
        await tester.tap(find.text('USB 3/4 → USB 1/2'));
        await tester.pumpAndSettle();
        expect(c.writes.last, (Adi2Addr.ph34, OutIdx.source, 5));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  test('Auto labels use only unambiguous reported routing', () {
    final c = _Controller(Adi2Variant.pro);
    addTearDown(c.dispose);
    for (final a in [Adi2Addr.line, Adi2Addr.ph34]) {
      c.values[a << 8 | OutIdx.source] = 0;
    }
    c.status = sourceStatus();
    expect(c.formatOutputSource(Adi2Addr.line), 'Auto → USB 1/2');
    expect(c.formatOutputSource(Adi2Addr.ph34), 'Auto → USB 1/2');
    c.status = sourceStatus(mode: 3);
    expect(c.formatOutputSource(Adi2Addr.line), 'Auto → Analog');
    expect(c.formatOutputSource(Adi2Addr.ph34), 'Auto');
    for (final aes in [false, true]) {
      for (final spdif in [false, true]) {
        c.status = sourceStatus(mode: 4, aes: aes, spdif: spdif);
        expect(
          c.formatOutputSource(Adi2Addr.line),
          aes == spdif
              ? 'Auto'
              : aes
              ? 'Auto → AES'
              : 'Auto → SPDIF',
        );
      }
    }
    for (final mode in [0, 1, 5]) {
      c.status = sourceStatus(mode: mode, aes: true);
      expect(c.formatOutputSource(Adi2Addr.line), 'Auto');
    }
    c.values[Adi2Addr.line << 8 | OutIdx.source] = 4;
    expect(c.formatOutputSource(Adi2Addr.ph34), 'wie Line Out → Analog');
    c.values.remove(Adi2Addr.line << 8 | OutIdx.source);
    expect(c.formatOutputSource(Adi2Addr.ph34), 'wie Line Out');
  });

  test(
    'external-clock warning excludes both internal encodings and DAC mode',
    () {
      for (final variant in Adi2Variant.values) {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        for (final mode in [0, 1, 2, 3, 4, 5]) {
          for (var clock = 0; clock < 4; clock++) {
            c.status = sourceStatus(mode: mode, clock: clock);
            final warn =
                variant.hasInput && mode != 5 && (clock == 1 || clock == 2);
            expect(c.usbClockWarning, warn);
            expect(
              desktopEmptyUsbMeterHint(c),
              warn ? 'USB stumm: Clock nicht intern' : 'Kein USB-Pegel',
            );
            if (warn) {
              expect(
                desktopOutputMeterHint(c, Adi2Addr.line),
                'USB stumm: Clock nicht intern',
              );
            }
          }
        }
      }
    },
  );

  test(
    'controller blocks unavailable source writes and leaves volume/EQ editable',
    () async {
      final c = Adi2Controller();
      addTearDown(c.dispose);
      await c.startOffline(Adi2Variant.pro);
      c.status = sourceStatus(mode: 5);
      c.set(Adi2Addr.line, OutIdx.source, 4);
      expect(c.value(Adi2Addr.line, OutIdx.source), 4);
      c.set(Adi2Addr.line, OutIdx.source, 5);
      expect(c.value(Adi2Addr.line, OutIdx.source), 5);
      final phonesSource = c.value(Adi2Addr.ph34, OutIdx.source);
      c.set(Adi2Addr.ph34, OutIdx.source, 4);
      expect(c.value(Adi2Addr.ph34, OutIdx.source), phonesSource);
      c.set(Adi2Addr.ph34, OutIdx.volume, -600);
      expect(c.volumeTarget(Adi2Addr.ph34), -600);
      c.setEq(Adi2Addr.ph34 + 1, EqIdx2.enable, 1);
      expect(c.eqValue(Adi2Addr.ph34 + 1, EqIdx2.enable), 1);
      c.status = sourceStatus();
      c.set(Adi2Addr.line, OutIdx.source, 1);
      expect(c.value(Adi2Addr.line, OutIdx.source), 5); // blocked AES write
      c.set(Adi2Addr.line, OutIdx.source, 4);
      expect(c.value(Adi2Addr.line, OutIdx.source), 4);
    },
  );

  test(
    'DAC-mode USB indicators use current indices, including following Phones',
    () {
      final c = _Controller(Adi2Variant.pro);
      addTearDown(c.dispose);
      c.status = sourceStatus(mode: 5);
      c.values[Adi2Addr.ph34 << 8 | OutIdx.source] =
          4; // stale independent source
      for (final output in [Adi2Addr.line, Adi2Addr.ph34]) {
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = output == Adi2Addr.line
            ? 2
            : 0;
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = output == Adi2Addr.ph34
            ? 2
            : 0;
        for (final raw in [1, 2, 3, 4, 5, 6]) {
          c.values[Adi2Addr.line << 8 | OutIdx.source] = raw;
          expect(analyzerCalibrationUsesUsb(c), raw == 5 || raw == 6);
        }
      }
    },
  );

  test(
    'physical ADI-2 DAC source definition and availability remain unchanged',
    () {
      final c = _Controller(Adi2Variant.dac);
      addTearDown(c.dispose);
      c.status = sourceStatus(mode: 5, clock: 1);
      expect(c.outputSourceDefinition.options, [
        'Auto',
        'SPDIF coax',
        'Optical',
        'USB',
        'USB (Rec coax)',
        'USB (Rec opt.)',
      ]);
      for (var raw = 0; raw <= 5; raw++) {
        expect(
          c.isParamValueDisabled(Adi2Addr.ph34, OutIdx.source, raw),
          isFalse,
        );
        c.values[Adi2Addr.ph34 << 8 | OutIdx.source] = raw;
        expect(
          c.formatOutputSource(Adi2Addr.ph34),
          c.outputSourceDefinition.format(raw),
        );
      }
    },
  );
}
