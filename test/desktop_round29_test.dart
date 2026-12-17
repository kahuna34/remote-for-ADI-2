import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/desktop/desktop_design_switch.dart';
import 'package:adi2_remote/ui/eq_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Device extends Adi2Controller {
  final values = <(int, int), int>{};
  final writes = <(int, int, int)>[];

  @override
  Adi2Variant get variant => Adi2Variant.pro;
  @override
  int? value(int address, int index) => values[(address, index)];
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  int? eqValue(int address, int index) => value(address, index);

  void report(int address, int index, int raw) {
    values[(address, index)] = raw;
    notifyListeners();
  }

  @override
  void set(int address, int index, int raw) =>
      writes.add((address, index, raw));
}

class _Analyzer extends AnalyzerController {
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
}

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  late AppLanguage previousLanguage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    previousLanguage = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
  });

  tearDown(() => AppLang.instance.language = previousLanguage);

  void viewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  for (final desktop in [false, true]) {
    for (final channel in [
      Adi2Addr.input,
      Adi2Addr.line,
      Adi2Addr.ph12,
      Adi2Addr.ph34,
    ]) {
      testWidgets(
        'Dual EQ device reports control channel highlighting: $desktop/$channel',
        (tester) async {
          final device = _Device();
          addTearDown(device.dispose);
          await AppSettings.instance.setDesktopDesign(desktop);
          viewport(
            tester,
            desktop ? const Size(1440, 900) : const Size(400, 900),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: EqPage(
                  ctrl: device,
                  channelAddr: channel,
                  title: 'EQ',
                  desktop: desktop,
                  desktopPresets: false,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          Finder side(bool right) => desktop
              ? find.byKey(
                  ValueKey(right ? 'desktop-eq-right' : 'desktop-eq-left'),
                )
              : find.descendant(
                  of: find.byType(EqSideSwitch),
                  matching: find.text(tr(right ? 'Rechts' : 'Links')),
                );

          void expectSide(bool right, bool dual, bool selected) {
            final label = desktop
                ? find.descendant(of: side(right), matching: find.byType(Text))
                : side(right);
            expect(
              tester.widget<Text>(label).style!.color,
              selected
                  ? (desktop ? Palette.amber : Palette.text)
                  : Palette.muted,
            );
            if (desktop) {
              final button = tester.widget<TextButton>(side(right));
              expect(button.onPressed != null, dual);
              expect(
                button.style!.backgroundColor!.resolve({}),
                selected ? Palette.surf2 : Colors.transparent,
              );
            } else {
              expect(
                tester.widget<EqSideSwitch>(find.byType(EqSideSwitch)).enabled,
                dual,
              );
              final container = find
                  .ancestor(of: side(right), matching: find.byType(Container))
                  .first;
              expect(
                (tester.widget<Container>(container).decoration!
                        as BoxDecoration)
                    .color,
                selected ? Palette.surf2 : Colors.transparent,
              );
            }
          }

          final dualIndex = channel == Adi2Addr.input ? 8 : OutIdx.dualEq;
          // Unknown and explicit off reports must never imply a selected side.
          for (final raw in [null, 0, 1]) {
            if (raw != null) device.report(channel, dualIndex, raw);
            await tester.pumpAndSettle();
            expectSide(false, raw == 1, raw == 1);
            expectSide(true, raw == 1, false);
          }
          await tester.tap(side(true));
          await tester.pumpAndSettle();
          expectSide(false, true, false);
          expectSide(true, true, true);
          expect(
            tester.widget<EqPlot>(find.byType(EqPlot)).eqAddr,
            channel + 2,
          );

          device.report(channel, dualIndex, 0);
          await tester.pumpAndSettle();
          expectSide(false, false, false);
          expectSide(true, false, false);
          expect(
            tester.widget<EqPlot>(find.byType(EqPlot)).eqAddr,
            channel + 1,
          );
          await tester.tap(side(false));
          await tester.pumpAndSettle();
          device.report(channel, dualIndex, 1);
          await tester.pumpAndSettle();
          expectSide(false, true, false);
          expectSide(true, true, true);
          expect(device.writes, isEmpty);
          expect(tester.takeException(), isNull);
        },
        variant: macOS,
      );
    }
  }

  for (final mode in ['overview', 'fullscreen', 'window']) {
    testWidgets('Analyzer selection has amber frame, fill and text: $mode', (
      tester,
    ) async {
      final analyzer = _Analyzer();
      addTearDown(analyzer.dispose);
      final device = _Device();
      addTearDown(device.dispose);
      viewport(tester, const Size(1440, 900));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: mode == 'window'
                ? DesktopAnalyzerWindow(
                    deviceController: device,
                    controller: analyzer,
                  )
                : AnalyzerPanel(
                    controller: analyzer,
                    expanded: true,
                    desktopOverview: true,
                  ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (mode == 'fullscreen') {
        await tester.tap(
          find.byKey(const ValueKey('desktop-analyzer-fullscreen')),
        );
        await tester.pumpAndSettle();
      }
      for (final bars in [false, true, false]) {
        final button = find
            .byKey(
              ValueKey(
                bars ? 'desktop-analyzer-bars' : 'desktop-analyzer-line',
              ),
            )
            .hitTestable();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(analyzer.bars, bars);
        for (final option in [false, true]) {
          final finder = find
              .byKey(
                ValueKey(
                  option ? 'desktop-analyzer-bars' : 'desktop-analyzer-line',
                ),
              )
              .hitTestable();
          final widget = tester.widget<TextButton>(finder);
          final selected = option == bars;
          expect(
            widget.style!.side!.resolve({})!.color,
            selected ? Palette.amber : Palette.line,
          );
          expect(
            widget.style!.backgroundColor!.resolve({}),
            selected ? Palette.surf2 : Colors.transparent,
          );
          expect(
            tester
                .widget<Text>(
                  find.descendant(of: finder, matching: find.byType(Text)),
                )
                .style!
                .color,
            selected ? Palette.amber : Palette.muted,
          );
        }
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }, variant: macOS);
  }

  testWidgets('App analyzer selection has amber frame, fill and text', (
    tester,
  ) async {
    await AppSettings.instance.setDesktopDesign(false);
    final analyzer = _Analyzer();
    addTearDown(analyzer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: analyzer.presentation,
            builder: (context, _) =>
                AnalyzerView.spectrum.viewControls(analyzer).single,
          ),
        ),
      ),
    );
    for (final bars in [false, true, false]) {
      await tester.tap(
        find.widgetWithText(ChoiceChip, tr(bars ? 'Balken' : 'Linien')),
      );
      await tester.pumpAndSettle();
      expect(analyzer.bars, bars);
      for (final option in [false, true]) {
        final chip = tester.widget<ChoiceChip>(
          find.widgetWithText(ChoiceChip, tr(option ? 'Balken' : 'Linien')),
        );
        expect(chip.selected, option == bars);
        expect(chip.side!.color, option == bars ? Palette.amber : Palette.line);
        expect(chip.selectedColor, Palette.surf2);
        expect(chip.backgroundColor, Palette.bg);
        expect(
          chip.labelStyle!.color,
          option == bars ? Palette.amber : Palette.muted,
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('Desktop analyzer settings highlight the selected display', (
    tester,
  ) async {
    final analyzer = _Analyzer();
    addTearDown(analyzer.dispose);
    viewport(tester, const Size(1440, 900));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAnalyzerSettings(context, analyzer, null),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final modes = find.byKey(const ValueKey('analyzer-spectrum-mode'));
    for (final bars in [false, true]) {
      final button = find.descendant(
        of: modes,
        matching: find.widgetWithText(
          OutlinedButton,
          tr(bars ? 'Balken' : 'Linien'),
        ),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(analyzer.bars, bars);
      for (final option in [false, true]) {
        final finder = find.descendant(
          of: modes,
          matching: find.widgetWithText(
            OutlinedButton,
            tr(option ? 'Balken' : 'Linien'),
          ),
        );
        final style = tester.widget<OutlinedButton>(finder).style!;
        expect(
          style.side!.resolve({})!.color,
          option == bars ? Palette.amber : Palette.line,
        );
        expect(
          style.backgroundColor!.resolve({}),
          option == bars ? Palette.surf2 : Palette.bg,
        );
        expect(
          style.textStyle!.resolve({})!.color,
          option == bars ? Palette.amber : Palette.muted,
        );
      }
    }
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final language in AppLanguage.values) {
    testWidgets('Design switch uses Compact translation: $language', (
      tester,
    ) async {
      AppLang.instance.language = language;
      final device = _Device();
      addTearDown(device.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: DesktopDesignSwitch(ctrl: device)),
        ),
      );
      expect(
        find.text(language == AppLanguage.en ? 'Compact' : 'Kompakt'),
        findsOneWidget,
      );
      expect(find.text('Desktop'), findsOneWidget);
      expect(
        tr('Ausgeschaltet: Kompakt'),
        language == AppLanguage.en ? 'Off: Compact' : 'Ausgeschaltet: Kompakt',
      );
      await tester.tap(find.byKey(const ValueKey('design-smart')));
      await tester.pumpAndSettle();
      expect(AppSettings.instance.desktopDesign, isFalse);
    }, variant: macOS);
  }
}
