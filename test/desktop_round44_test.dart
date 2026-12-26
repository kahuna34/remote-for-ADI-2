import 'dart:io';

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
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/ui/desktop/desktop_loopback_flow.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_pump.dart';
import 'support/desktop_typography.dart';

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/device/loopback_routing.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/loopback_section.dart';
import 'package:adi2_remote/ui/desktop/desktop_meter.dart';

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
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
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
}

class _Analyzer extends AnalyzerController {
  int revision = 1;
  final frames = <int, AnalyzerFrame>{};
  @override
  bool get hasFreshLevels => true;
  @override
  int get levelRevision => revision;
  @override
  AnalyzerFrame? pairFrame(int pair) => frames[pair];
  @override
  Future<void> setHostSource(
    HostClient? host, {
    Object? deviceIdentity,
    bool available = true,
  }) async {}
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
  void emit() {
    revision++;
    notifyListeners();
  }
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  Finder key(String name) => find.byKey(ValueKey(name));
  late Directory directory;

  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round_44_');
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
    final np = NowPlaying(hostOnly: true);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      np.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        builder: (context, child) =>
            DesktopCompactScale(preferDesktop: true, child: child!),
        home: Scaffold(
          body: HomePage(ctrl: c, np: np, updatesReady: false),
        ),
      ),
    );
    await pumpDesktopIo(tester);
    return c;
  }

  for (final variant in Adi2Variant.values) {
    for (final size in [const Size(1440, 900), const Size(640, 560)]) {
      testWidgets(
        'Round 44 ${variant.name}: no Phones loopback in host views at $size',
        (tester) async {
          final c = await show(tester, variant, size);
          if (variant.hasInput) {
            // Simulate an old client/device cache that still contains this value.
            c.values[Adi2Addr.ph12 << 8 | OutIdx.loopback] = 9;
          }
          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            for (final dual in variant.isDac ? [true] : [false, true]) {
              c.values[Adi2Addr.device << 8 | 8] = dual ? 1 : 0;
              c.notifyListeners();
              for (final page in ['overview', 'outputs']) {
                await tester.tap(key('desktop-nav-$page'));
                await pumpDesktopIo(tester);
                if (variant.hasInput) {
                  expect(
                    key('desktop-loopback-choice-${Adi2Addr.ph12}'),
                    findsNothing,
                  );
                  final label = key('desktop-loopback-route-${Adi2Addr.ph12}');
                  expect(tester.widget<Text>(label).data, isEmpty);
                }
                await tester.tap(key('desktop-channel-${Adi2Addr.line}'));
                await tester.pumpAndSettle();
                await tester.tap(
                  key('desktop-choice-${Adi2Addr.line}-${OutIdx.source}'),
                );
                await tester.pumpAndSettle();
                expect(find.byType(DesktopLoopbackFlow), findsOneWidget);
                expect(
                  key('desktop-loopback-output-${Adi2Addr.ph12}'),
                  findsNothing,
                );
                expect(
                  key('desktop-loopback-output-${Adi2Addr.line}'),
                  findsOneWidget,
                );
                final popup = tester.getRect(key('desktop-popup'));
                expect(popup.left, greaterThanOrEqualTo(0));
                expect(popup.top, greaterThanOrEqualTo(0));
                expect(popup.right, lessThanOrEqualTo(size.width));
                expect(popup.bottom, lessThanOrEqualTo(size.height));
                Navigator.of(tester.element(key('desktop-popup'))).pop();
                await tester.pumpAndSettle();
                expect(tester.takeException(), isNull);
              }
              await tester.tap(key('desktop-nav-device'));
              await pumpDesktopIo(tester);
              expect(
                key('desktop-loopback-output-${Adi2Addr.ph12}'),
                findsNothing,
              );
              expect(
                key('desktop-loopback-output-${Adi2Addr.line}'),
                findsOneWidget,
              );
              if (variant.hasInput) {
                expect(
                  key('desktop-loopback-output-${Adi2Addr.ph34}'),
                  findsOneWidget,
                );
              }
              expect(tester.takeException(), isNull);
            }
          }
          expect(c.writes, isEmpty);
        },
        variant: desktop,
      );
    }
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    testWidgets(
      'Round 44 ${variant.name}: shared App lists reject stale Phones loopback',
      (tester) async {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        c.values[Adi2Addr.ph12 << 8 | OutIdx.loopback] = 9;
        expect(loopbackOutputs(c), [Adi2Addr.line, Adi2Addr.ph34]);
        await AppSettings.instance.setAnalyzerRouting(
          output: Adi2Addr.ph12,
          tap: 2,
        );
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          for (final desktop in [false, true]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: Column(
                      children: [
                        LoopbackSection(ctrl: c, desktop: desktop),
                        AnalyzerLoopbackControls(ctrl: c),
                      ],
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(key('loopback-${Adi2Addr.ph12}'), findsNothing);
            expect(
              key('desktop-loopback-output-${Adi2Addr.ph12}'),
              findsNothing,
            );
            final selector = tester.widget<AnalyzerChoices<int>>(
              key('analyzer-loopback-output'),
            );
            expect(selector.values, [0, Adi2Addr.line, Adi2Addr.ph34]);
            expect(selector.value, Adi2Addr.line);
            expect(tester.takeException(), isNull);
          }
        }
        expect(c.writes, isEmpty);
        await tester.pumpWidget(const SizedBox());
      },
    );

    for (final channels in [2, 6]) {
      testWidgets(
        'Round 44 ${variant.name}/$channels: Phones peak and RMS use Line with own gain',
        (tester) async {
          final c = _Controller(variant);
          final analyzer = _Analyzer()..captureChannels = channels;
          final pair = channels == 2 ? 0 : 1;
          analyzer.frames[pair] = const AnalyzerFrame(
            sampleRate: 48000,
            spectrum: [],
            peak: [-12, -18],
            rms: [-20, -26],
            clipped: [false, false],
          );
          // If a stale Phones route were used, these different samples would leak in.
          analyzer.frames[2] = const AnalyzerFrame(
            sampleRate: 48000,
            spectrum: [],
            peak: [-1, -2],
            rms: [-3, -4],
            clipped: [false, false],
          );
          c.values[Adi2Addr.ph12 << 8 | OutIdx.loopback] = 8;
          c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
          c.values[Adi2Addr.ph12 << 8 | OutIdx.volume] = -300;
          c.values[Adi2Addr.ph12 << 8 | OutIdx.mute] = 0;
          c.values[Adi2Addr.ph12 << 8 | OutIdx.dim] = 0;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1440, 900);
          addTearDown(tester.view.reset);
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox());
            c.dispose();
            analyzer.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: OutputsPage(ctrl: c, desktopAnalyzer: analyzer),
              ),
            ),
          );
          await pumpDesktopIo(tester);
          for (final tap in [2, 3]) {
            c.values[Adi2Addr.line << 8 | OutIdx.loopback] = pair * 3 + tap;
            c.notifyListeners();
            await tester.pump();
            analyzer.emit(); // Fresh frame after the routing barrier.
            await tester.pumpAndSettle();
            DesktopMeterPainter painter() =>
                tester
                        .widget<CustomPaint>(
                          key('desktop-meter-${Adi2Addr.ph12}'),
                        )
                        .painter!
                    as DesktopMeterPainter;
            final correction = tap == 3 ? 6 : 0;
            // Round 49: derived Phones meters use the same alpha as Line.
            for (final output in [Adi2Addr.line, Adi2Addr.ph12]) {
              expect(
                tester
                    .widget<Opacity>(key('desktop-meter-opacity-$output'))
                    .opacity,
                1,
              );
            }
            expect(painter().pair, pair);
            expect(painter().outputLevels, [
              -42 + correction,
              -48 + correction,
            ]);
            expect(painter().outputRms, [-50 + correction, -56 + correction]);
            for (final lineVolume in [-100, -700]) {
              c.values[Adi2Addr.line << 8 | OutIdx.volume] = lineVolume;
              c.values[Adi2Addr.line << 8 | OutIdx.dim] = 1;
              c.values[Adi2Addr.line << 8 | OutIdx.mute] = 1;
              c.notifyListeners();
              await tester.pumpAndSettle();
              expect(painter().outputLevels, [
                -42 + correction,
                -48 + correction,
              ]);
            }
            c.values[Adi2Addr.ph12 << 8 | OutIdx.dim] = 1;
            c.notifyListeners();
            await tester.pumpAndSettle();
            expect(painter().outputLevels, [
              -62 + correction,
              -68 + correction,
            ]);
            c.values[Adi2Addr.ph12 << 8 | OutIdx.volume] = -400;
            c.notifyListeners();
            await tester.pumpAndSettle();
            expect(painter().outputLevels, [
              -72 + correction,
              -78 + correction,
            ]);
            c.values[Adi2Addr.ph12 << 8 | OutIdx.mute] = 1;
            c.notifyListeners();
            await tester.pumpAndSettle();
            expect(painter().outputLevels, isNull);
            expect(painter().outputRms, isNull);
            c.values[Adi2Addr.ph12 << 8 | OutIdx.mute] = 0;
            c.values[Adi2Addr.ph12 << 8 | OutIdx.volume] = -300;
            c.values[Adi2Addr.ph12 << 8 | OutIdx.dim] = 0;
            expect(tester.takeException(), isNull);
          }
          expect(c.writes, isEmpty);
        },
        variant: desktop,
      );
    }
  }
}
