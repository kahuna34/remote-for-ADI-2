import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/analyzer_routing.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/loopback.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/param_tile.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Adi2Status _status() => Adi2Status(List.filled(13, 0)..[9] = 2);

class _Device extends Adi2Controller {
  _Device(this.variant) : values = offlineDefaults(variant) {
    state = ConnState.connected;
    status = _status();
    for (final output in outputs) {
      values[output << 8 | OutIdx.loopback] = 0;
    }
  }

  @override
  final Adi2Variant variant;
  final Map<int, int> values;
  final confirmed = <int, int?>{};
  final writes = <(int, int, int)>[];

  List<int> get outputs => [
    for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34])
      if (hasOwnLoopback(variant, a)) a,
  ];

  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  int? confirmedValue(int address, int index) {
    final key = address << 8 | index;
    return confirmed.containsKey(key) ? confirmed[key] : values[key];
  }

  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    // Keep writes separate from device reports.
  }
}

void main() {
  final platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  });
  late AppLanguage previousLanguage;
  setUp(() async {
    previousLanguage = AppLang.instance.language;
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(false);
    await AppSettings.instance.setAnalyzerMainView(AnalyzerMainView.levels);
  });
  tearDown(() => AppLang.instance.language = previousLanguage);

  void viewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    for (final compact in [true, false]) {
      testWidgets(
        'Analog analyzer requires confirmed free recording 1/2: $variant, compact=$compact',
        (tester) async {
          viewport(tester, const Size(360, 800));
          final device = _Device(variant);
          final analyzer = AnalyzerController()
            ..status = AnalyzerStatus.running
            ..frame = const AnalyzerFrame(
              sampleRate: 48000,
              spectrum: [0, .1],
              peak: [-10, -12],
              rms: [-20, -22],
              clipped: [false, false],
            );
          addTearDown(device.dispose);
          addTearDown(analyzer.dispose);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 328,
                    height: compact ? 112 : 700,
                    child: AnalyzerDisplay(
                      controller: analyzer,
                      deviceController: device,
                      compact: compact,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (compact) {
            await tester.tap(
              find.byKey(const ValueKey('analyzer-info-toggle')),
            );
            await tester.pumpAndSettle();
          }

          final hint = find.byKey(const ValueKey('analyzer-levels-hint'));
          String caption() => tester
              .widget<Text>(find.byKey(const ValueKey('analyzer-diagnostics')))
              .data!;
          Future<void> check({bool available = false, String? reason}) async {
            device.notifyListeners();
            await tester.pumpAndSettle();
            expect(
              find.byType(AnalyzerLevelBar),
              available ? findsNWidgets(2) : findsNothing,
            );
            expect(hint, available ? findsNothing : findsOneWidget);
            if (reason != null) {
              expect(tester.widget<Text>(hint).data, reason);
              expect(caption(), contains(reason));
            }
            expect(device.writes, isEmpty);
            expect(tester.takeException(), isNull);
          }

          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            for (final channels in [2, 6, 8]) {
              analyzer.captureChannels = channels;
              final unknown = tr(
                'Aufnahme 1/2 nicht als Analog-Eingang bestätigt',
              );
              await check(available: true);
              expect(analogCaptureRoute(device).analog, isTrue);
              for (final output in device.outputs) {
                final key = output << 8 | OutIdx.loopback;
                // A missing/invalid readback cannot identify the AD converter.
                for (final raw in [null, -1, 10]) {
                  device.confirmed[key] = raw;
                  await check(reason: unknown);
                }
                device.confirmed.remove(key);
                // A pending write must not hide an upcoming loopback as Analog.
                device.values[key] = 2;
                device.confirmed[key] = 0;
                await check(reason: unknown);
                device.confirmed.remove(key);
                // A confirmed, collision-free loopback remains measurable.
                await check(available: true);
                expect(caption(), isNot(contains(' · ${tr('Analogeingang')}')));
                expect(caption(), isNot(contains(' · ${tr('Analog In')}')));
                // Pending "off" must retain the confirmed loopback caption.
                device.confirmed[key] = 2;
                device.values[key] = 0;
                await check(available: true);
                expect(caption(), isNot(contains(' · ${tr('Analogeingang')}')));
                expect(caption(), isNot(contains(' · ${tr('Analog In')}')));
                device.confirmed.remove(key);
                device.values[key] = 2;
                // A second output on 1/2 makes the recording ambiguous.
                final other = device.outputs.firstWhere((a) => a != output);
                device.values[other << 8 | OutIdx.loopback] = 3;
                final occupied = trf(
                  'Aufnahme 1/2 durch Loopback von {Ausgang} belegt',
                  {
                    'Ausgang': outputsFor(variant)
                        .where((o) => [output, other].contains(o.address))
                        .map((o) => o.name)
                        .join(', '),
                  },
                );
                await check(reason: occupied);
                device.values[other << 8 | OutIdx.loopback] = 0;
                // Loopback on USB 3/4 or 5/6 leaves Analog 1/2 available.
                for (final raw in [4, 9, 0]) {
                  device.values[key] = raw;
                  await check(available: true);
                  expect(analogCaptureRoute(device).analog, isTrue);
                }
              }
              for (final connection in [
                ConnState.idle,
                ConnState.offline,
                ConnState.reconnecting,
              ]) {
                device.state = connection;
                await check(reason: unknown);
              }
              device.state = ConnState.connected;
              for (final status in [
                null,
                Adi2Status(List.filled(9, 0)),
                Adi2Status(List.filled(13, 0)..[9] = 7),
              ]) {
                device.status = status;
                await check(reason: unknown);
              }
              device.status = _status();
              await check(available: true);
            }
          }
          // Other recording pairs retain their independent meters.
          analyzer.sourcePair = 1;
          device.confirmed[Adi2Addr.line << 8 | OutIdx.loopback] = null;
          await check(available: true);
          await tester.pumpWidget(const SizedBox());
        },
        variant: platforms,
      );
    }
  }

  testWidgets('DAC analyzer keeps its shared loopback meters', (tester) async {
    viewport(tester, const Size(360, 800));
    final device = _Device(Adi2Variant.dac)..status = null;
    final analyzer = AnalyzerController()
      ..status = AnalyzerStatus.running
      ..frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [0, .1],
        peak: [-10, -12],
        rms: [-20, -22],
        clipped: [false, false],
      );
    addTearDown(device.dispose);
    addTearDown(analyzer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: AnalyzerDisplay(
            controller: analyzer,
            deviceController: device,
            compact: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AnalyzerLevelBar), findsNWidgets(2));
    expect(find.byKey(const ValueKey('analyzer-levels-hint')), findsNothing);
    expect(device.writes, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }, variant: platforms);

  for (final sheet in [false, true]) {
    testWidgets(
      'Phones settings separate Dual Phones and highlight device Bal. Phones: sheet=$sheet',
      (tester) async {
        viewport(tester, const Size(360, 800));
        final device = _Device(Adi2Variant.pro4se)
          ..selectedOutput = Adi2Addr.ph34;
        addTearDown(device.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: device,
                builder: (_, _) => sheet
                    ? OutputsPage(ctrl: device)
                    : DevicePage(ctrl: device),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (sheet) {
          await tester.longPress(find.text(tr('Phones 3/4')).first);
          await tester.pumpAndSettle();
        }
        final balanced = find.byWidgetPredicate(
          (w) =>
              w is ParamTile &&
              w.address == Adi2Addr.device &&
              w.def.index == 9,
        );
        final scrollable = sheet
            ? find
                  .descendant(
                    of: find.byType(DraggableScrollableSheet),
                    matching: find.byType(Scrollable),
                  )
                  .first
            : find.byType(Scrollable).first;
        await tester.scrollUntilVisible(balanced, 200, scrollable: scrollable);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('phones-mode-divider')),
          findsOneWidget,
        );
        for (final raw in [0, 1, 2]) {
          device.values[Adi2Addr.device << 8 | 9] = raw;
          device.notifyListeners();
          await tester.pumpAndSettle();
          final choices = tester.widget<ParamChoices>(
            find.descendant(of: balanced, matching: find.byType(ParamChoices)),
          );
          expect(choices.selected, raw);
          for (var i = 0; i < choices.labels.length; i++) {
            final label = find.descendant(
              of: balanced,
              matching: find.text(choices.labels[i]),
            );
            final material = tester.widget<Material>(
              find.ancestor(of: label, matching: find.byType(Material)).first,
            );
            expect(material.color, i == raw ? Palette.surf2 : Palette.bg);
            final shape = material.shape! as RoundedRectangleBorder;
            expect(shape.side.color, i == raw ? Palette.amber : Palette.line);
          }
        }
        final choices = tester.widget<ParamChoices>(
          find.descendant(of: balanced, matching: find.byType(ParamChoices)),
        );
        await tester.tap(
          find.descendant(of: balanced, matching: find.text(choices.labels[1])),
        );
        await tester.pumpAndSettle();
        expect(device.writes, [(Adi2Addr.device, 9, 1)]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
      variant: platforms,
    );
  }
}
