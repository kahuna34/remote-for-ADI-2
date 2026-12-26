import 'dart:io';
import 'dart:ui' as ui;

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/backup.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/desktop/desktop_eq_window.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/eq_page.dart';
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
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
    values[Adi2Addr.device << 8 | 8] = 1;
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  // Model a completed device read; an unrelated reload-error snackbar
  // would otherwise cover the Q controls during the geometry test.
  @override
  List<EqPresetData> get eqPresets => [
    for (var slot = 0; slot < 20; slot++)
      EqPresetData(number: slot, name: '', empty: true, dual: false),
  ];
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
  final owners = <Object>{};
  int revision = 0;
  @override
  int get levelRevision => revision;
  @override
  bool get hasFreshLevels => owners.isNotEmpty;
  @override
  Future<void> setHostSource(
    HostClient? host, {
    Object? deviceIdentity,
    bool available = true,
  }) async {}
  @override
  Future<void> setActiveFor(Object owner, bool active) async {
    active ? owners.add(owner) : owners.remove(owner);
  }

  void emit() {
    revision++;
    frame = const AnalyzerFrame(
      sampleRate: 48000,
      spectrum: [],
      peak: [-10, -20],
      rms: [-20, -30],
      clipped: [false, false],
    );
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
    directory = await Directory.systemTemp.createTemp('desktop_round_c_');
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
            key: const ValueKey('round-c-render'),
            child: child,
          ),
        ),
      ),
    );
    await pumpDesktopIo(tester);
  }

  for (final variant in Adi2Variant.values) {
    testWidgets('Round C ${variant.name}: real-font channel and filter geometry', (
      tester,
    ) async {
      final c = _Controller(variant);
      c.values[Adi2Addr.line << 8 | OutIdx.volume] = -700;
      final np = NowPlaying(hostOnly: true);
      final analyzer = _Analyzer();
      await show(tester, HomePage(ctrl: c, np: np, updatesReady: false));
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        await tester.pumpAndSettle();
        for (final page in ['overview', 'outputs']) {
          await tester.tap(key('desktop-nav-$page'));
          await pumpDesktopIo(tester);
          final a = Adi2Addr.line;
          for (final output in outputsFor(variant)) {
            final slider = key('desktop-volume-slider-${output.address}');
            final box = tester.renderObject<RenderBox>(slider);
            final theme = SliderTheme.of(tester.element(slider));
            final track = theme.trackShape!.getPreferredRect(
              parentBox: box,
              sliderTheme: theme,
            );
            final rect = MatrixUtils.transformRect(
              box.getTransformTo(null),
              track,
            );
            expect(rect.height, greaterThanOrEqualTo(130));
            for (final tone in ['Bass', 'Treble']) {
              final label = find.descendant(
                of: key('desktop-$tone-${output.address}-settings'),
                matching: find.byType(Text),
              );
              final text = tester.widget<Text>(label);
              final paragraph = tester.renderObject<RenderParagraph>(label);
              expect(text.overflow, isNot(TextOverflow.ellipsis));
              expect(paragraph.didExceedMaxLines, isFalse);
              final painter = TextPainter(
                text: TextSpan(text: text.data, style: text.style),
                textDirection: TextDirection.ltr,
                textScaler: MediaQuery.textScalerOf(tester.element(label)),
              )..layout();
              expect(
                painter.width,
                lessThanOrEqualTo(paragraph.size.width + .01),
              );
            }
            final values = key('desktop-meter-values-${output.address}');
            expect(
              find.descendant(of: values, matching: find.text('dBFS')),
              findsOneWidget,
            );
            final meter = tester.getRect(
              key('desktop-meter-${output.address}'),
            );
            for (var i = 0; i < 2; i++) {
              final value = key('desktop-meter-value-${output.address}-$i');
              expect(
                tester.getCenter(value).dx,
                closeTo(meter.left + meter.width * (i + .5) / 2, .01),
              );
            }
          }
          final tone = tester
              .getSize(find.byKey(ValueKey(('desktop-tone', a, 6))))
              .width;
          final channel = tester.getSize(key('desktop-channel-$a')).width;
          final meter = tester.getSize(key('desktop-meter-$a')).width;
          debugPrint(
            'ROUND_C ${variant.name}/${language.name}/$page: channel=$channel tone=$tone meter=$meter bar=12',
          );
          final dbu = key('desktop-dbu-$a');
          final text = tester.widget<Text>(dbu);
          expect(text.overflow, isNot(TextOverflow.ellipsis));
          expect(
            tester.renderObject<RenderParagraph>(dbu).didExceedMaxLines,
            isFalse,
          );
          if (variant.isDac) {
            expect(text.data, contains('RCA'));
            expect(text.data, contains('\nXLR'));
            expect(text.maxLines, 2);
          }
          // Overview follows the selected output; Outputs retains every Pro row.
          final filters = variant.isDac || page == 'overview'
              ? [outputsFor(variant).first]
              : outputsFor(variant);
          for (final output in filters) {
            final def = outputParams(
              variant,
              phones: output.phones,
              ess: c.hasEss,
              ph34: output.address == Adi2Addr.ph34,
            ).firstWhere((d) => d.index == OutIdx.daFilter);
            double? width;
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
              expect(button, findsOneWidget);
              final size = tester.getSize(button);
              width ??= size.width;
              expect(size.width, closeTo(width, .01));
              expect(
                size.height,
                greaterThanOrEqualTo(page == 'outputs' ? 40 : 32),
              );
              final label = tester.widget<Text>(
                find.descendant(of: button, matching: find.byType(Text)),
              );
              expect(label.data, def.format(n).replaceAll(' ', '\n'));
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
          }
          expect(tester.takeException(), isNull);
          if (Platform.environment['ROUND_C_RENDER'] == '1' &&
              language == AppLanguage.de &&
              (variant == Adi2Variant.dac || variant == Adi2Variant.pro4ex)) {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              key('round-c-render'),
            );
            await tester.runAsync(() async {
              final picture = await boundary.toImage();
              final bytes = await picture.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File(
                'build/screenshots/desktop_runde_c_${variant.name}_$page.png',
              ).writeAsBytes(bytes!.buffer.asUint8List());
              picture.dispose();
            });
          }
        }
      }
      await tester.pumpWidget(const SizedBox());
      analyzer.dispose();
      c.dispose();
      np.dispose();
    }, variant: desktop);
  }

  testWidgets(
    'Output meters keep capture beyond five seconds and release their owner',
    (tester) async {
      final c = _Controller(Adi2Variant.pro4se);
      final analyzer = _Analyzer();
      c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
      c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
      c.values[Adi2Addr.line << 8 | OutIdx.volume] = -300;
      await show(
        tester,
        OutputsPage(
          ctrl: c,
          desktopAnalyzer: analyzer,
          desktopOutputsOnly: true,
        ),
      );
      expect(analyzer.owners, hasLength(1));
      for (var second = 0; second < 8; second++) {
        analyzer.emit();
        await tester.pump(const Duration(seconds: 1));
        expect(
          tester
              .widget<Text>(key('desktop-meter-value-${Adi2Addr.line}-0'))
              .data,
          '-40,0',
        );
        expect(analyzer.owners, hasLength(1));
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(analyzer.owners, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(analyzer.owners, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      expect(analyzer.owners, isEmpty);
      c.dispose();
      analyzer.dispose();
    },
    variant: desktop,
  );

  testWidgets(
    'EQ workspace shares output selection with overview and exposes fine controls',
    (tester) async {
      final c = _Controller(Adi2Variant.pro4se);
      final np = NowPlaying(hostOnly: true);
      await show(tester, HomePage(ctrl: c, np: np, updatesReady: false));
      await tester.tap(key('desktop-nav-eq'));
      await pumpDesktopIo(tester);
      final selection = tester.widget<SegmentedButton<int>>(
        key('desktop-eq-target'),
      );
      selection.onSelectionChanged!({Adi2Addr.ph34});
      await tester.pumpAndSettle();
      expect(c.selectedOutput, Adi2Addr.ph34);
      c.selectedOutput = Adi2Addr.line;
      await tester.pumpAndSettle();
      expect(
        tester.widget<EqPage>(find.byType(EqPage)).channelAddr,
        Adi2Addr.line,
      );
      selection.onSelectionChanged!({Adi2Addr.ph34});
      await tester.pumpAndSettle();
      expect(
        tester.widget<EqPage>(find.byType(EqPage)).channelAddr,
        Adi2Addr.ph34,
      );
      for (final param in [
        ('Freq', eqBands[0].freqIdx),
        ('Gain', eqBands[0].gainIdx),
        ('Q', eqBands[0].qIdx),
      ]) {
        final before = c.eqValue(Adi2Addr.ph34 + 1, param.$2)!;
        await tester.tap(
          find.descendant(
            of: key('desktop-eq-0-${param.$1}'),
            matching: find.byIcon(Icons.add),
          ),
        );
        await tester.pumpAndSettle();
        expect(c.writes.last, (Adi2Addr.ph34 + 1, param.$2, before + 1));
      }
      await tester.tap(key('desktop-nav-overview'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<EqPage>(find.byType(EqPage)).channelAddr,
        Adi2Addr.ph34,
      );
      for (final field in ['Freq', 'Gain', 'Q']) {
        expect(
          find.descendant(
            of: key('desktop-eq-0-$field'),
            matching: find.byIcon(Icons.add),
          ),
          findsOneWidget,
        );
      }
      await tester.tap(key('desktop-nav-setups'));
      await pumpDesktopIo(tester);
      final setupChoice = key(
        'desktop-param-${Adi2Addr.device}-${DevIdx.loadVolumeWithSetup}',
      );
      expect(
        find.descendant(
          of: setupChoice,
          matching: find.byType(DesktopSelection<int>),
        ),
        findsOneWidget,
      );
      expect(find.byType(DropdownButton<int>), findsNothing);
      expect(find.byType(DropdownButton<String>), findsNothing);
      await tester.tap(
        find.descendant(of: setupChoice, matching: find.text(tr('An'))),
      );
      await tester.pumpAndSettle();
      expect(c.writes.last, (Adi2Addr.device, DevIdx.loadVolumeWithSetup, 1));
      await show(tester, DesktopEqWindow(controller: c));
      for (final field in ['Freq', 'Gain', 'Q']) {
        expect(
          find.descendant(
            of: key('desktop-eq-0-$field'),
            matching: find.byIcon(Icons.add),
          ),
          findsOneWidget,
        );
        final index = field == 'Freq'
            ? eqBands[0].freqIdx
            : field == 'Gain'
            ? eqBands[0].gainIdx
            : eqBands[0].qIdx;
        final before = c.eqValue(Adi2Addr.ph34 + 1, index)!;
        await tester.tap(
          find.descendant(
            of: key('desktop-eq-0-$field'),
            matching: find.byIcon(Icons.add),
          ),
        );
        await tester.pumpAndSettle();
        expect(c.writes.last, (Adi2Addr.ph34 + 1, index, before + 1));
        await tester.tap(
          find.descendant(
            of: key('desktop-eq-0-$field'),
            matching: find.byIcon(Icons.remove),
          ),
        );
        await tester.pumpAndSettle();
        expect(c.writes.last, (Adi2Addr.ph34 + 1, index, before));
        expect(
          find.descendant(
            of: key('desktop-eq-0-$field'),
            matching: find.byIcon(Icons.remove),
          ),
          findsOneWidget,
        );
      }
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      np.dispose();
    },
    variant: desktop,
  );

  testWidgets(
    'Auxiliary analyzer uses the desktop card even at native minimum size',
    (tester) async {
      final c = _Controller(Adi2Variant.pro4se);
      final analyzer = _Analyzer();
      await show(
        tester,
        DesktopAnalyzerWindow(deviceController: c, controller: analyzer),
      );
      tester.view.physicalSize = const Size(360, 300);
      await tester.pumpAndSettle();
      expect(key('desktop-analyzer-card'), findsOneWidget);
      expect(key('desktop-analyzer-settings'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      analyzer.dispose();
    },
    variant: desktop,
  );
}
