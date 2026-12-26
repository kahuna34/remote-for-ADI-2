import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/dac_spdif_input.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/desktop/desktop_level_data.dart';
import 'package:adi2_remote/ui/desktop/desktop_meter.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Device extends Adi2Controller {
  _Device({this.variant = Adi2Variant.dac})
    : values = offlineDefaults(variant) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
    status = _status();
  }
  @override
  final Adi2Variant variant;
  final Map<int, int> values;
  final pending = <int, int>{};
  final writes = <(int, int, int)>[];
  @override
  int? value(int a, int i) => pending[a << 8 | i] ?? values[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) => values[a << 8 | i];
  @override
  int valueOr(int a, int i, int fallback) => value(a, i) ?? fallback;
  @override
  void set(int a, int i, int raw) {
    writes.add((a, i, raw));
    values[a << 8 | i] = raw;
    notifyListeners();
  }

  @override
  Future<void> requestPresetNames() async {}
}

Adi2Status _status({
  bool optical = false,
  int rate = 1,
  bool lock = true,
  int active = 0,
}) {
  final io = (lock ? 2 : 0) | (optical ? 16 : 0) | rate << 12;
  return Adi2Status([
    active,
    for (var k = 0; k < 4; k++) (io >> (7 * k)) & 127,
    ...List.filled(8, 0),
  ]);
}

const _frame = AnalyzerFrame(
  sampleRate: 48000,
  spectrum: [0, .1],
  peak: [-20, -22],
  rms: [-25, -27],
  clipped: [false, false],
);

class _Analyzer extends AnalyzerController {
  @override
  bool get hasFreshLevels => true;
  int revision = 10;
  @override
  int get levelRevision => revision;
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late AppLanguage previousLanguage;
  setUp(() async {
    previousLanguage = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });
  tearDown(() => AppLang.instance.language = previousLanguage);

