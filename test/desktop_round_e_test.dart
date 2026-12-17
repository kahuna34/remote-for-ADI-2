import 'support/desktop_typography.dart';

import 'dart:io';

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
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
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
    directory = await Directory.systemTemp.createTemp('desktop_round_e_');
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

  Future<_Controller> show(WidgetTester tester, Adi2Variant variant) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    final c = _Controller(variant);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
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

  for (final variant in Adi2Variant.values) {
    testWidgets(
      'Round 41 ${variant.name}: fixed-size dBu right-aligned in channel header',
      (tester) async {
        final c = await show(tester, variant);
        for (final page in ['overview', 'outputs']) {
          await tester.tap(key('desktop-nav-$page'));
          await pumpDesktopIo(tester);
          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            // Exercise the long translated inactive-Phones status, as well as
            // both signed extremes of the DAC's two-line RCA/XLR readout.
            for (final dualPhones in variant.isDac ? [true] : [true, false]) {
              c.values[Adi2Addr.device << 8 | 8] = dualPhones ? 1 : 0;
              for (final volume in [-900, 60]) {
                for (final output in outputsFor(variant)) {
                  c.values[output.address << 8 | OutIdx.volume] = volume;
                }
                c.notifyListeners();
                await tester.pumpAndSettle();
                for (final output in outputsFor(variant)) {
                  final a = output.address;
                  final header = key('desktop-channel-header-$a');
                  final dbuFinder = key('desktop-dbu-$a');
                  expect(
                    find.descendant(of: header, matching: dbuFinder),
                    findsOneWidget,
                  );
                  final titleFinder = find.descendant(
                    of: header,
                    matching: find.text(output.name),
                  );
                  final bounds = tester.getRect(header);
                  final dbu = tester.getRect(dbuFinder);
                  final title = tester.getRect(titleFinder);
                  // Round 43 restores the same top line with a smaller,
                  // uniform readout, including the two-line RCA/XLR field.
                  expect(dbu.top, closeTo(title.top, .01));
                  expect(
                    tester.widget<Text>(dbuFinder).style!.fontSize,
                    desktopFontSize(11),
                  );
                  expect(
                    find.descendant(
                      of: header,
                      matching: find.byType(FittedBox),
                    ),
                    findsNothing,
                  );
                  expect(dbu.right, closeTo(bounds.right, .01));
                  expect(
                    tester.widget<Text>(dbuFinder).textAlign,
                    TextAlign.right,
                  );
                  // Full text must be laid out and painted inside the header;
                  // ellipsis or an overflowing status must not hide the fault.
                  for (final label in [titleFinder, dbuFinder]) {
                    expectDesktopTextFits(
                      tester,
                      label,
                      allowWrap:
                          label == dbuFinder &&
                          !variant.isDac &&
                          a == Adi2Addr.ph12 &&
                          !dualPhones,
                    );
                    final rect = tester.getRect(label);
                    expect(bounds.inflate(.01).contains(rect.topLeft), isTrue);
                    expect(
                      bounds.inflate(.01).contains(rect.bottomRight),
                      isTrue,
                    );
                  }
                  final inactive =
                      !variant.isDac && a == Adi2Addr.ph12 && !dualPhones;
                  if (inactive) {
                    expect(
                      tester.widget<Text>(dbuFinder).data,
                      tr('Dual Phones aus'),
                    );
                  } else if (variant.isDac && a == Adi2Addr.line) {
                    expect(
                      tester.widget<Text>(dbuFinder).data,
                      startsWith('RCA '),
                    );
                    expect(
                      tester.widget<Text>(dbuFinder).data,
                      contains('\nXLR '),
                    );
                  }
                  // Meter numbers: at least 10 px tall on the canvas.
                  for (var i = 0; i < 2; i++) {
                    expect(
                      tester.getSize(key('desktop-meter-value-$a-$i')).height,
                      greaterThanOrEqualTo(10),
                    );
                  }
                }
                expect(tester.takeException(), isNull);
              }
            }
          }
        }
      },
      variant: desktop,
    );
  }

  testWidgets('Round F: Fader zeigt bei Schutz-Anhebung den Gerätewert', (
    tester,
  ) async {
    final c = await show(tester, Adi2Variant.dac);
    for (final output in outputsFor(Adi2Variant.dac)) {
      final a = output.address;
      c.values[a << 8 | OutIdx.volume] = -400;
      c.targets[a] = -200; // Ziel lauter, Gerät noch bei −40 dB
    }
    c.notifyListeners();
    await tester.pumpAndSettle();
    for (final output in outputsFor(Adi2Variant.dac)) {
      final a = output.address;
      final slider = tester.widget<Slider>(
        find.byKey(ValueKey('desktop-volume-slider-$a')),
      );
      expect(slider.value, -400, reason: output.name);
      // Griff (18 px breit) endet vor den Skalenstrichen (6 px Rand).
      final track = tester.getRect(
        find.byKey(ValueKey('desktop-volume-slider-$a')),
      );
      final column = tester.getRect(find.byKey(ValueKey('desktop-volume-$a')));
      final scaleRight = column.left + 30;
      expect(track.center.dx - 9, greaterThanOrEqualTo(scaleRight - 6 - .01));
    }
    expect(tester.takeException(), isNull);
  }, variant: desktop);

  for (final variant in [Adi2Variant.dac, Adi2Variant.pro4ex]) {
    testWidgets('Round G ${variant.name}: B/T mittig über B und T', (
      tester,
    ) async {
      await show(tester, variant);
      for (final output in outputsFor(variant)) {
        final a = output.address;
        final bass = tester.getRect(
          find.byKey(ValueKey(('desktop-tone', a, 5))),
        );
        final treble = tester.getRect(
          find.byKey(ValueKey(('desktop-tone', a, 6))),
        );
        final bt = find.byKey(ValueKey('desktop-strip-bt-$a'));
        final label = find.descendant(of: bt, matching: find.text('B/T'));
        final indicator = find.descendant(
          of: bt,
          matching: find.byType(AnimatedContainer),
        );
        final group = tester
            .getRect(indicator)
            .expandToInclude(tester.getRect(label));
        debugPrint(
          'BT ${output.name}: tones ${bass.left}-${treble.right} group ${group.left}-${group.right}',
        );
        expect(
          group.center.dx,
          closeTo((bass.left + treble.right) / 2, 1),
          reason: output.name,
        );
      }
      expect(tester.takeException(), isNull);
    }, variant: desktop);
  }

  testWidgets('Round E: B/T mit Preset laden schaltet Index 27 und erklärt', (
    tester,
  ) async {
    final c = await show(tester, Adi2Variant.dac);
    final left = c.selectedOutput! + 1;
    expect(key('desktop-load-bt-toggle'), findsOneWidget);
    await tester.tap(key('desktop-load-bt-toggle'));
    await tester.pumpAndSettle();
    expect(c.writes.last, (left, EqIdx2.loadBtWithPreset, 1));
    await tester.tap(key('desktop-load-bt-info'));
    await tester.pumpAndSettle();
    expect(key('load-bt-info-dialog'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: desktop);

  testWidgets('Round E: Analyzer-Einstellungen mit bündigen Zeilen', (
    tester,
  ) async {
    await show(tester, Adi2Variant.dac);
    await tester.tap(key('desktop-settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Analyzer-Einstellungen'));
    await tester.pumpAndSettle();
    final popover = key('desktop-analyzer-settings-popover');
    expect(popover, findsOneWidget);
    double left(String label) => tester
        .getTopLeft(find.descendant(of: popover, matching: find.text(label)))
        .dx;
    // Spektrum: alle Beschriftungen in einer Spalte, auch Peak hold.
    final labels = ['Darstellung', 'Peak hold', 'Ballistik', 'Peak-Hold-Zeit'];
    for (final label in labels) {
      expect(left(label), closeTo(left(labels.first), .5), reason: label);
    }
    // Beschriftung mittig zur ersten Knopfzeile.
    final title = tester.getCenter(
      find.descendant(of: popover, matching: find.text('Ballistik')),
    );
    final button = tester.getCenter(
      find
          .ancestor(
            of: find.descendant(of: popover, matching: find.text('mittel')),
            matching: find.byType(OutlinedButton),
          )
          .first,
    );
    expect(title.dy, closeTo(button.dy, 1));
    expect(tester.takeException(), isNull);
  }, variant: desktop);
}
