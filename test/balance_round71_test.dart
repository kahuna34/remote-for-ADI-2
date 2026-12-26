import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/host_interface.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class BalanceDevice extends Adi2Controller {
  BalanceDevice() {
    selectedOutput = Adi2Addr.line;
  }
  @override
  final variant = Adi2Variant.dac;
  final values = offlineDefaults(Adi2Variant.dac);
  final writes = <(int, int, int)>[];
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  void set(int address, int index, int raw) {
    values[address << 8 | index] = raw;
    writes.add((address, index, raw));
    notifyListeners();
  }

  @override
  Future<void> requestPresetNames() async {}
}

void main() {
  test('balance host capability covers macOS, Windows and Linux', () {
    for (final platform in [
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      expect(hostHasInterfaceFor(platform), isTrue);
    }
    expect(hostHasInterfaceFor(TargetPlatform.android), isFalse);
    expect(hostHasInterfaceFor(TargetPlatform.iOS), isFalse);
  });

  // Exercise the same compact host component used by OutputsPage directly.
  // Its fill and gestures must work without changing a global debug platform.
  for (final desktop in [false, true]) {
    testWidgets(
      '${desktop ? 'Desktop' : 'Compact'} host balance fills from center; L/R double clicks write endpoints',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await AppSettings.instance.load();
        await AppSettings.instance.setEasyMode(false);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = desktop
            ? const Size(1440, 1000)
            : const Size(800, 1280);
        addTearDown(tester.view.reset);
        final ctrl = BalanceDevice();
        final analyzer = AnalyzerController();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: desktop
                  ? OutputsPage(
                      ctrl: ctrl,
                      desktopAnalyzer: analyzer,
                      desktopOutputsOnly: true,
                    )
                  : Center(
                      child: SizedBox(
                        width: 480,
                        height: 56,
                        child: ListenableBuilder(
                          listenable: ctrl,
                          builder: (context, _) => HostBalanceControl(
                            raw: ctrl.valueOr(Adi2Addr.line, OutIdx.balance, 0),
                            enabled: true,
                            onWrite: (raw) =>
                                ctrl.set(Adi2Addr.line, OutIdx.balance, raw),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        );
        await tester.pump();
        final name = desktop ? 'desktop-balance-${Adi2Addr.line}' : 'Balance';
        final slider = find.byKey(ValueKey('$name-slider'));
        await tester.ensureVisible(slider);
        await tester.pump();
        expect(slider, findsOneWidget);
        final theme = SliderTheme.of(tester.element(slider));
        expect(theme.trackShape, isA<DesktopCenterFaderTrack>());
        expect((theme.trackShape! as DesktopCenterFaderTrack).center, .5);
        Future<void> doubleClick(Finder target) async {
          await tester.tap(target);
          await tester.pump(const Duration(milliseconds: 80));
          await tester.tap(target);
          await tester.pump(const Duration(milliseconds: 350));
        }

        await doubleClick(find.byKey(ValueKey('$name-L')));
        expect(ctrl.writes.last, (Adi2Addr.line, OutIdx.balance, -100));
        expect(tester.widget<Slider>(slider).value, -100);
        await doubleClick(find.byKey(ValueKey('$name-R')));
        expect(ctrl.writes.last, (Adi2Addr.line, OutIdx.balance, 100));
        expect(tester.widget<Slider>(slider).value, 100);
        await doubleClick(slider);
        expect(ctrl.writes.last, (Adi2Addr.line, OutIdx.balance, 0));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        analyzer.dispose();
        await tester.pump();
        ctrl.dispose();
      },
    );
  }
  testWidgets('phone/tablet balance retains its existing step controls', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    final ctrl = BalanceDevice();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: OutputsPage(ctrl: ctrl)),
        ),
      );
      await tester.pump();
      expect(find.byType(HostBalanceControl), findsNothing);
      expect(find.byKey(const ValueKey('Balance-center')), findsOneWidget);
      expect(find.byKey(const ValueKey('Balance-L')), findsNothing);
      expect(find.byKey(const ValueKey('Balance-R')), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      ctrl.dispose();
    }
  });
}
