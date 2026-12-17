// Run on the VM and with flutter test --platform chrome.
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/backup.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/setups_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_pump.dart';
import 'support/desktop_typography.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {}
}

class _Device extends Adi2Controller {
  _Device(this.deviceVariant)
    : values = offlineDefaults(deviceVariant),
      super(host: _Host()) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  @override
  bool get viaHost => true;
  @override
  bool get embeddedHost => !kIsWeb;
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int a, int i) => values[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) => value(a, i);
  @override
  int valueOr(int a, int i, int fallback) => value(a, i) ?? fallback;
  @override
  int? eqValue(int a, int i) => value(a, i);
  @override
  List<EqPresetData> get eqPresets => [
    for (var slot = 0; slot < 20; slot++)
      EqPresetData(
        number: slot,
        name: 'Preset ${slot + 1}',
        empty: false,
        dual: false,
        left: {4: 0},
        right: {},
      ),
  ];
}

Rect _bounds(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

void _expectAligned(WidgetTester tester, List<(int, String)> targets) {
  final control = find.byKey(const ValueKey('desktop-eq-target'));
  final controlRect = _bounds(tester, control);
  final heading = _bounds(tester, find.text(tr('EQ & Presets')));
  final buttons = find.descendant(
    of: control,
    matching: find.byType(TextButton),
  );
  expect(buttons, findsNWidgets(targets.length));
  expect(controlRect.center.dy, closeTo(heading.center.dy, 1));
  expect(controlRect.left, greaterThan(heading.right));
  final viewport = tester.view.physicalSize / tester.view.devicePixelRatio;
  expect(controlRect.left, greaterThanOrEqualTo(0));
  expect(controlRect.top, greaterThanOrEqualTo(0));
  expect(controlRect.right, lessThanOrEqualTo(viewport.width));
  expect(controlRect.bottom, lessThanOrEqualTo(viewport.height));
  expect(tester.getSize(control).height, 28);
  final scale = controlRect.height / 28;
  double? firstY, firstBaseline, firstWidth;
  var widestText = 0.0;
  for (var index = 0; index < targets.length; index++) {
    final text = find.descendant(
      of: buttons.at(index),
      matching: find.text(targets[index].$2),
    );
    expect(text, findsOneWidget);
    expectDesktopTextFits(tester, text);
    final widget = tester.widget<Text>(text);
    expect(widget.maxLines, 1);
    expect(widget.softWrap, isFalse);
    final segment = _bounds(tester, buttons.at(index));
    final label = _bounds(tester, text);
    final paragraph = tester.renderObject<RenderParagraph>(text);
    // getDistanceToBaseline is restricted to the parent's layout/paint phase.
    // Query the dry baseline with the actual layout constraints after pumping.
    final localBaseline = paragraph.getDryBaseline(
      paragraph.constraints,
      TextBaseline.alphabetic,
    );
    expect(localBaseline, isNotNull);
    final baseline = paragraph.localToGlobal(Offset(0, localBaseline!)).dy;
    firstY ??= label.center.dy;
    firstBaseline ??= baseline;
    firstWidth ??= segment.width;
    expect(label.center.dy, closeTo(firstY, .5));
    expect(baseline, closeTo(firstBaseline, .5));
    expect(label.center.dy, closeTo(segment.center.dy, .5));
    expect(label.center.dx, closeTo(segment.center.dx, .5));
    expect(segment.center.dy, closeTo(controlRect.center.dy, .5));
    expect(segment.height, closeTo(controlRect.height, .5));
    expect(segment.width, closeTo(firstWidth, .5));
    expect(label.left, greaterThanOrEqualTo(segment.left));
    expect(label.right, lessThanOrEqualTo(segment.right));
    expect(segment.left, greaterThanOrEqualTo(controlRect.left - .5));
    expect(segment.right, lessThanOrEqualTo(controlRect.right + .5));
    if (label.width > widestText) widestText = label.width;
  }
  expect(firstWidth!, closeTo(widestText + 28 * scale, .5));
  expect(tester.takeException(), isNull);
}

void main() {
  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(true);
    await AppSettings.instance.setBrowserInterface(BrowserInterface.desktop);
    await AppSettings.instance.setAutoFullscreenEq(false);
    // An unavailable documents directory represents an empty preset library.
    // This keeps the same harness independent of native file IO in Chrome.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => null,
        );
  });
  tearDown(() {
    AppLang.instance.language = AppLanguage.de;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
  });

  for (final size in [
    const Size(640, 560),
    const Size(1100, 700),
    const Size(1440, 900),
  ]) {
    for (final variant in Adi2Variant.values) {
      for (final language in AppLanguage.values) {
        testWidgets('Round 66 EQ target alignment $size/$variant/$language', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          AppLang.instance.language = language;
          final device = _Device(variant);
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(seconds: 1));
            device.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              builder: (context, child) =>
                  DesktopCompactScale(preferDesktop: true, child: child!),
              home: Scaffold(body: SetupsPage(ctrl: device, desktopEq: true)),
            ),
          );
          await pumpDesktopIo(tester);
          final targets = [
            for (final output in outputsFor(variant))
              (output.address, output.name),
            if (variant.hasInput) (Adi2Addr.input, tr('Eingang')),
          ];
          _expectAligned(tester, targets);
          // Selection must not change geometry, including the input EQ.
          for (final target in targets) {
            final control = find.byKey(const ValueKey('desktop-eq-target'));
            await tester.tap(
              find.descendant(of: control, matching: find.text(target.$2)),
            );
            await tester.pumpAndSettle();
            expect(tester.widget<SegmentedButton<int>>(control).selected, {
              target.$1,
            });
            _expectAligned(tester, targets);
          }
          device.state = ConnState.reconnecting;
          device.notifyListeners();
          await tester.pumpAndSettle();
          _expectAligned(tester, targets);
          expect(
            tester
                .widget<SegmentedButton<int>>(
                  find.byKey(const ValueKey('desktop-eq-target')),
                )
                .onSelectionChanged,
            isNull,
          );
        }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
      }
    }
  }
}
