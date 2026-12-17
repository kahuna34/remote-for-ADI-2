import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/host_interface.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/easy/easy_layout.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/main_view_colors.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/easy_tile_grid.dart';
import 'package:adi2_remote/ui/eq_page.dart';
import 'package:adi2_remote/ui/main_view_control_surface.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/param_tile.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Same fake-device pattern as easy_mode_test: the real EQ target handling
// remains in use, ordinary parameter writes are recorded and echoed.
class _Controller extends Adi2Controller {
  _Controller() : values = offlineDefaults(Adi2Variant.pro4ex) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.ph34;
  }

  @override
  Adi2Variant get variant => Adi2Variant.pro4ex;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  final eqWrites = <(int, int, int)>[];
  bool echo = true;
  bool reconnecting = false;

  void reconnect() {
    reconnecting = true;
    notifyListeners();
  }

  @override
  bool get hostReconnecting => reconnecting;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    if (echo) values[address << 8 | index] = raw;
    notifyListeners();
  }

  @override
  void setEq(int address, int index, int raw) {
    eqWrites.add((address, index, raw));
    super.setEq(address, index, raw);
  }
}

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  final android = TargetPlatformVariant.only(TargetPlatform.android);
  const output = Adi2Addr.ph34;
  late _Controller ctrl;
  late AppLanguage previousLanguage;

  setUp(() async {
    previousLanguage = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    ctrl = _Controller();
    ctrl.values[(output + 1) << 8 | EqIdx2.btEnable] = 1;
    for (final band in eqBands.where((b) => b.isBassTreble)) {
      ctrl.values[(output + 1) << 8 | band.gainIdx] = 0;
    }
    ctrl.values[output << 8 | OutIdx.balance] = 0;
  });

  tearDown(() {
    ctrl.dispose();
    AppLang.instance.language = previousLanguage;
  });

  Finder keyed(String key) => find.byKey(ValueKey(key));
  Slider slider(WidgetTester tester, String name) =>
      tester.widget<Slider>(keyed('$name-slider'));

  Future<void> show(
    WidgetTester tester, {
    EasyLayout? layout,
    Size size = const Size(900, 700),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: OutputsPage(ctrl: ctrl, easyLayout: layout),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> closeSheet(WidgetTester tester) async {
    if (hostHasInterface && AppSettings.instance.desktopDesign) {
      final popup = keyed('desktop-popup');
      expect(popup, findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.tap(
        find.descendant(of: popup, matching: find.byTooltip('Schließen')),
      );
    } else {
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('Host: one shared desktop capability', (tester) async {
    expect(hostHasInterface, isTrue);
    expect(easyDesktopPointer, hostHasInterface);
  }, variant: macOS);

  testWidgets(
    'Host: vertical tone drag is throttled and sends its final gain',
    (tester) async {
      await show(tester);
      final band = eqBands[5];
      final finder = keyed('Bass-slider');
      expect(slider(tester, 'Bass').min, eqGainMinRaw.toDouble());
      expect(slider(tester, 'Bass').max, eqGainMaxRaw.toDouble());
      expect(slider(tester, 'Bass').divisions, eqGainMaxRaw - eqGainMinRaw);
      final mouse = await tester.startGesture(
        tester.getCenter(finder),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 30));
      await mouse.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 29));
      expect(ctrl.eqWrites, isEmpty);
      final local = slider(tester, 'Bass').value.round();
      expect(local, lessThan(0));
      expect(tester.widget<Text>(keyed('Bass-value')).data, fmtGain(local));
      await tester.pump(const Duration(milliseconds: 1));
      expect(ctrl.eqWrites, [(output + 1, band.gainIdx, local)]);
      await mouse.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 5));
      final end = slider(tester, 'Bass').value.round();
      await mouse.up();
      await tester.pump();
      expect(ctrl.eqWrites, [
        (output + 1, band.gainIdx, local),
        (output + 1, band.gainIdx, end),
      ]);
      expect(ctrl.eqValue(output + 1, band.gainIdx), end);
      // Nach dem Loslassen bleibt der Fader auf dem Ziel stehen, auch wenn
      // das Gerät (Schutzrampe) noch nicht dort ist: kein Zurückspringen.
      expect(slider(tester, 'Bass').value, end);
      expect(tester.widget<Text>(keyed('Bass-value')).data, fmtGain(end));
      await tester.pump(const Duration(milliseconds: 150));
      expect(ctrl.eqWrites, hasLength(2));
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Host: disabled tone sliders never write, labels still open', (
    tester,
  ) async {
    ctrl.set(output + 1, EqIdx2.btEnable, 0);
    ctrl.writes.clear();
    await show(tester);
    for (final name in ['Bass', 'Treble']) {
      expect(slider(tester, name).onChanged, isNull);
      expect(slider(tester, name).onChangeEnd, isNull);
      await tester.drag(keyed('$name-slider'), const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 120));
      expect(ctrl.eqWrites, isEmpty);
      expect(ctrl.writes, isEmpty);
      await tester.tap(keyed('$name-settings'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      final controls = tester.widget<EqBandControls>(
        find.byType(EqBandControls),
      );
      expect(controls.bassTrebleEnabled, isFalse);
      expect(controls.band, name == 'Bass' ? 5 : 6);
      await closeSheet(tester);
    }
  }, variant: macOS);

  testWidgets('Host: a tone lock cancels a pending drag write', (tester) async {
    await show(tester);
    final mouse = await tester.startGesture(
      tester.getCenter(keyed('Bass-slider')),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 20));
    ctrl.set(output + 1, EqIdx2.btEnable, 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await mouse.up();
    await tester.pump();
    expect(ctrl.eqWrites, isEmpty);
    expect(ctrl.writes, [(output + 1, EqIdx2.btEnable, 0)]);
  }, variant: macOS);

  testWidgets('Host: balance drag writes, right and double click center it', (
    tester,
  ) async {
    await show(tester);
    await tester.drag(
      keyed('Balance-slider'),
      const Offset(-40, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(ctrl.writes.last.$1, output);
    expect(ctrl.writes.last.$2, OutIdx.balance);
    expect(ctrl.writes.last.$3, lessThan(0));
    expect(slider(tester, 'Balance').value, ctrl.writes.last.$3.toDouble());
    await tester.tap(
      keyed('Balance-slider'),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(ctrl.writes.last, (output, OutIdx.balance, 0));
    ctrl.set(output, OutIdx.balance, -25);
    await tester.pump();
    final area = find
        .ancestor(
          of: keyed('Balance-slider'),
          matching: find.byWidgetPredicate(
            (w) => w is GestureDetector && w.onDoubleTap != null,
          ),
        )
        .first;
    // The blank margin is part of the reset area, outside the thumb/track.
    final position = tester.getTopLeft(area) + const Offset(2, 2);
    await tester.tapAt(position, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(position, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(ctrl.writes.last, (output, OutIdx.balance, 0));
  }, variant: macOS);

  testWidgets('Host: local balance value ends at the controller value', (
    tester,
  ) async {
    ctrl.echo = false;
    await show(tester);
    slider(tester, 'Balance').onChanged!(-20);
    await tester.pump(const Duration(milliseconds: 30));
    expect(
      tester.widget<Text>(keyed('Balance-value')).data,
      formatBalance(-20),
    );
    expect(ctrl.writes, isEmpty);
    slider(tester, 'Balance').onChanged!(-30);
    await tester.pump(const Duration(milliseconds: 30));
    expect(ctrl.writes, [(output, OutIdx.balance, -30)]);
    slider(tester, 'Balance').onChangeEnd!(-30);
    await tester.pump();
    expect(ctrl.writes.last, (output, OutIdx.balance, -30));
    expect(tester.widget<Text>(keyed('Balance-value')).data, formatBalance(0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(ctrl.writes, hasLength(2));
  }, variant: macOS);

  testWidgets('Host: reconnect cancels pending slider writes', (tester) async {
    await show(tester);
    slider(tester, 'Balance').onChanged!(-10);
    await tester.pump(const Duration(milliseconds: 20));
    ctrl.reconnect();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(ctrl.writes, isEmpty);
    expect(slider(tester, 'Balance').onChanged, isNull);
  }, variant: macOS);

  testWidgets('Host: disabled Phones click opens settings in both views', (
    tester,
  ) async {
    ctrl.set(Adi2Addr.device, 8, 0);
    ctrl.writes.clear();
    await show(tester);
    await tester.tap(find.text('Phones 1/2'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text(tr('Kopfhörer-Ausgänge')), findsOneWidget);
    expect(ctrl.writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await show(
      tester,
      layout: EasyLayout(
        tiles: [const EasyTile(type: EasyTileType.outputSelect)],
      ),
    );
    await tester.tap(
      keyed('easy-segment-0-${Adi2Addr.ph12}'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text(tr('Kopfhörer-Ausgänge')), findsOneWidget);
    expect(ctrl.writes, isEmpty);
  }, variant: macOS);

  testWidgets(
    'Host: tone labels open, mute click toggles and right click opens',
    (tester) async {
      await show(tester);
      for (final name in ['Bass', 'Treble']) {
        await tester.tap(
          keyed('$name-settings'),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(find.byType(EqBandControls), findsOneWidget);
        await closeSheet(tester);
      }
      final mute = find.descendant(
        of: keyed('output-function-keys'),
        matching: find.text(tr('Mute')),
      );
      final before = ctrl.valueOr(output, OutIdx.mute, 0);
      await tester.tap(mute, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(ctrl.writes, [(output, OutIdx.mute, before == 0 ? 1 : 0)]);
      // Ein realer zweiter Klick folgt nicht im selben Frame.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
        mute,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text(tr('Mute und Umschalten')), findsOneWidget);
      expect(ctrl.writes, hasLength(1));
    },
    variant: macOS,
  );

  for (final platform in [macOS, android]) {
    testWidgets('Custom: locked tones are dimmed and cannot step or repeat', (
      tester,
    ) async {
      ctrl.set(output + 1, EqIdx2.btEnable, 0);
      ctrl.writes.clear();
      await show(
        tester,
        layout: EasyLayout(
          tiles: [
            const EasyTile(type: EasyTileType.bass),
            const EasyTile(type: EasyTileType.treble),
          ],
        ),
      );
      for (var i = 0; i < 2; i++) {
        final opacity = find.descendant(
          of: keyed('easy-tile-$i'),
          matching: find.byType(Opacity),
        );
        expect(tester.widget<Opacity>(opacity).opacity, 0.45);
        if (hostHasInterface) {
          // Host: Slider wie in der Hauptansicht, gesperrt.
          final slider = find.byKey(ValueKey('easy-$i-slider'));
          expect(tester.widget<Slider>(slider).onChanged, isNull);
          await tester.drag(slider, const Offset(0, 40));
          await tester.pump(const Duration(milliseconds: 120));
        } else {
          for (final direction in ['plus', 'minus']) {
            final button = keyed('easy-step-$i-$direction');
            expect(tester.widget<InkWell>(button).onTap, isNull);
            await tester.tap(button);
            await tester.longPress(button);
            await tester.pump(const Duration(milliseconds: 800));
          }
        }
        expect(ctrl.eqWrites, isEmpty);
        expect(ctrl.writes, isEmpty);
        if (hostHasInterface) {
          await tester.tap(
            keyed('easy-more-$i'),
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(keyed('easy-step-$i-value'));
        }
        await tester.pumpAndSettle();
        expect(find.byType(EqBandControls), findsOneWidget);
        await closeSheet(tester);
      }
    }, variant: platform);
  }

  testWidgets('Custom: host shows sliders for bass, treble and balance', (
    tester,
  ) async {
    await show(
      tester,
      layout: EasyLayout(
        tiles: [
          const EasyTile(type: EasyTileType.bass),
          const EasyTile(type: EasyTileType.treble),
          const EasyTile(type: EasyTileType.balance),
        ],
      ),
    );
    for (var i = 0; i < 3; i++) {
      expect(find.byKey(ValueKey('easy-$i-slider')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('easy-step-0-plus')), findsNothing);
    await tester.drag(
      find.byKey(const ValueKey('easy-2-slider')),
      const Offset(-60, 0),
    );
    await tester.pumpAndSettle();
    expect(ctrl.writes.last.$2, OutIdx.balance);
    expect(ctrl.writes.last.$3, lessThan(0));
  }, variant: macOS);

  for (final size in [
    const Size(600, 440),
    const Size(600, 360),
    const Size(480, 360),
    const Size(900, 700),
  ]) {
    testWidgets('Host: sliders fit small windows $size and keep color IDs', (
      tester,
    ) async {
      await show(tester, size: size);
      for (final name in ['Bass', 'Treble', 'Balance']) {
        expect(keyed('$name-slider'), findsOneWidget);
        final tile = tester.getRect(keyed('$name-tile'));
        final control = tester.getRect(keyed('$name-slider'));
        expect(tile.contains(control.center), isTrue);
        if (name != 'Balance') {
          expect(tile.width, greaterThanOrEqualTo(60));
        }
      }
      // Ref Level und DA-Filter oben nebeneinander, Bass | Ring | Treble,
      // Balance über die ganze Breite darunter.
      final bass = tester.getRect(keyed('Bass-tile'));
      final treble = tester.getRect(keyed('Treble-tile'));
      final balance = tester.getRect(keyed('Balance-tile'));
      for (final key in ['output-ref-level', 'output-da-filter']) {
        final button = find.byKey(ValueKey(key));
        if (button.evaluate().isEmpty) continue;
        expect(tester.getRect(button).bottom, lessThan(bass.top));
      }
      expect(bass.height, closeTo(treble.height, 0.5));
      expect(balance.top, greaterThan(bass.bottom));
      expect(balance.left, lessThanOrEqualTo(bass.left));
      expect(balance.right, greaterThanOrEqualTo(treble.right));
      final ids = tester
          .widgetList<MainViewControlSurface>(
            find.byType(MainViewControlSurface),
          )
          .map((s) => s.id);
      expect(
        ids,
        containsAll([
          MainViewControl.bass,
          MainViewControl.treble,
          MainViewControl.balance,
        ]),
      );
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  testWidgets('Android: main view retains steppers and touch-only labels', (
    tester,
  ) async {
    await show(tester, size: const Size(360, 740));
    expect(easyDesktopPointer, isFalse);
    expect(keyed('Bass-plus'), findsOneWidget);
    expect(keyed('Treble-plus'), findsOneWidget);
    expect(keyed('Balance-plus'), findsOneWidget);
    expect(keyed('Bass-slider'), findsNothing);
    expect(keyed('Treble-slider'), findsNothing);
    expect(keyed('Balance-slider'), findsNothing);
    await tester.tap(keyed('Bass-settings'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    final gain = ctrl.eqValue(output + 1, eqBands[5].gainIdx) ?? 0;
    ctrl.set(output + 1, EqIdx2.btEnable, 0);
    ctrl.writes.clear();
    await tester.pump();
    await tester.tap(keyed('Bass-plus'));
    await tester.longPress(keyed('Bass-minus'));
    await tester.pump(const Duration(milliseconds: 800));
    expect(ctrl.eqWrites, isEmpty);
    expect(ctrl.writes, isEmpty);
    expect(ctrl.eqValue(output + 1, eqBands[5].gainIdx), gain);
    await tester.longPress(keyed('Bass-settings'));
    await tester.pumpAndSettle();
    expect(find.byType(EqBandControls), findsOneWidget);
  }, variant: android);
}
