import 'support/desktop_typography.dart';

import 'dart:io';
import 'dart:math' as math;

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/meter_value_field.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_pump.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {}
}

class _Controller extends Adi2Controller {
  _Controller(this.deviceVariant)
    : values = offlineDefaults(deviceVariant),
      super(host: _Host()) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
    status = Adi2Status(List.filled(13, 0));
    values[Adi2Addr.device << 8 | 8] = 1;
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  @override
  bool get viaHost => true;
  @override
  bool get embeddedHost => true;
  @override
  bool get hasEss => deviceVariant.isPro4;
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int? confirmedValue(int address, int index) => value(address, index);
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  int? eqValue(int address, int index) => value(address, index);
  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    values[address << 8 | index] = raw;
    notifyListeners();
  }

  @override
  void setEq(int address, int index, int raw) => set(address, index, raw);

  final targets = <int, int>{};
  @override
  int? volumeTarget(int address) => targets[address];
}

class _Analyzer extends AnalyzerController {
  int revision = 1;
  @override
  bool get hasFreshLevels => true;
  @override
  int get levelRevision => revision;
  @override
  Future<void> setHostSource(
    HostClient? host, {
    Object? deviceIdentity,
    bool available = true,
  }) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  void emit() {
    revision++;
    notifyListeners();
  }
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  Finder key(String name) => find.byKey(ValueKey(name));
  late Directory directory;

  setUpAll(() async {
    for (final family in ['Archivo', 'ArchivoNarrow']) {
      await (FontLoader(
        family,
      )..addFont(rootBundle.load('assets/fonts/$family.ttf'))).load();
    }
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round_41_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await directory.delete(recursive: true);
  });

