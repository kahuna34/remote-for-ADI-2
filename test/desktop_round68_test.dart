// Also runnable with flutter test --platform chrome.
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/backup.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_editor_apply.dart';
import 'package:adi2_remote/eq/eq_editor_buffer.dart';
import 'package:adi2_remote/eq/eq_library.dart';
import 'package:adi2_remote/eq/eq_math.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/eq_page.dart';
import 'package:adi2_remote/ui/setups_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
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
  _Device() : super(host: _Host()) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
  }
  final values = offlineDefaults(Adi2Variant.pro4se);
  final writes = <(int, int, int)>[];
  final loads = <(int, int)>[];
  String serial = '100';
  @override
  String get deviceSerial => serial;
  @override
  Adi2Variant get variant => Adi2Variant.pro4se;
  @override
  bool get viaHost => true;
  @override
  int? value(int a, int i) => values[a << 8 | i];
  @override
  int valueOr(int a, int i, int fallback) => value(a, i) ?? fallback;
  @override
  int? eqValue(int a, int i) => value(a, i);
  @override
  void set(int a, int i, int raw) {
    writes.add((a, i, raw));
    values[a << 8 | i] = raw;
    notifyListeners();
  }

  @override
  void setEq(int a, int i, int raw) => set(a, i, raw);
  @override
  List<EqPresetData> get eqPresets => [
    for (var slot = 0; slot < 20; slot++)
      EqPresetData(
        number: slot,
        name: 'Preset $slot',
        empty: false,
        dual: false,
        left: {4: -slot - 2},
        right: {},
      ),
  ];
  @override
  Future<void> loadEqPreset(int left, int select) async {
    loads.add((left, select));
    setEq(left, 4, -select);
    set(left, EqIdx2.presetSelect, select);
  }
}

Finder key(String name) => find.byKey(ValueKey(name));
Finder cell(String parameter, [int band = 0]) =>
    key('desktop-eq-$band-$parameter');
Finder step(String parameter, IconData icon, [int band = 0]) => find.descendant(
  of: cell(parameter, band),
  matching: find.widgetWithIcon(IconButton, icon),
);

