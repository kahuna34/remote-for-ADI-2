import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Device extends Adi2Controller {
  _Device({this.variant = Adi2Variant.dac})
    : values = offlineDefaults(variant) {
    selectedOutput = Adi2Addr.line;
    state = ConnState.connected;
  }
  @override
  final Adi2Variant variant;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  @override
  int? reportedBasicMode;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int? confirmedValue(int address, int index) => value(address, index);
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    values[address << 8 | index] = raw;
    notifyListeners();
  }

  @override
  Future<void> requestPresetNames() async {}
}

class _Analyzer extends AnalyzerController {
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
}

const _frame = AnalyzerFrame(
  sampleRate: 48000,
  spectrum: [0, .1],
  peak: [-20, -20],
  rms: [-25, -25],
  clipped: [false, false],
);

String _fullHint(String source) => trf(
  'Quelle ist {quelle}, nicht USB. Wiedergabe vom Computer ist an diesem Ausgang nicht zu hören.',
  {'quelle': source},
);
String _shortHint(String source) =>
    trf('Quelle ist {quelle}, nicht USB.', {'quelle': source});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppLanguage previousLanguage;
  setUp(() async {
    previousLanguage = AppLang.instance.language;
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setEasyMode(false);
    await AppSettings.instance.setAutoFullscreenEq(false);
    await AppSettings.instance.setAnalyzerMainView(AnalyzerMainView.spectrum);
  });
  tearDown(() => AppLang.instance.language = previousLanguage);

  test(
    'DAC source options include USB recording modes and uncritical Auto',
    () {
      for (final (raw, expected) in [
        (0, true), // Auto
        (1, false), // SPDIF coax
        (2, false), // Optical
        (3, true), // USB
        (4, true), // USB (Rec coax)
        (5, true), // USB (Rec opt.)
      ]) {
        expect(isUsbSource(Adi2Variant.dac, raw, phones: false), expected);
      }
    },
  );

  test('Pro, SE, EX Phones 3/4 and DAC Basic Mode use their own options', () {
    for (final variant in Adi2Variant.values.where((v) => !v.isDac)) {
      expect(isUsbSource(variant, 1, phones: false), false); // AES
      expect(isUsbSource(variant, 3, phones: false), false); // Analog
      expect(isUsbSource(variant, 5, phones: false), true); // USB 3/4
      expect(isUsbSource(variant, 0, phones: false), true); // Auto
    }
    expect(isUsbSource(Adi2Variant.pro4ex, 6, phones: true, ph34: true), false);
    // Basic Mode DAC changes raw 4 from USB 1/2 to Analog and raw 6 to USB.
    expect(isUsbSource(Adi2Variant.pro4ex, 4, phones: true, ph34: true), true);
    expect(
      isUsbSource(
        Adi2Variant.pro4ex,
        4,
        phones: true,
        ph34: true,
        basicMode: 5,
      ),
      false,
    );
    expect(
      isUsbSource(
        Adi2Variant.pro4ex,
        6,
        phones: true,
        ph34: true,
        basicMode: 5,
      ),
      true,
    );
  });

  test('hints follow Line readbacks, suppress Auto and unknown values', () {
    final device = _Device(variant: Adi2Variant.pro4ex);
    try {
      device.set(Adi2Addr.line, OutIdx.source, 1);
      device.set(Adi2Addr.ph12, OutIdx.source, 5);
      expect(device.nonUsbOutputSource(Adi2Addr.ph12), 'AES');
      device.set(Adi2Addr.ph34, OutIdx.source, 6);
      expect(device.nonUsbOutputSource(Adi2Addr.ph34), 'ADAT 3/4');
      device.reportedBasicMode = 5;
      expect(device.nonUsbOutputSource(Adi2Addr.ph34), 'AES');
      device.set(Adi2Addr.line, OutIdx.source, 0);
      expect(device.nonUsbOutputSource(Adi2Addr.ph34), isNull);
      for (final raw in [-1, 99]) {
        device.set(Adi2Addr.line, OutIdx.source, raw);
        expect(device.nonUsbOutputSource(Adi2Addr.ph12), isNull);
      }
      device.values.remove(Adi2Addr.line << 8 | OutIdx.source);
      expect(device.nonUsbOutputSource(Adi2Addr.ph12), isNull);
    } finally {
      device.dispose();
    }
  });

  test('DAC Phones hint follows its own source independently of Line', () {
    final device = _Device();
    addTearDown(device.dispose);
    device.set(Adi2Addr.line, OutIdx.source, 1);
    for (final (raw, expected) in [
      (1, 'SPDIF coax'),
      (2, 'Optical'),
      (0, null),
      (3, null),
      (4, null),
      (5, null),
      (99, null),
    ]) {
      device.set(Adi2Addr.ph12, OutIdx.source, raw);
      expect(device.nonUsbOutputSource(Adi2Addr.ph12), expected);
      expect(device.nonUsbOutputSource(Adi2Addr.line), 'SPDIF coax');
    }
    device.values.remove(Adi2Addr.ph12 << 8 | OutIdx.source);
    expect(device.nonUsbOutputSource(Adi2Addr.ph12), isNull);
    expect(device.resolvedOutputSource(Adi2Addr.ph12), isNull);
    expect(device.formatOutputSource(Adi2Addr.ph12), '—');
  });

  for (final language in AppLanguage.values) {
    for (final (platform, size) in [
      (TargetPlatform.macOS, const Size(800, 1280)),
      (TargetPlatform.android, const Size(390, 844)),
      (TargetPlatform.android, const Size(800, 1280)),
    ]) {
      testWidgets(
        'DAC Phones source picker and hint $platform $size ${language.name}',
        (tester) async {
          AppLang.instance.language = language;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          final device = _Device()..selectedOutput = Adi2Addr.ph12;
          try {
            device.set(Adi2Addr.line, OutIdx.source, 1);
            device.set(Adi2Addr.ph12, OutIdx.source, 3);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(body: OutputsPage(ctrl: device)),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text(_fullHint('SPDIF coax')), findsNothing);
            expect(find.byTooltip(_fullHint('SPDIF coax')), findsNothing);
            final tiles = find.byKey(const ValueKey('output-tiles'));
            await tester.tap(
              find.descendant(of: tiles, matching: find.text('USB')),
            );
            await tester.pumpAndSettle();
            device.writes.clear();
            await tester.tap(find.text('Optical'));
            await tester.pumpAndSettle();
            expect(device.writes, [(Adi2Addr.ph12, OutIdx.source, 2)]);
            expect(device.value(Adi2Addr.line, OutIdx.source), 1);
            if (platform == TargetPlatform.macOS) {
              expect(find.byTooltip(_fullHint('Optical')), findsOneWidget);
            } else {
              expect(find.text(_fullHint('Optical')), findsOneWidget);
            }
            device.set(Adi2Addr.line, OutIdx.source, 3);
            await tester.pump();
            expect(device.nonUsbOutputSource(Adi2Addr.ph12), 'Optical');
            device.set(Adi2Addr.ph12, OutIdx.source, 3);
            await tester.pump();
            expect(find.text(_fullHint('Optical')), findsNothing);
            expect(find.byTooltip(_fullHint('Optical')), findsNothing);
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            device.dispose();
          }
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }

    for (final desktop in [false, true]) {
      testWidgets(
        '${desktop ? 'Desktop strip' : 'Compact host'} hint ${language.name}',
        (tester) async {
          AppLang.instance.language = language;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = desktop
              ? const Size(1440, 1000)
              : const Size(800, 1280);
          addTearDown(tester.view.reset);
          final device = _Device();
          final analyzer = AnalyzerController();
          try {
            device.set(Adi2Addr.line, OutIdx.source, 1);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(
                  body: OutputsPage(
                    ctrl: device,
                    desktopAnalyzer: desktop ? analyzer : null,
                    desktopOutputsOnly: desktop,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(find.byTooltip(_fullHint('SPDIF coax')), findsWidgets);
            if (desktop) {
              final label = tester.widget<Text>(
                find.byKey(
                  const ValueKey('desktop-channel-source-${Adi2Addr.line}'),
                ),
              );
              expect(label.style?.color, Palette.amber);
            } else {
              expect(
                tester.widget<Text>(find.text('SPDIF coax')).style?.color,
                Palette.amber,
              );
              expect(
                find.byKey(const ValueKey('output-source-hint')),
                findsNothing,
              );
            }
            device.writes.clear();
            for (final raw in [3, 0, 99]) {
              device.set(Adi2Addr.line, OutIdx.source, raw);
              await tester.pump();
              expect(find.byTooltip(_fullHint('SPDIF coax')), findsNothing);
              if (desktop) {
                final label = tester.widget<Text>(
                  find.byKey(
                    const ValueKey('desktop-channel-source-${Adi2Addr.line}'),
                  ),
                );
                expect(label.style?.color, isNot(Palette.amber));
              }
            }
            expect(device.writes, [
              for (final raw in [3, 0, 99]) (Adi2Addr.line, OutIdx.source, raw),
            ]); // No automatic source writes from the presentation.
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            analyzer.dispose();
            await tester.pump();
            device.dispose();
          }
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );
    }

    testWidgets('phone/tablet shows a source hint line ${language.name}', (
      tester,
    ) async {
      AppLang.instance.language = language;
      final device = _Device();
      try {
        device.set(Adi2Addr.line, OutIdx.source, 1);
        for (final size in [const Size(390, 844), const Size(800, 1280)]) {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(body: OutputsPage(ctrl: device)),
            ),
          );
          await tester.pump();
          expect(find.text(_fullHint('SPDIF coax')), findsOneWidget);
          expect(
            tester
                .widget<Text>(find.byKey(const ValueKey('output-source-hint')))
                .style
                ?.color,
            Palette.amber,
          );
          expect(tester.takeException(), isNull);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        device.dispose();
      }
    });

    for (final (compact, spectrumOnly) in [
      (false, false),
      (true, false),
      (false, true),
    ]) {
      testWidgets(
        'DAC has no source hint with/without data and demo suppression compact=$compact spectrumOnly=$spectrumOnly ${language.name}',
        (tester) async {
          AppLang.instance.language = language;
          final device = _Device();
          final analyzer = AnalyzerController()
            ..status = AnalyzerStatus.captureFailed;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = compact
              ? const Size(390, 172)
              : spectrumOnly
              ? const Size(844, 390)
              : const Size(390, 844);
          addTearDown(tester.view.reset);
          Future<void> show() async {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(
                  body: AnalyzerDisplay(
                    controller: analyzer,
                    deviceController: device,
                    compact: compact,
                    spectrumOnly: spectrumOnly,
                  ),
                ),
              ),
            );
            await tester.pump();
          }

          try {
            device.set(Adi2Addr.line, OutIdx.source, 1);
            device.set(Adi2Addr.line, OutIdx.loopback, 2);
            await show();
            expect(
              find.byKey(const ValueKey('analyzer-source-hint')),
              findsNothing,
            );
            expect(
              find.text(AnalyzerDisplay.statusText(analyzer.status)),
              findsOneWidget,
            );
            device.set(Adi2Addr.line, OutIdx.source, 3);
            await show();
            expect(
              find.byKey(const ValueKey('analyzer-source-hint')),
              findsNothing,
            );
            device.set(Adi2Addr.line, OutIdx.source, 1);
            device.state = ConnState.offline;
            await show();
            expect(
              find.byKey(const ValueKey('analyzer-source-hint')),
              findsNothing,
            );
            expect(
              find.text(tr('Im Demo-Modus ist der Analyzer nicht verfügbar.')),
              findsOneWidget,
            );
            device.state = ConnState.connected;
            analyzer.frame = _frame;
            for (final status in [
              AnalyzerStatus.running,
              AnalyzerStatus.silent,
            ]) {
              analyzer.status = status;
              await show();
              expect(
                find.byKey(const ValueKey('analyzer-source-hint')),
                findsNothing,
              );

              final plot = find.byKey(const ValueKey('analyzer-spectrum'));
              expect(plot, findsOneWidget);
              expect(tester.getSize(plot).height, greaterThan(0));
              for (final raw in [1, 2, 3, 4, 5, 0, 99, -1]) {
                device.set(Adi2Addr.line, OutIdx.source, raw);
                await show();
                expect(
                  find.byKey(const ValueKey('analyzer-source-hint')),
                  findsNothing,
                );
              }
              device.values.remove(Adi2Addr.line << 8 | OutIdx.source);
              await show();
              expect(
                find.byKey(const ValueKey('analyzer-source-hint')),
                findsNothing,
              );
              device.set(Adi2Addr.line, OutIdx.source, 1);
            }
            device.state = ConnState.offline;
            await show();
            expect(
              find.byKey(const ValueKey('analyzer-source-hint')),
              findsNothing,
            );
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            analyzer.dispose();
            await tester.pump();
            device.dispose();
          }
        },
      );
    }

    for (final mode in [
      'desktop',
      'desktop fullscreen',
      'window',
      'fullscreen',
      'spectrumOnly',
    ]) {
      final desktop =
          mode == 'desktop' || mode == 'desktop fullscreen' || mode == 'window';
      testWidgets(
        'Analyzer has no DAC Phones source hint in $mode ${language.name}',
        (tester) async {
          AppLang.instance.language = language;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1280, 800);
          addTearDown(tester.view.reset);
          final device = _Device()
            ..status = Adi2Status(List.filled(13, 0)..[0] = 1);
          final analyzer = _Analyzer()
            ..status = AnalyzerStatus.running
            ..frame = _frame;
          final plot = find.byKey(const ValueKey('analyzer-spectrum'));
          try {
            // The UI selects Line (USB); the shared loopback measures active Phones.
            device.set(Adi2Addr.line, OutIdx.source, 3);
            device.set(Adi2Addr.ph12, OutIdx.source, 1);
            for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
              device.set(a, OutIdx.loopback, 2);
            }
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
                          deviceController: device,
                          expanded: true,
                          desktopOverview: desktop,
                        ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            if (mode == 'desktop fullscreen') {
              await tester.tap(
                find.byKey(const ValueKey('desktop-analyzer-fullscreen')),
              );
              await tester.pumpAndSettle();
            } else if (mode == 'fullscreen' || mode == 'spectrumOnly') {
              await tester.tap(find.byIcon(Icons.fullscreen));
              await tester.pumpAndSettle();
              if (mode == 'spectrumOnly') {
                await tester.tap(find.byIcon(Icons.hide_source));
                await tester.pumpAndSettle();
              }
            }
            for (final status in [
              AnalyzerStatus.running,
              AnalyzerStatus.silent,
            ]) {
              analyzer.status = status;
              analyzer.notifyListeners();
              await tester.pumpAndSettle();
              expect(
                find.byKey(const ValueKey('analyzer-source-hint')),
                findsNothing,
              );
              expect(plot, findsOneWidget);
              expect(tester.getSize(plot).height, greaterThan(0));
              device.set(Adi2Addr.line, OutIdx.source, 2);
              await tester.pump();
              expect(
                find.byKey(const ValueKey('analyzer-source-hint')),
                findsNothing,
              );
              device.set(Adi2Addr.ph12, OutIdx.source, 3);
              await tester.pump();
              expect(
                find.byKey(const ValueKey('analyzer-source-hint')),
                findsNothing,
              );
              device.set(Adi2Addr.ph12, OutIdx.source, 1);
            }
            // The no-data presentation also stays free of a DAC source hint.
            analyzer
              ..status = AnalyzerStatus.captureFailed
              ..frame = null;
            analyzer.notifyListeners();
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('analyzer-source-hint')),
              findsNothing,
            );
            device.state = ConnState.offline;
            device.notifyListeners();
            await tester.pump();
            expect(
              find.byKey(const ValueKey('analyzer-source-hint')),
              findsNothing,
            );
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            analyzer.dispose();
            await tester.pump();
            device.dispose();
          }
        },
        variant: TargetPlatformVariant.only(
          desktop ? TargetPlatform.macOS : TargetPlatform.android,
        ),
      );
    }
  }

  testWidgets(
    'Analyzer uses the measured Pro EX output, not the selected one',
    (tester) async {
      final device = _Device(variant: Adi2Variant.pro4ex);
      final analyzer = AnalyzerController()
        ..captureChannels = 6
        ..sourcePair = 1
        ..status = AnalyzerStatus.captureFailed;
      try {
        device.set(Adi2Addr.line, OutIdx.source, 4); // Selected Line: USB.
        device.set(Adi2Addr.line, OutIdx.loopback, 0);
        device.set(Adi2Addr.ph34, OutIdx.source, 6); // Measured: ADAT.
        device.set(Adi2Addr.ph34, OutIdx.loopback, 5); // post, record pair 3/4.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: AnalyzerDisplay(
                controller: analyzer,
                deviceController: device,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text(_shortHint('ADAT 3/4')), findsOneWidget);
        analyzer
          ..status = AnalyzerStatus.running
          ..frame = _frame;
        analyzer.notifyListeners();
        await tester.pump();
        expect(find.text(_shortHint('ADAT 3/4')), findsOneWidget);
        device.set(Adi2Addr.ph34, OutIdx.source, 4); // Measured: USB.
        device.set(Adi2Addr.line, OutIdx.source, 1); // Selected: AES.
        await tester.pump();
        expect(
          find.byKey(const ValueKey('analyzer-source-hint')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        analyzer.dispose();
        await tester.pump();
        device.dispose();
      }
    },
  );
}