  Future<_Controller> show(
    WidgetTester tester,
    Adi2Variant variant,
    Size size,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final c = _Controller(variant);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        // Use the production host shell at both window sizes. The desktop
        // canvas stays 1440x900; only its uniform outer scale changes.
        builder: (context, child) =>
            DesktopCompactScale(preferDesktop: true, child: child!),
        home: Scaffold(
          body: HomePage(
            ctrl: c,
            np: NowPlaying(hostOnly: true),
            updatesReady: false,
          ),
        ),
      ),
    );
    await pumpDesktopIo(tester);
    return c;
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    for (final size in [const Size(1440, 900), const Size(640, 560)]) {
      testWidgets(
        'Round 41 ${variant.name}: larger stable input numbers at $size',
        (tester) async {
          final c = _Controller(variant)
            ..status = Adi2Status(List.filled(13, 0)..[9] = 2);
          for (final output in outputsFor(variant)) {
            c.values[output.address << 8 | OutIdx.loopback] = 0;
          }
          final analyzer = _Analyzer()
            ..hasCaptureLayout = true
            ..status = AnalyzerStatus.running
            ..frame = const AnalyzerFrame(
              sampleRate: 48000,
              spectrum: [],
              peak: [-100, -100],
              rms: [-100, -100],
              clipped: [false, false],
            );
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox());
            await tester.pump();
            analyzer.dispose();
            c.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              builder: (context, child) =>
                  DesktopCompactScale(preferDesktop: true, child: child!),
              home: Scaffold(
                body: InputPage(
                  ctrl: c,
                  desktop: true,
                  desktopAnalyzer: analyzer,
                ),
              ),
            ),
          );
          await pumpDesktopIo(tester);
          analyzer.emit();
          await tester.pumpAndSettle();
          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            await tester.pumpAndSettle();
            final canvasScale = tester
                .renderObject<RenderBox>(key('desktop-input-levels'))
                .getTransformTo(null)
                .entry(0, 0)
                .abs();
            final names = [
              'desktop-input-meter',
              for (var ch = 0; ch < 2; ch++) ...[
                'desktop-input-peak-value-$ch',
                'desktop-input-rms-value-$ch',
              ],
            ];
            final baseline = {
              for (final name in names) name: tester.getRect(key(name)),
            };
            for (final state in [
              (-100.0, false),
              (-6.5, false),
              (0.0, false),
              (0.0, true),
              (double.negativeInfinity, false),
            ]) {
              analyzer.frame = AnalyzerFrame(
                sampleRate: 48000,
                spectrum: [],
                peak: [state.$1, state.$1],
                rms: [state.$1, state.$1],
                clipped: [state.$2, state.$2],
              );
              analyzer.emit();
              await tester.pump();
              for (final name in names) {
                expect(tester.getRect(key(name)), baseline[name]);
              }
              for (final kind in ['peak', 'rms']) {
                for (var ch = 0; ch < 2; ch++) {
                  final value = key('desktop-input-$kind-value-$ch');
                  final text = tester.widget<Text>(value);
                  expect(
                    text.style!.fontSize,
                    desktopFontSize(kind == 'peak' ? 17 : 14),
                  );
                  expect(
                    text.style!.fontFeatures,
                    contains(const FontFeature.tabularFigures()),
                  );
                  final field = tester.widget<MeterValueField>(
                    find
                        .ancestor(
                          of: value,
                          matching: find.byType(MeterValueField),
                        )
                        .first,
                  );
                  final column = find
                      .ancestor(of: value, matching: find.byType(Column))
                      .first;
                  final scaler = MediaQuery.textScalerOf(tester.element(value));
                  final before = _fittedFont(
                    dts(kind == 'peak' ? 15 : 12),
                    field.samples,
                    scaler,
                    Size(tester.getSize(column).width, double.infinity),
                  );
                  final painted =
                      scaler.scale(text.style!.fontSize!) *
                      tester
                          .renderObject<RenderBox>(value)
                          .getTransformTo(null)
                          .entry(0, 0)
                          .abs() /
                      canvasScale;
                  expect(painted, greaterThanOrEqualTo(before + 1.4));
                  final paragraph = tester.renderObject<RenderParagraph>(value);
                  expect(paragraph.didExceedMaxLines, isFalse);
                  final rect = tester.getRect(value);
                  final bounds = tester.getRect(key('desktop-input-levels'));
                  expect(bounds.inflate(.01).contains(rect.topLeft), isTrue);
                  expect(
                    bounds.inflate(.01).contains(rect.bottomRight),
                    isTrue,
                  );
                }
              }
              expect(tester.takeException(), isNull);
            }
          }
        },
        variant: desktop,
      );
    }
  }

  // Local canvas baselines derived from c40c15e: options had an imposed
  // 150/176 px minimum, setups 114 px and a 10 px gap. The 820 px overview
  // canvas then left 512/486 px for EQ and 466/440 px for the channels.
  for (final variant in Adi2Variant.values) {
    for (final size in [const Size(1440, 900), const Size(640, 560)]) {
      testWidgets('Round 41 ${variant.name}: overview heights at $size', (
        tester,
      ) async {
        final c = await show(tester, variant, size);
        final capture = tester
            .widget<AnalyzerPanel>(find.byType(AnalyzerPanel))
            .controller!;
        capture.status = AnalyzerStatus.running;
        capture.frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [-10, -20],
          rms: [-20, -30],
          clipped: [false, false],
        );
        capture.notifyListeners();
        await tester.pumpAndSettle();
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          await tester.pumpAndSettle();
          final a = c.selectedOutput!;
          final options = key('desktop-options-panel-$a');
          final oldOptionsHeight = variant.isDac ? 150.0 : 176.0;
          expect(tester.getSize(options).height, lessThan(oldOptionsHeight));
          expect(
            tester.getSize(key('desktop-channel-$a')).height,
            greaterThan(variant.isDac ? 466.0 : 440.0),
          );
          expect(
            tester.getSize(key('desktop-eq-panel')).height,
            greaterThan(variant.isDac ? 512.0 : 486.0),
          );
          final analyzer = key('desktop-analyzer-card');
          expect(
            tester.getSize(analyzer).height,
            lessThan(oldOptionsHeight + 10 + 114),
          );
          final left = tester.getRect(key('desktop-overview-lower-left'));
          expect(tester.getRect(analyzer).top, closeTo(left.top, .01));
          expect(tester.getRect(analyzer).bottom, closeTo(left.bottom, .01));
          // The card ends at its content, including when another output is
          // selected. Round 43 gives it 7 px padding plus the 1 px border;
          // no min-height spacer may remain below Crossfeed.
          for (final output in outputsFor(variant)) {
            await tester.tap(key('desktop-channel-${output.address}'));
            await tester.pumpAndSettle();
            final panel = key('desktop-options-panel-${output.address}');
            final content = key('desktop-options-${output.address}');
            final scale = tester
                .renderObject<RenderBox>(panel)
                .getTransformTo(null)
                .entry(1, 1)
                .abs();
            expect(
              tester.getRect(panel).bottom - tester.getRect(content).bottom,
              closeTo(8 * scale, .01),
            );
            final crossfeed = key('desktop-crossfeed-${output.address}');
            if (crossfeed.evaluate().isNotEmpty) {
              expect(
                tester.getRect(panel).bottom - tester.getRect(crossfeed).bottom,
                lessThanOrEqualTo(8 * scale + .01),
              );
            }
          }
          for (final name in [
            'desktop-output-strips',
            'desktop-eq-panel',
            'desktop-overview-lower-left',
            'desktop-analyzer-card',
          ]) {
            final rect = tester.getRect(key(name));
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.top, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(size.width + .01));
            expect(rect.bottom, lessThanOrEqualTo(size.height + .01));
          }
          expect(tester.takeException(), isNull);
        }
      }, variant: desktop);

      testWidgets('Round 41 ${variant.name}: common dBu font at $size', (
        tester,
      ) async {
        final c = await show(tester, variant, size);
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          Rect? reserved;
          Size? localReservation;
          final positions = <int, Rect>{};
          for (final dual in variant.isDac ? [true] : [true, false]) {
            c.values[Adi2Addr.device << 8 | 8] = dual ? 1 : 0;
            for (final raw in [-1145, -65, 0, 60]) {
              for (final output in outputsFor(variant)) {
                c.values[output.address << 8 | OutIdx.volume] = raw;
              }
              c.notifyListeners();
              await tester.pumpAndSettle();
              double? commonScale;
              for (final output in outputsFor(variant)) {
                final a = output.address;
                final value = key('desktop-dbu-$a');
                final header = key('desktop-channel-header-$a');
                final text = tester.widget<Text>(value);
                // Round 43 restores a smaller readout beside the name.
                expect(text.style!.fontSize, desktopFontSize(11));
                expect(
                  text.style!.fontFeatures,
                  contains(const FontFeature.tabularFigures()),
                );
                final scale = tester
                    .renderObject<RenderBox>(value)
                    .getTransformTo(null)
                    .entry(0, 0)
                    .abs();
                commonScale ??= scale;
                expect(scale, closeTo(commonScale, .0001));
                expect(
                  find.descendant(of: header, matching: find.byType(FittedBox)),
                  findsNothing,
                );
                expectDesktopTextFits(
                  tester,
                  value,
                  allowWrap: !variant.isDac && a == Adi2Addr.ph12 && !dual,
                );
                final bounds = tester.getRect(header);
                final rect = tester.getRect(value);
                expect(rect.right, closeTo(bounds.right, .01));
                expect(bounds.inflate(.01).contains(rect.topLeft), isTrue);
                expect(bounds.inflate(.01).contains(rect.bottomRight), isTrue);
                reserved ??= rect;
                localReservation ??= tester.getSize(value);
                expect(tester.getSize(value), localReservation);
                // Global subtraction at different channel origins can differ
                // by floating-point roundoff. Local reservations stay exact.
                expect(rect.width, closeTo(reserved.width, 1e-9));
                expect(rect.height, closeTo(reserved.height, 1e-9));
                expect(rect, positions.putIfAbsent(a, () => rect));
              }
              expect(tester.takeException(), isNull);
            }
          }
        }
      }, variant: desktop);

      testWidgets('Round 41 ${variant.name}: larger output numbers at $size', (
        tester,
      ) async {
        await show(tester, variant, size);
        for (final page in ['overview', 'outputs']) {
          await tester.tap(key('desktop-nav-$page'));
          await pumpDesktopIo(tester);
          final spacious = page == 'outputs';
          for (final output in outputsFor(variant)) {
            final a = output.address;
            final canvasScale = tester
                .renderObject<RenderBox>(key('desktop-channel-$a'))
                .getTransformTo(null)
                .entry(0, 0)
                .abs();
            for (final kind in ['value', 'rms']) {
              for (var ch = 0; ch < 2; ch++) {
                final value = key('desktop-meter-$kind-$a-$ch');
                final text = tester.widget<Text>(value);
                expect(
                  text.style!.fontSize,
                  desktopFontSize(spacious ? 16 : 14),
                );
                expect(
                  text.style!.fontFeatures,
                  contains(const FontFeature.tabularFigures()),
                );
                final field = tester.widget<MeterValueField>(
                  find
                      .ancestor(
                        of: value,
                        matching: find.byType(MeterValueField),
                      )
                      .first,
                );
                final scaler = MediaQuery.textScalerOf(tester.element(value));
                final before = _fittedFont(
                  dts(spacious ? 13 : 12, height: 1, spacing: -.3),
                  field.samples,
                  scaler,
                  Size((spacious ? 64 : 52) / 2 - 3, 12),
                );
                final painted =
                    scaler.scale(text.style!.fontSize!) *
                    tester
                        .renderObject<RenderBox>(value)
                        .getTransformTo(null)
                        .entry(0, 0)
                        .abs() /
                    canvasScale;
                // Check painted size, not only the requested font: FittedBox
                // must not cancel the increase at the narrowest strip width.
                expect(painted, greaterThanOrEqualTo(before + 1.4));
                final paragraph = tester.renderObject<RenderParagraph>(value);
                expect(paragraph.didExceedMaxLines, isFalse);
                final footer = tester.getRect(key('desktop-meter-values-$a'));
                final rect = tester.getRect(value);
                expect(footer.inflate(.01).contains(rect.topLeft), isTrue);
                expect(footer.inflate(.01).contains(rect.bottomRight), isTrue);
              }
            }
          }
          expect(tester.takeException(), isNull);
        }
      }, variant: desktop);
    }
  }
}

// Model the pre-Round-41 readout with real font metrics and the old available
// area, including rounding performed by MeterValueField before FittedBox.
double _fittedFont(
  TextStyle style,
  List<String> samples,
  TextScaler scaler,
  Size available,
) {
  final painter = TextPainter(
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  );
  var width = 0.0, height = 0.0;
  for (final sample in samples) {
    painter.text = TextSpan(text: sample, style: style);
    painter.layout();
    width = math.max(width, painter.width.ceilToDouble());
    height = math.max(height, painter.height.ceilToDouble());
  }
  painter.dispose();
  return scaler.scale(style.fontSize!) *
      math.min(1, math.min(available.width / width, available.height / height));
}
