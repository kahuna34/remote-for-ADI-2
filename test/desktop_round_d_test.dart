import 'dart:io';
import 'dart:ui' as ui;

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

  @override
  String presetName(int n) => n.isEven ? 'DT770Pro' : 'EQ Pres8';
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
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round_d_');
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

  Future<void> show(WidgetTester tester, Widget child) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: RepaintBoundary(
            key: const ValueKey('round-d-render'),
            child: child,
          ),
        ),
      ),
    );
    await pumpDesktopIo(tester);
  }

  void expectTextFits(WidgetTester tester, Finder label, {Finder? within}) {
    final paragraph = tester.renderObject<RenderParagraph>(label);
    final text = tester.widget<Text>(label);
    expect(paragraph.didExceedMaxLines, isFalse, reason: text.data);
    expect(
      paragraph.getMaxIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(paragraph.size.width + .01),
      reason: '${text.data}: full text must fit before ellipsis',
    );
    if (within != null) {
      final rect = tester.getRect(label);
      final bounds = tester.getRect(within).inflate(.01);
      expect(bounds.contains(rect.topLeft), isTrue, reason: text.data);
      expect(bounds.contains(rect.bottomRight), isTrue, reason: text.data);
      // A FittedBox must not hide a cramped band head by shrinking the font.
      // Measure relative to its panel so the shared overview canvas scaling
      // is not mistaken for label shrinking.
      final localRect = MatrixUtils.transformRect(
        paragraph.getTransformTo(tester.renderObject(within)),
        Offset.zero & paragraph.size,
      );
      expect(localRect.width / paragraph.size.width, greaterThanOrEqualTo(.98));
    }
  }

  for (final variant in Adi2Variant.values) {
    testWidgets('Round D ${variant.name}: overview geometry with real fonts', (
      tester,
    ) async {
      final c = _Controller(variant);
      final np = NowPlaying(hostOnly: true);
      await show(tester, HomePage(ctrl: c, np: np, updatesReady: false));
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
        final a = outputsFor(variant).first.address;
        // Round 38: measured with this fixture, real fonts, both languages,
        // 1440x900 and a running analyzer on d9e6030 (before Round 34).
        // Outer channel/EQ space and usable track length must not shrink.
        final channelBaseline = variant.isDac ? 466.0 : 440.0;
        final eqBaseline = variant.isDac ? 512.0 : 486.0;
        expect(
          tester.getSize(key('desktop-channel-$a')).height,
          greaterThanOrEqualTo(channelBaseline - .01),
        );
        expect(
          tester.getSize(key('desktop-channel-$a')).width,
          // Round 62 removes the connected-host footer, restoring the canvas
          // dimensions measured before Round 61.
          closeTo(200.98613535352072, .01),
        );
        expect(
          tester.getSize(key('desktop-eq-panel')).height,
          greaterThanOrEqualTo(eqBaseline - .01),
        );
        expect(
          tester.getSize(key('desktop-eq-panel')).width,
          closeTo(660.9436747227916, .01),
        );
        // RotatedBox exposes the slider's track length as its local width.
        expect(
          tester.getSize(key('desktop-volume-slider-$a')).width,
          greaterThanOrEqualTo((variant.isDac ? 198.0 : 172.0) - .01),
        );
        expect(
          tester.getSize(key('desktop-meter-$a')).height,
          greaterThanOrEqualTo((variant.isDac ? 170.0 : 144.0) - .01),
        );

        final analyzer = tester.getRect(key('desktop-analyzer-card'));
        final spectrum = tester.getRect(key('desktop-analyzer-spectrum'));
        debugPrint(
          'ROUND_D ${variant.name}/${language.name}: channel=${tester.getSize(key('desktop-channel-$a')).width} tone=${tester.getSize(find.byKey(ValueKey(('desktop-tone', a, 6)))).width} meter=${tester.getSize(key('desktop-meter-$a')).width} eq=${tester.getSize(key('desktop-eq-panel')).width} analyzer=${analyzer.height} spectrum=${spectrum.height} plot=${tester.getSize(key('analyzer-plot')).height}',
        );
        // Round 41 deliberately returns the empty options space to channels
        // and EQ. Keep the spectrum usable; the old 211/178 px minima encoded
        // the superseded allocation. Exact baseline comparisons live in the
        // Round 41 geometry test.
        expect(spectrum.height, greaterThanOrEqualTo(130));
        expect(
          tester.getSize(key('analyzer-plot')).height,
          greaterThanOrEqualTo(100),
        );
        final left = tester.getRect(key('desktop-overview-lower-left'));
        expect(analyzer.top, closeTo(left.top, .01));
        expect(analyzer.bottom, closeTo(left.bottom, .01));
        expect(key('desktop-filter-bank'), findsNothing);
        expect(
          find.descendant(
            of: key('desktop-overview-lower-right'),
            matching: find.byType(OutlinedButton),
          ),
          findsNothing,
        );
        for (final output in outputsFor(variant)) {
          expectTextFits(
            tester,
            find.descendant(
              of: key('desktop-channel-${output.address}'),
              matching: find.text(output.name),
            ),
          );
          await tester.tap(
            find.descendant(
              of: key('desktop-channel-${output.address}'),
              matching: find.text(output.name),
            ),
          );
          await tester.pumpAndSettle();
          expect(c.selectedOutput, output.address);
          // Give the analyzer its longest real output names as well.
          for (final other in outputsFor(variant)) {
            c.values[other.address << 8 | OutIdx.loopback] =
                other.address == output.address ? 2 : 0;
          }
          c.notifyListeners();
          await tester.pumpAndSettle();
          for (final name in [
            'desktop-eq-title',
            'desktop-eq-output-title',
            'desktop-eq-subtitle',
            'desktop-analyzer-title',
          ]) {
            expectTextFits(tester, key(name));
          }
          for (var band = 0; band < 7; band++) {
            expectTextFits(
              tester,
              key('desktop-eq-band-title-$band'),
              within: key(
                'desktop-eq-band-${band < 5
                    ? band + 1
                    : band == 5
                    ? 'Bass'
                    : 'Treble'}',
              ),
            );
          }
          for (var slot = 1; slot <= 10; slot++) {
            final name = key('desktop-preset-name-$slot');
            expect(
              tester.widget<Text>(name).data!.length,
              greaterThanOrEqualTo(8),
            );
            expectTextFits(tester, name, within: key('desktop-preset-$slot'));
          }
          final options = key('desktop-options-${output.address}');
          final filters = key('desktop-filters-${output.address}');
          expect(
            find.descendant(of: options, matching: filters),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: options,
              matching: find.text(tr('Klang & Optionen')),
            ),
            findsOneWidget,
          );
          final row = tester.getRect(filters);
          final outputName = tester.getRect(
            find.descendant(
              of: options,
              matching: key('desktop-options-title-${output.address}'),
            ),
          );
          expect(row.left, greaterThan(outputName.right));
          expect(row.top, lessThan(outputName.bottom));
          for (final other in outputsFor(variant)) {
            if (other.address != output.address) {
              expect(key('desktop-filters-${other.address}'), findsNothing);
            }
          }
          final def = outputParams(
            variant,
            phones: output.phones,
            ess: c.hasEss,
            ph34: output.address == Adi2Addr.ph34,
          ).firstWhere((d) => d.index == OutIdx.daFilter);
          double? width;
          var count = 0;
          for (var n = def.min; n <= def.max; n++) {
            if (c.isParamValueDisabled(
              c.outputDaFilterFollowsLine(output.address)
                  ? Adi2Addr.line
                  : output.address,
              def.index,
              n,
            )) {
              continue;
            }
            final button = key('desktop-filter-${output.address}-$n');
            final bounds = tester.getRect(button);
            width ??= bounds.width;
            count++;
            expect(bounds.width, closeTo(width, .01));
            // Keep the 32 px control minimum in canvas coordinates, just like
            // the channel/EQ sizes above; the shared footer changes its scale.
            expect(tester.getSize(button).height, greaterThanOrEqualTo(31.8));
            expect(bounds.left, greaterThanOrEqualTo(row.left - .01));
            expect(bounds.right, lessThanOrEqualTo(row.right + .01));
            final label = find.descendant(
              of: button,
              matching: find.byType(Text),
            );
            expect(
              tester.widget<Text>(label).data,
              def.format(n).replaceAll(' ', '\n'),
            );
            expect(
              tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
              isFalse,
            );
            // Round 51: shared Phones filters remain visible but disabled.
            if (c.outputDaFilterFollowsLine(output.address)) {
              expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
              final before = c.writes.length;
              await tester.tap(button);
              await tester.pumpAndSettle();
              expect(c.writes.length, before);
            } else {
              await tester.tap(button);
              await tester.pumpAndSettle();
              expect(c.writes.last, (output.address, OutIdx.daFilter, n));
            }
          }
          if (variant.isPro4) expect(count, 7);
        }
        // Manual, modified temporary and named device presets all fit.
        for (final preset in [1, 2]) {
          c.values[(c.selectedOutput! + 1) << 8 | EqIdx2.presetSelect] = preset;
          c.notifyListeners();
          await tester.pumpAndSettle();
          expectTextFits(tester, key('desktop-eq-subtitle'));
        }
        c.values[(c.selectedOutput! + 1) << 8 | EqIdx2.presetSelect] = 0;
        c.notifyListeners();
        await tester.pumpAndSettle();
        if (Platform.environment['ROUND_D_RENDER'] == '1' &&
            language == AppLanguage.de &&
            (variant == Adi2Variant.dac || variant == Adi2Variant.pro4ex)) {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            key('round-d-render'),
          );
          await tester.runAsync(() async {
            final picture = await boundary.toImage();
            final bytes = await picture.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File(
              'build/screenshots/desktop_runde_d_${variant.name}_overview.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            picture.dispose();
          });
        }
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      np.dispose();
    }, variant: desktop);
  }
}