Future<void> chord(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey letter, {
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(modifier);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(letter);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadDesktopFonts);
  late _Device device;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(true);
    await AppSettings.instance.setAutoFullscreenEq(false);
    await AppSettings.instance.setBrowserInterface(BrowserInterface.desktop);
    AppLang.instance.language = AppLanguage.en;
    device = _Device();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => null,
        );
  });
  tearDown(() {
    device.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
  });

  Future<void> show(
    WidgetTester tester, {
    bool workspace = false,
    bool fullscreen = false,
    Size size = const Size(1440, 900),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        builder: (context, child) =>
            DesktopCompactScale(preferDesktop: true, child: child!),
        home: Scaffold(
          body: workspace
              ? SetupsPage(ctrl: device, desktopEq: true)
              : Center(
                  child: SizedBox(
                    width: fullscreen ? 1400 : 650,
                    height: fullscreen ? 850 : 700,
                    child: EqPage(
                      ctrl: device,
                      channelAddr: Adi2Addr.line,
                      title: 'Line',
                      embedded: true,
                      desktop: true,
                      desktopFullscreen: fullscreen,
                    ),
                  ),
                ),
        ),
      ),
    );
    if (workspace) {
      await pumpDesktopIo(tester);
    } else {
      await tester.pumpAndSettle();
    }
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  for (final size in [const Size(640, 560), const Size(1440, 900)]) {
    for (final fullscreen in [false, true]) {
      testWidgets('Round 68 hitboxes fill fields $size/fullscreen=$fullscreen', (
        tester,
      ) async {
        await show(tester, size: size, fullscreen: fullscreen);
        for (var band = 0; band < 7; band++) {
          for (final parameter in ['Freq', 'Gain', 'Q']) {
            for (final icon in [Icons.remove, Icons.add]) {
              final button = step(parameter, icon, band);
              final size = tester.getSize(button);
              expect(size.width, greaterThanOrEqualTo(28));
              expect(size.height, tester.getSize(cell(parameter, band)).height);
              expect(
                tester.getCenter(button).dy,
                closeTo(tester.getCenter(cell(parameter, band)).dy, .01),
              );
              expect(
                tester
                    .widget<Icon>(
                      find.descendant(of: button, matching: find.byType(Icon)),
                    )
                    .size,
                12,
              );
            }
          }
        }
        // Hit the field's border corners, away from the unchanged 12px symbol.
        final plus = step('Gain', Icons.add);
        final field = tester.getRect(cell('Gain'));
        await tester.tapAt(
          Offset(tester.getRect(plus).right - .5, field.top + .5),
        );
        await tester.pumpAndSettle();
        expect(device.writes.last, (4, 4, 1));
        final minus = step('Gain', Icons.remove);
        await tester.tapAt(
          Offset(tester.getRect(minus).left + .5, field.bottom - .5),
        );
        await tester.pumpAndSettle();
        expect(device.writes.last, (4, 4, 0));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'Round 68 focus selects all; Enter applies and Escape discards',
    (tester) async {
      await show(tester);
      for (final parameter in ['Freq', 'Gain', 'Q']) {
        await tester.tap(cell(parameter));
        await tester.pumpAndSettle();
        final editable = tester.widget<EditableText>(find.byType(EditableText));
        final all = TextSelection(
          baseOffset: 0,
          extentOffset: editable.controller.text.length,
        );
        expect(editable.controller.selection, all);
        // Re-clicking and returning focus must also select the complete value.
        editable.controller.selection = TextSelection.collapsed(
          offset: editable.controller.text.length,
        );
        await tester.tap(find.byType(TextFormField));
        await tester.pumpAndSettle();
        expect(editable.controller.selection, all);
        editable.focusNode.unfocus();
        await tester.pump();
        editable.controller.selection = TextSelection.collapsed(
          offset: editable.controller.text.length,
        );
        editable.focusNode.requestFocus();
        await tester.pumpAndSettle();
        expect(editable.controller.selection, all);
        final before = device.writes.length;
        // Simulate the first typed character replacing the selected text.
        final value = editable.controller.value;
        final replacement = value.text.replaceRange(
          value.selection.start,
          value.selection.end,
          '2',
        );
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: replacement,
            selection: TextSelection.collapsed(offset: replacement.length),
          ),
        );
        await tester.pump();
        expect(editable.controller.text, '2');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(EditableText), findsNothing);
        expect(device.writes.length, before);
      }
      await tester.tap(cell('Gain'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '3.5');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(device.writes.last, (4, 4, 7));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets('Round 68 buttons undo/redo and a new edit clears redo', (
    tester,
  ) async {
    await show(tester);
    expect(tester.widget<IconButton>(key('desktop-eq-undo')).onPressed, isNull);
    expect(tester.widget<IconButton>(key('desktop-eq-redo')).onPressed, isNull);
    await tester.tap(step('Gain', Icons.add));
    await tester.pumpAndSettle();
    expect(device.writes.last, (4, 4, 1));
    await tester.tap(key('desktop-eq-undo'));
    await tester.pumpAndSettle();
    expect(device.writes.last, (4, 4, 0));
    await tester.tap(key('desktop-eq-redo'));
    await tester.pumpAndSettle();
    expect(device.writes.last, (4, 4, 1));
    await tester.tap(key('desktop-eq-undo'));
    await tester.pumpAndSettle();
    await tester.tap(step('Q', Icons.add));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(key('desktop-eq-redo')).onPressed, isNull);
  });

  testWidgets('Round 68 a value drag is exactly one history entry', (
    tester,
  ) async {
    await show(tester);
    final before = device.eqValue(4, 4);
    final gesture = await tester.startGesture(tester.getCenter(cell('Gain')));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -48));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 4), isNot(before));
    expect(device.writes.length, greaterThan(1));
    await tester.tap(key('desktop-eq-undo'));
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 4), before);
    expect(device.eqHistory(3).canUndo, isFalse);
    expect(device.eqHistory(3).canRedo, isTrue);
  });

  testWidgets('Round 68 graph drag groups frequency and gain together', (
    tester,
  ) async {
    device.values[4 << 8 | EqIdx2.enable] = 1;
    await show(tester);
    final plot = find.byType(EqPlot);
    final box = tester.renderObject<RenderBox>(plot);
    final rect = Rect.fromLTRB(
      36,
      16,
      box.size.width - 14,
      box.size.height - 26,
    );
    final beforeFreq = device.eqValue(4, 11)!;
    final beforeGain = device.eqValue(4, 10)!;
    final start = box.localToGlobal(
      Offset(
        rect.left + freqToX(beforeFreq.toDouble()) * rect.width,
        rect.center.dy,
      ),
    );
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(24, -20));
    await tester.pump();
    await gesture.moveBy(const Offset(24, -20));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 11), isNot(beforeFreq));
    expect(device.eqValue(4, 10), isNot(beforeGain));
    await tester.tap(key('desktop-eq-undo'));
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 11), beforeFreq);
    expect(device.eqValue(4, 10), beforeGain);
    expect(device.eqHistory(3).canUndo, isFalse);
    await tester.tap(key('desktop-eq-redo'));
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 11), isNot(beforeFreq));
    expect(device.eqValue(4, 10), isNot(beforeGain));
  });

  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('Round 68 shortcuts and text-field exclusion $platform', (
      tester,
    ) async {
      await show(tester);
      final modifier = platform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.tap(step('Gain', Icons.add));
      await tester.pumpAndSettle();
      await chord(tester, modifier, LogicalKeyboardKey.keyZ);
      expect(device.eqValue(4, 4), 0);
      await chord(tester, modifier, LogicalKeyboardKey.keyZ, shift: true);
      expect(device.eqValue(4, 4), 1);
      if (platform != TargetPlatform.macOS) {
        await chord(tester, modifier, LogicalKeyboardKey.keyZ);
        await chord(tester, modifier, LogicalKeyboardKey.keyY);
        expect(device.eqValue(4, 4), 1);
      }
      await tester.tap(cell('Gain'));
      await tester.pumpAndSettle();
      final before = device.writes.length;
      await tester.enterText(find.byType(TextFormField), '2');
      await chord(tester, modifier, LogicalKeyboardKey.keyZ);
      await chord(tester, modifier, LogicalKeyboardKey.keyZ, shift: true);
      expect(device.writes.length, before);
      expect(device.eqValue(4, 4), 1);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('Round 68 preset guard, cancel and undo across preset load', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(key('desktop-preset-1'));
    await tester.pumpAndSettle();
    expect(key('desktop-eq-discard-dialog'), findsNothing);
    expect(device.loads, [(4, 2)]);
    await tester.tap(step('Gain', Icons.add));
    await tester.pumpAndSettle();
    final edited = device.eqValue(4, 4);
    await tester.tap(key('desktop-preset-2'));
    await tester.pumpAndSettle();
    expect(key('desktop-eq-discard-dialog'), findsOneWidget);
    await tester.tap(find.text(tr('Abbrechen')));
    await tester.pumpAndSettle();
    expect(device.loads, [(4, 2)]);
    expect(device.eqValue(4, 4), edited);
    await tester.tap(key('desktop-preset-2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('Laden')));
    await tester.pumpAndSettle();
    expect(device.loads.last, (4, 3));
    expect(device.eqHistory(3).dirty, isFalse);
    await tester.tap(key('desktop-eq-undo'));
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 4), edited);
    expect(device.eqHistory(3).dirty, isTrue);
    await tester.tap(key('desktop-eq-redo'));
    await tester.pumpAndSettle();
    expect(device.eqValue(4, 4), -3);
    expect(device.eqHistory(3).dirty, isFalse);
  });

  testWidgets('Round 68 a device-reported edited preset is already dirty', (
    tester,
  ) async {
    device.values[4 << 8 | EqIdx2.presetSelect] = 1;
    await show(tester);
    await tester.tap(key('desktop-preset-1'));
    await tester.pumpAndSettle();
    expect(key('desktop-eq-discard-dialog'), findsOneWidget);
    await tester.tap(find.text(tr('Abbrechen')));
    await tester.pumpAndSettle();
    expect(device.loads, isEmpty);
  });

  testWidgets(
    'Round 68 workspace slot selection is not an edit; cancel loads nothing',
    (tester) async {
      await show(tester, workspace: true);
      await tester.tap(key('desktop-device-preset-3'));
      await tester.pumpAndSettle();
      expect(device.loads, isEmpty);
      expect(device.eqHistory(3).canUndo, isFalse);
      await tester.tap(key('desktop-device-preset-load'));
      await tester.pumpAndSettle();
      expect(device.loads, [(4, 5)]);
      await tester.tap(step('Gain', Icons.add));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-device-preset-4'));
      await tester.pumpAndSettle();
      expect(key('desktop-eq-discard-dialog'), findsNothing);
      await tester.tap(key('desktop-device-preset-load'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(tr('Abbrechen')));
      await tester.pumpAndSettle();
      expect(device.loads, [(4, 5)]);
      // The load button now has focus outside EqPage, within the workspace.
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      );
      expect(device.eqValue(4, 4), -5);
    },
  );

  testWidgets(
    'Round 68 workspace search keeps text undo separate from EQ undo',
    (tester) async {
      await show(tester, workspace: true);
      await tester.tap(step('Gain', Icons.add));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-eq-tab-personal'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-eq-search-personal'));
      await tester.enterText(key('desktop-eq-search-personal'), 'search');
      final before = device.writes.length;
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      );
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyY,
      );
      expect(device.writes.length, before);
      expect(device.eqValue(4, 4), 1);
      expect(device.eqHistory(3).canUndo, isTrue);
    },
  );

  test(
    'Round 68 histories belong to device and target; app preset is one step',
    () {
      final history = device.eqHistory(3);
      final before = device.eqValue(4, 4);
      final editor = EqEditorBuffer()
        ..loadAppPreset(
          AppEqPreset(
            name: 'App',
            dual: true,
            left: {4: -4, 5: 321, 6: 13, 3: 0, 20: 0},
            right: {4: -8},
          ),
        );
      applyEqEditor(device, 3, editor);
      expect(history.dirty, isFalse);
      expect(history.canUndo, isTrue);
      expect(device.eqHistory(6).canUndo, isFalse);
      device.serial = '200';
      expect(device.eqHistory(3).canUndo, isFalse);
      expect(history.canUndo, isFalse);
      device.serial = '100';
      expect(device.eqHistory(3), same(history));
      history.undo();
      expect(device.eqValue(4, 4), before);
      expect(history.canUndo, isFalse);
      history.redo();
      expect(device.eqValue(4, 4), -4);
      expect(device.eqValue(5, 4), -8);
    },
  );
}