  for (final language in AppLanguage.values) {
    for (final source in [1, 2, 4, 5]) {
      testWidgets(
        'SPDIF $source source label and rate warning in ${language.name}',
        (tester) async {
          AppLang.instance.language = language;
          final d = _Device()
            ..status = _status(optical: source == 2 || source == 5);
          final a = _Analyzer()
            ..frame = _frame
            ..status = AnalyzerStatus.silent;
          d.set(Adi2Addr.line, OutIdx.source, source);
          d.set(Adi2Addr.line, OutIdx.loopback, 0);
          final label = tr(
            source == 1 || source == 4
                ? 'Eingang SPDIF coax'
                : 'Eingang Optical',
          );
          expect(dacSpdifInputLabel(d), label);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: AnalyzerDisplay(controller: a, deviceController: d),
              ),
            ),
          );
          await tester.pump();
          expect(find.textContaining(label), findsWidgets);
          expect(find.textContaining(tr('Loopback aus')), findsNothing);
          expect(
            find.textContaining(tr('Kein Signal. Loopback aktivieren.')),
            findsNothing,
          );
          final hint = find.byKey(const ValueKey('analyzer-source-hint'));
          expect(tester.widget<Text>(hint).style?.color, Palette.amber);
          expect(
            tester.widget<Text>(hint).data,
            a.spdifInputWarning(d, short: true),
          );
          expect(d.writes, hasLength(2)); // Read/build never routes the device.
          await tester.pumpWidget(const SizedBox.shrink());
          a.dispose();
          await tester.pump();
          d.dispose();
        },
      );
    }
  }

  for (final inline in [false, true]) {
    testWidgets('SPDIF selection confirms before writing (inline=$inline)', (
      tester,
    ) async {
      final d = _Device();
      d.set(Adi2Addr.line, OutIdx.source, inline ? 0 : 3);
      d.set(Adi2Addr.line, OutIdx.loopback, 2);
      d.writes.clear();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: AnalyzerLoopbackControls(ctrl: d, inline: inline),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> choose() async {
        if (inline) {
          await tester.tap(find.byKey(const ValueKey('analyzer-loopback-tap')));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text(tr('SPDIF-Eingang')).last);
        await tester.pumpAndSettle();
      }

      await choose();
      expect(d.writes, isEmpty);
      expect(
        find.text(
          tr(
            'Am Ausgang ist dann die USB-Wiedergabe zu hören, nicht das SPDIF-Signal. USB- und SPDIF-Samplingrate müssen gleich sein.',
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(tr('Abbrechen')));
      await tester.pumpAndSettle();
      expect(d.writes, isEmpty);
      await choose();
      await tester.tap(find.text(tr('Bestätigen')));
      await tester.pumpAndSettle();
      expect(d.writes, [
        (Adi2Addr.line, OutIdx.source, 4),
        (Adi2Addr.line, OutIdx.loopback, 0),
      ]);
      if (inline) {
        await tester.tap(find.byKey(const ValueKey('analyzer-loopback-tap')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('post FX').last);
      await tester.pumpAndSettle();
      expect(d.value(Adi2Addr.line, OutIdx.source), 4);
      expect(d.value(Adi2Addr.line, OutIdx.loopback), 2);
      await tester.pumpWidget(const SizedBox.shrink());
      d.dispose();
    });
  }

  for (final inline in [false, true]) {
    for (final source in [1, 2]) {
      testWidgets(
        'direct SPDIF $source selection only disables loopback (inline=$inline)',
        (tester) async {
          final d = _Device()..status = _status(active: 1);
          d.set(Adi2Addr.ph12, OutIdx.source, source);
          d.set(Adi2Addr.ph12, OutIdx.loopback, 2);
          d.writes.clear();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: AnalyzerLoopbackControls(ctrl: d, inline: inline),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (inline) {
            await tester.tap(
              find.byKey(const ValueKey('analyzer-loopback-tap')),
            );
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text(tr('SPDIF-Eingang')).last);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(d.writes, [(Adi2Addr.ph12, OutIdx.loopback, 0)]);
          expect(d.value(Adi2Addr.ph12, OutIdx.source), source);
          await tester.pumpWidget(const SizedBox.shrink());
          d.dispose();
        },
      );
    }
  }

  testWidgets(
    'desktop SPDIF selection keeps direct source without confirmation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(tester.view.reset);
      final d = _Device();
      final a = _Analyzer();
      d.set(Adi2Addr.line, OutIdx.source, 1);
      d.set(Adi2Addr.line, OutIdx.loopback, 2);
      d.writes.clear();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showAnalyzerSettings(context, a, d, loopbackOnly: true),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(tr('SPDIF-Eingang')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(d.writes, [(Adi2Addr.line, OutIdx.loopback, 0)]);
      expect(d.value(Adi2Addr.line, OutIdx.source), 1);
      await tester.pumpWidget(const SizedBox.shrink());
      a.dispose();
      await tester.pump();
      d.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'desktop strip and analyzer window show input and amber rate warning',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 1000);
      addTearDown(tester.view.reset);
      final d = _Device();
      final a = _Analyzer()
        ..frame = _frame
        ..status = AnalyzerStatus.running;
      d.set(Adi2Addr.line, OutIdx.source, 4);
      d.set(Adi2Addr.line, OutIdx.loopback, 0);
      d.set(Adi2Addr.line, OutIdx.mute, 1);
      d.set(Adi2Addr.line, OutIdx.dim, 1);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: OutputsPage(
              ctrl: d,
              desktopAnalyzer: a,
              desktopOutputsOnly: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      a.revision++;
      a.notifyListeners();
      await tester.pump();
      DesktopMeterPainter painter() =>
          tester
                  .widget<CustomPaint>(
                    find.byKey(const ValueKey('desktop-meter-3')),
                  )
                  .painter!
              as DesktopMeterPainter;
      for (final volume in [-900, -200, 0]) {
        d.set(Adi2Addr.line, OutIdx.volume, volume);
        await tester.pump();
        expect(painter().gainDb, volume / 10 - 20);
        expect(painter().muted, isTrue);
        expect(painter().outputLevels, isNull);
      }
      expect(find.text(tr('Eingang')), findsWidgets);
      final warning = tester.widget<Tooltip>(
        find.byKey(const ValueKey('desktop-meter-spdif-warning-3')),
      );
      expect(warning.message, a.spdifInputWarning(d));
      expect((warning.child! as Icon).color, Palette.amber);
      expect(
        find.byKey(const ValueKey('desktop-meter-loopback-info-3')),
        findsNothing,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: DesktopAnalyzerWindow(deviceController: d, controller: a),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('desktop-analyzer-title')))
            .data,
        contains(tr('Eingang SPDIF coax')),
      );
      expect(
        find.byKey(const ValueKey('analyzer-source-hint')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      a.dispose();
      await tester.pump();
      d.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  test('explicit selection follows active output and preserves existing Rec connector', () {
    final d = _Device()..status = _status(active: 1);
    addTearDown(d.dispose);
    d.set(Adi2Addr.line, OutIdx.source, 2);
    for (final (source, rec) in [
      (0, 4),
      (1, 1),
      (2, 2),
      (3, 4),
      (4, 4),
      (5, 5),
    ]) {
      d.set(Adi2Addr.ph12, OutIdx.source, source);
      d.writes.clear();
      expect(selectDacSpdifInput(d), isTrue);
      expect(d.writes, [
        if (source != 1 && source != 2) (Adi2Addr.ph12, OutIdx.source, rec),
        (Adi2Addr.ph12, OutIdx.loopback, 0),
      ]);
    }
    d.status = _status(active: 3);
    d.writes.clear();
    expect(selectDacSpdifInput(d), isFalse);
    expect(d.writes, isEmpty);
  });

  testWidgets(
    'input output meters apply each fader, Dim, Mute and reference dBu',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 1000);
      addTearDown(tester.view.reset);
      final d = _Device();
      final a = _Analyzer()
        ..frame = _frame
        ..status = AnalyzerStatus.running;
      final outputs = [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34];
      for (final output in outputs) {
        d.set(output, OutIdx.source, 1);
        d.set(output, OutIdx.loopback, 0);
        d.set(output, OutIdx.volume, -200);
        d.set(output, OutIdx.dim, 0);
        d.set(output, OutIdx.mute, 0);
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: OutputsPage(
              ctrl: d,
              desktopAnalyzer: a,
              desktopOutputsOnly: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      DesktopMeterPainter painter(int output) =>
          tester
                  .widget<CustomPaint>(
                    find.byKey(ValueKey('desktop-meter-$output')),
                  )
                  .painter!
              as DesktopMeterPainter;
      String? number(int output, {bool rms = false}) => tester
          .widget<Text>(
            find.byKey(
              ValueKey('desktop-meter-${rms ? 'rms' : 'value'}-$output-0'),
            ),
          )
          .data;
      for (final (active, output, ref) in [
        (0, Adi2Addr.line, -5.0),
        (1, Adi2Addr.ph12, 7.0),
        (2, Adi2Addr.ph34, -3.0),
      ]) {
        d.status = _status(active: active);
        d.set(output, OutIdx.refLevel, 0);
        await tester.pump();
        a.revision++;
        a.notifyListeners();
        await tester.pump(const Duration(milliseconds: 600));
        expect(painter(output).gainDb, -20);
        expect(painter(output).muted, isFalse);
        expect(painter(output).outputLevels, [-40, -42]);
        expect(number(output), desktopMeterNumber(-40 + ref));
        expect(number(output, rms: true), desktopMeterNumber(-45 + ref));
        d.set(output, OutIdx.volume, -100);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(painter(output).outputLevels, [-30, -32]);
        expect(number(output), desktopMeterNumber(-30 + ref));
        d.set(output, OutIdx.dim, 1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(painter(output).outputLevels, [-50, -52]);
        expect(number(output), desktopMeterNumber(-50 + ref));
        d.set(output, OutIdx.mute, 1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(painter(output).outputLevels, isNull);
        expect(number(output), '—');
        d.set(output, OutIdx.mute, 0);
        d.set(output, OutIdx.dim, 0);
        d.set(output, OutIdx.refLevel, 1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        final nextRef = output == Adi2Addr.line
            ? 1.0
            : output == Adi2Addr.ph12
            ? 19.0
            : -3.0;
        expect(number(output), desktopMeterNumber(-30 + nextRef));
        expect(painter(output).outputLevels, [-30, -32]);
        expect(find.text(tr('Eingang')), findsWidgets);
        expect(find.text('dBu (RCA)'), findsOneWidget);
      }
      d.values.remove(Adi2Addr.line << 8 | OutIdx.refLevel);
      d.notifyListeners();
      await tester.pump();
      expect(number(Adi2Addr.line), '—');
      d.values.remove(Adi2Addr.ph34 << 8 | OutIdx.volume);
      d.notifyListeners();
      await tester.pump();
      expect(painter(Adi2Addr.ph34).routed, isFalse);
      // Automatic output muting still applies to an input-derived meter.
      d.set(Adi2Addr.device, 1, 1);
      d.status = _status(active: 1);
      d.notifyListeners();
      await tester.pump();
      expect(painter(Adi2Addr.line).muted, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      a.dispose();
      await tester.pump();
      d.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final source in [1, 2, 4, 5]) {
    testWidgets(
      'SPDIF $source loopback uses USB behavior and rate/zero hints for every tap',
      (tester) async {
        final d = _Device()
          ..status = _status(optical: source == 2 || source == 5);
        final a = _Analyzer()
          ..frame = _frame
          ..status = AnalyzerStatus.running;
        d.set(Adi2Addr.line, OutIdx.source, source);
        for (final tap in [1, 2, 3]) {
          d.set(Adi2Addr.line, OutIdx.loopback, tap);
          expect(dacSpdifInputLabel(d), isNull);
          expect(desktopOutputMeterInput(d, Adi2Addr.line), isFalse);
          final expectedTap = tap == 1 ? null : tap;
          expect(desktopOutputMeterTap(d, Adi2Addr.line), expectedTap);
          expect(
            desktopOutputMeterHint(d, Adi2Addr.line),
            tap == 1 ? 'Pegel nur vor FX' : null,
          );
          expect(
            dacSpdifInputWarning(d, usbRate: 48000, zeroSeconds: 0),
            contains('44.1 kHz, USB 48 kHz'),
          );
          expect(
            dacSpdifInputWarning(d, usbRate: 44100, zeroSeconds: 0),
            isNull,
          );
          expect(
            dacSpdifInputWarning(d, usbRate: 44100, zeroSeconds: 3),
            contains('Kein Signal vom SPDIF-Eingang'),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: AnalyzerDisplay(controller: a, deviceController: d),
              ),
            ),
          );
          await tester.pump();
          expect(
            find.textContaining(
              '${tr('Loopback')} · ${tr(['', 'pre FX', 'post FX', 'post −6 dB'][tap])}',
            ),
            findsWidgets,
          );
          final hint = tester.widget<Text>(
            find.byKey(const ValueKey('analyzer-source-hint')),
          );
          expect(hint.data, a.spdifInputWarning(d, short: true));
          expect(hint.style?.color, Palette.amber);
          d.set(Adi2Addr.line, OutIdx.source, 3);
          expect(desktopOutputMeterTap(d, Adi2Addr.line), expectedTap);
          d.set(Adi2Addr.line, OutIdx.source, source);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        a.dispose();
        await tester.pump();
        d.dispose();
      },
    );
  }

  test('rate warning requires confirmed route, receiver connector, lock and known rates', () {
    final d = _Device();
    addTearDown(d.dispose);
    d.set(Adi2Addr.line, OutIdx.source, 4);
    d.set(Adi2Addr.line, OutIdx.loopback, 0);
    String? warning(int? rate, [double zero = 0]) =>
        dacSpdifInputWarning(d, usbRate: rate, zeroSeconds: zero);
    expect(warning(48000), contains('44.1 kHz, USB 48 kHz'));
    expect(
      dacSpdifInputWarning(d, usbRate: 48000, zeroSeconds: 0, short: true),
      'Samplingrate: SPDIF 44.1 ≠ USB 48 kHz',
    );
    expect(warning(44100), isNull);
    expect(warning(44100, 3), contains('Kein Signal vom SPDIF-Eingang'));
    expect(warning(null, 2), isNull);
    expect(
      warning(null, 2.01),
      tr('Kein Signal vom SPDIF-Eingang. USB- und SPDIF-Samplingrate prüfen.'),
    );
    d.status = _status(optical: true);
    expect(warning(48000), isNull); // Never copy the other receiver's rate.
    d.status = _status(lock: false);
    expect(warning(48000), isNull);
    d.status = Adi2Status([0]);
    expect(warning(48000), isNull);
    d.pending[Adi2Addr.line << 8 | OutIdx.source] = 5;
    expect(warning(48000, 3), isNull);
    d.pending.clear();
    d.values.remove(Adi2Addr.line << 8 | OutIdx.source);
    expect(warning(48000, 3), isNull);
  });

  test(
    'zero hint counts capture arrivals, resets on signal, route, rate and stop',
    () async {
      const method = MethodChannel('adi2/analyzer');
      const events = MethodChannel('adi2/analyzer/events');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        method,
        (call) async => call.method == 'permission' ? true : null,
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        events,
        (_) async => null,
      );
      final d = _Device()..status = _status(lock: false);
      final a = AnalyzerController();
      d.set(Adi2Addr.line, OutIdx.source, 4);
      d.set(Adi2Addr.line, OutIdx.loopback, 0);
      Future<void> event({
        double peak = analyzerFloor,
        int rate = 48000,
      }) async {
        binding.channelBuffers.push(
          'adi2/analyzer/events',
          const StandardMethodCodec().encodeSuccessEnvelope({
            'sampleRate': rate,
            'channels': 2,
            'spectrum': [0.0, 0.0],
            'peak': [peak, peak],
            'rms': [peak, peak],
            'clipped': [false, false],
            'seconds': .5,
          }),
          (_) {},
        );
        await Future<void>.delayed(Duration.zero);
      }

      try {
        await a.setDeviceSource(d);
        await a.setActive(true);
        for (var i = 0; i < 4; i++) {
          await event();
        }
        expect(a.spdifInputWarning(d), isNull);
        await event();
        expect(
          a.spdifInputWarning(d),
          contains('Kein Signal vom SPDIF-Eingang'),
        );
        await event(peak: -20);
        expect(a.spdifInputWarning(d), isNull);
        for (var i = 0; i < 5; i++) {
          await event();
        }
        await event(rate: 44100);
        expect(a.spdifInputWarning(d), isNull);
        for (var i = 0; i < 4; i++) {
          await event(rate: 44100);
        }
        expect(a.spdifInputWarning(d), isNotNull);
        d.set(Adi2Addr.line, OutIdx.source, 2);
        await a.setDeviceSource(d);
        expect(a.spdifInputWarning(d), isNull);
        for (var i = 0; i < 5; i++) {
          await event(rate: 44100);
        }
        expect(a.spdifInputWarning(d), isNotNull);
        d.set(Adi2Addr.line, OutIdx.loopback, 2);
        await a.setDeviceSource(d);
        expect(a.spdifZeroSeconds, 0);
        expect(a.spdifInputWarning(d), isNull);
        for (var i = 0; i < 5; i++) {
          await event(rate: 44100);
        }
        expect(a.spdifInputWarning(d), isNotNull);
        await a.setActive(false);
        expect(a.spdifZeroSeconds, 0);
      } finally {
        await a.setActive(false);
        a.dispose();
        d.dispose();
        binding.defaultBinaryMessenger.setMockMethodCallHandler(method, null);
        binding.defaultBinaryMessenger.setMockMethodCallHandler(events, null);
      }
    },
  );

  for (final variant in Adi2Variant.values.where((v) => !v.isDac)) {
    test('Pro $variant has no DAC Rec interpretation or writes', () {
      final d = _Device(variant: variant);
      addTearDown(d.dispose);
      d.set(Adi2Addr.line, OutIdx.source, 4);
      d.set(Adi2Addr.line, OutIdx.loopback, 0);
      d.writes.clear();
      expect(dacSpdifInputLabel(d), isNull);
      expect(desktopOutputMeterInput(d, Adi2Addr.line), isFalse);
      expect(dacSpdifInputWarning(d, usbRate: 48000, zeroSeconds: 3), isNull);
      expect(selectDacSpdifInput(d), isFalse);
      expect(d.writes, isEmpty);
    });
  }
}
