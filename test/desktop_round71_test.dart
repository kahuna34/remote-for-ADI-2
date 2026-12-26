import 'dart:async';
import 'dart:io';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/desktop/desktop_device_choice.dart';
import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:adi2_remote/ui/eq_page.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_pump.dart';
import 'support/desktop_typography.dart';

class _Midi implements MidiCommand {
  @override
  Future<List<MidiDevice>> get devices async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Host extends HostClient {
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {}
}

class _Device extends Adi2Controller {
  _Device() : super(midi: _Midi(), host: _Host()) {
    state = ConnState.connected;
    model = Adi2Model.dac;
    selectedOutput = Adi2Addr.line;
  }
  final defaults = offlineDefaults(Adi2Variant.dac);
  int leaves = 0, selections = 0;
  bool? entryPresentOnLeave;
  Completer<void>? leaveGate;
  @override
  bool get embeddedHost => true;
  @override
  bool get usesLocalHost => true;
  @override
  int? value(int a, int i) => super.value(a, i) ?? defaults[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) => value(a, i);
  @override
  Future<void> leaveOffline() async {
    leaves++;
    entryPresentOnLeave = demoDevices.containsKey(selectedDemoDevice);
    if (leaveGate != null) await leaveGate!.future;
    await super.leaveOffline();
  }

  @override
  Future<void> selectDemoDevice(String id) async {
    selections++;
    await super.selectDemoDevice(id);
  }
}

Finder key(String name) => find.byKey(ValueKey(name));

Future<void> wheel(WidgetTester tester, double dy) => tester.sendEventToBinding(
  PointerScrollEvent(
    position: const Offset(100, 100),
    scrollDelta: Offset(0, dy),
  ),
);

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  late Directory directory;
  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(true);
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round71_');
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

  void testDeviceWidgets(
    String description,
    Future<void> Function(WidgetTester, _Device, NowPlaying) body,
  ) {
    testWidgets(description, (tester) async {
      final c = _Device();
      final np = NowPlaying(hostOnly: true);
      try {
        await body(tester, c, np);
      } finally {
        // addTearDown runs after Flutter's pending-timer check. Unmount first,
        // then dispose test-owned resources while still inside the test body.
        try {
          await tester.pumpWidget(const SizedBox());
        } finally {
          c.dispose();
          np.dispose();
        }
      }
    }, variant: desktop);
  }

  test('Wheel raise limits on both sides of every volume boundary', () {
    for (final (raw, expected) in [
      (-900, 200),
      (-501, 200),
      (-500, 120),
      (-499, 120),
      (-301, 120),
      (-300, 60),
      (-299, 60),
      (-151, 60),
      (-150, 30),
      (-149, 30),
      (0, 30),
      (60, 30),
    ]) {
      expect(desktopWheelRaiseLimit(raw), expected, reason: '$raw / 10 dB');
    }
  });

  testWidgets('Wheel freezes callback budget until 300 ms without events', (
    tester,
  ) async {
    var reads = 0, limit = 2;
    final steps = <int>[];
    late StateSetter refresh;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            refresh = setState;
            return DesktopScrollStepper(
              maxUpSteps: 99,
              maxUpStepsAtStart: () {
                reads++;
                return limit;
              },
              onStep: steps.add,
              child: const SizedBox.expand(),
            );
          },
        ),
      ),
    );
    await wheel(tester, 120);
    expect(reads, 0, reason: 'Attenuation does not query the upward budget');
    await wheel(tester, -10);
    expect(reads, 0, reason: 'A fraction is not yet a step');
    await wheel(tester, -10);
    expect(reads, 1);
    expect(steps, [-1, 1]);
    refresh(() => limit = 4);
    await tester.pump();
    await wheel(tester, -120); // Accelerated, but only one budget step left.
    expect(steps, [-1, 1, 1]);
    await wheel(tester, 120);
    await wheel(tester, -120);
    expect(
      reads,
      1,
      reason: 'Rebuild and reversal preserve the initial budget',
    );
    expect(steps, [-1, 1, 1, -1]);
    await tester.pump(const Duration(milliseconds: 299));
    await wheel(tester, -120);
    expect(reads, 1);
    expect(steps.where((s) => s > 0), hasLength(2));
    await tester.pump(const Duration(milliseconds: 300));
    await wheel(tester, -120);
    expect(reads, 2);
    expect(steps.where((s) => s > 0), hasLength(3));
    await wheel(tester, -120);
    expect(steps.where((s) => s > 0), hasLength(6));
    await wheel(tester, -120);
    expect(steps.where((s) => s > 0), hasLength(6));
    for (var i = 0; i < 10; i++) {
      await wheel(tester, 120);
    }
    expect(steps.where((s) => s < 0).length, greaterThan(10));
    expect(reads, 2);
    await tester.pumpWidget(const SizedBox());
  }, variant: desktop);

  for (final (rawStart, budget) in [
    (-501, 200),
    (-500, 120),
    (-300, 60),
    (-150, 30),
  ]) {
    testWidgets(
      'Accelerated wheel at $rawStart keeps its starting $budget steps',
      (tester) async {
        var raw = rawStart;
        await tester.pumpWidget(
          MaterialApp(
            home: DesktopScrollStepper(
              maxUpStepsAtStart: () => desktopWheelRaiseLimit(raw),
              onStep: (d) => raw += d,
              child: const SizedBox.expand(),
            ),
          ),
        );
        for (var i = 0; i < 100; i++) {
          await wheel(tester, -120);
        }
        expect(raw, rawStart + budget);
        await tester.pump(const Duration(milliseconds: 300));
        await wheel(tester, -120);
        expect(raw, rawStart + budget + 1);
        await tester.pumpWidget(const SizedBox());
      },
      variant: desktop,
    );
  }

  testDeviceWidgets(
    'Undo/redo use 18 px icons, keep geometry and history behavior',
    (tester, c, np) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      await c.startOffline(Adi2Variant.dac);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: EqPage(
              ctrl: c,
              channelAddr: Adi2Addr.line,
              title: 'EQ',
              desktop: true,
            ),
          ),
        ),
      );
      await pumpDesktopIo(tester);
      final history = c.eqHistory(Adi2Addr.line);
      for (final (name, data) in [
        ('undo', Icons.undo_rounded),
        ('redo', Icons.redo_rounded),
      ]) {
        final button = tester.widget<IconButton>(key('desktop-eq-$name'));
        final icon = button.icon as Icon;
        expect(icon.icon, data);
        expect(icon.size, 18);
        expect(icon.color, Palette.muted);
        expect(tester.getSize(key('desktop-eq-$name')), const Size(28, 28));
        expect(
          button.tooltip,
          tr(name == 'undo' ? 'Rückgängig' : 'Wiederholen'),
        );
        expect(button.onPressed, isNull);
      }
      final before = c.value(Adi2Addr.lineEqL, EqIdx2.enable);
      history.change(
        () => c.set(Adi2Addr.lineEqL, EqIdx2.enable, before == 1 ? 0 : 1),
      );
      await tester.pump();
      expect(
        (tester.widget<IconButton>(key('desktop-eq-undo')).icon as Icon).color,
        Palette.text,
      );
      await tester.tap(key('desktop-eq-undo'));
      await tester.pump();
      expect(c.value(Adi2Addr.lineEqL, EqIdx2.enable), before);
      expect(
        tester.widget<IconButton>(key('desktop-eq-redo')).onPressed,
        isNotNull,
      );
      await tester.tap(key('desktop-eq-redo'));
      await tester.pump();
      expect(c.value(Adi2Addr.lineEqL, EqIdx2.enable), before == 1 ? 0 : 1);
      expect(tester.takeException(), isNull);
    },
  );

  Future<void> showHome(WidgetTester tester, _Device c, NowPlaying np) async {
    // Deliberately omit DesktopCompactScale: test actual 1300/1450 px constraints.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: DesktopHostActions(
          clientCount: 2,
          onPair: () {},
          devices: const [DesktopHostDevice(id: 'real', label: 'Real device')],
          selectedDevice: 'real',
          onSelectDevice: (_) async {},
          child: HomePage(ctrl: c, np: np, updatesReady: false),
        ),
      ),
    );
    await pumpDesktopIo(tester);
  }

  for (final language in AppLanguage.values) {
    for (final demo in [false, true]) {
      for (final width in [1300.0, 1450.0]) {
        testDeviceWidgets('Header at $width px, demo=$demo, $language', (
          tester,
          c,
          np,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 900);
          addTearDown(tester.view.reset);
          AppLang.instance.language = language;
          if (demo) await c.startOffline(Adi2Variant.dac);
          await showHome(tester, c, np);
          expect(
            tester.getSize(key('desktop-header')).height,
            width == 1450 ? 82 : 128,
          );
          expect(
            key('desktop-demo-exit'),
            demo ? findsOneWidget : findsNothing,
          );
          if (demo) {
            final button = tester.widget<FilledButton>(
              key('desktop-demo-exit'),
            );
            expect(button.style!.backgroundColor!.resolve({}), Palette.red);
            expect(button.style!.foregroundColor!.resolve({}), Colors.white);
            expect(
              find.descendant(
                of: key('desktop-demo-exit'),
                matching: find.text(tr('Beenden')),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: key('desktop-demo-exit'),
                matching: find.byIcon(Icons.logout),
              ),
              findsOneWidget,
            );
            expect(tester.getSize(key('desktop-demo-exit')).height, 28);
            expect(
              tester.getRect(key('desktop-demo-exit')).left -
                  tester.getRect(key('desktop-settings')).right,
              8,
            );
          }
          final header = tester.getRect(key('desktop-header'));
          for (final item in [
            'desktop-settings',
            'desktop-pair-client',
            'desktop-signal-info',
            'desktop-player',
          ]) {
            final rect = tester.getRect(key(item));
            expect(
              header.inflate(.01).contains(rect.topLeft),
              isTrue,
              reason: item,
            );
            expect(
              header.inflate(.01).contains(rect.bottomRight),
              isTrue,
              reason: item,
            );
          }
          expect(tester.takeException(), isNull);
          if (demo && width == 1450 && language == AppLanguage.de) {
            await tester.tap(key('desktop-demo-exit'));
            await tester.pumpAndSettle();
            expect(c.leaves, 1);
            expect(c.offline, isFalse);
          }
        });
      }
    }
  }

  for (final demo in [false, true]) {
    testDeviceWidgets('Demo menu offers exit only while active: $demo', (
      tester,
      c,
      np,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1450, 900);
      addTearDown(tester.view.reset);
      if (demo) await c.startOffline(Adi2Variant.dac);
      await showHome(tester, c, np);
      await tester.tap(key('desktop-demo-button'));
      await tester.pumpAndSettle();
      expect(key('desktop-demo-ADI-2/4 Pro SE'), findsOneWidget);
      expect(
        key('desktop-demo-exit-menu'),
        demo ? findsOneWidget : findsNothing,
      );
      expect(
        find.text(tr('Demo beenden')),
        demo ? findsOneWidget : findsNothing,
      );
      expect(
        find.byType(PopupMenuDivider),
        demo ? findsOneWidget : findsNothing,
      );
      if (demo) {
        await tester.tap(key('desktop-demo-exit-menu'));
        await tester.pumpAndSettle();
        expect(c.leaves, 1);
        expect(c.offline, isFalse);
        expect(key('desktop-demo-exit-menu'), findsNothing);
      } else {
        await tester.tap(key('desktop-demo-ADI-2/4 Pro SE'));
        await tester.pumpAndSettle();
        expect(c.offline, isTrue);
        expect(c.variant, Adi2Variant.pro4se);
        expect(c.leaves, 0);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final local in [false, true]) {
    for (final active in [false, true]) {
      testDeviceWidgets(
        'Remove demo in ${local ? 'local list' : 'shared choice'}, active=$active',
        (tester, c, np) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1440, 900);
          addTearDown(tester.view.reset);
          await c.startOffline(Adi2Variant.dac, label: 'My DAC');
          c.demoDevices['demo:pro'] = (Adi2Variant.pro, 'My Pro');
          if (!active) await c.startOffline(Adi2Variant.pro, label: 'My Pro');
          var hostSelections = 0;
          final chooser = Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (context, _) => SizedBox(
                width: 260,
                child: DesktopDeviceChoice(
                  local: local,
                  controller: c,
                  child: const Text('Device'),
                ),
              ),
            ),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: local
                  ? DesktopHostActions(
                      clientCount: 0,
                      onPair: null,
                      devices: const [
                        DesktopHostDevice(id: 'real', label: 'Real device'),
                      ],
                      onSelectDevice: (_) async {
                        hostSelections++;
                      },
                      child: chooser,
                    )
                  : chooser,
            ),
          );
          final before = Map.of(c.demoDevices);
          final selected = c.selectedDemoDevice;
          await tester.tap(key('desktop-device-menu-button'));
          await tester.pumpAndSettle();
          await tester.tap(key('desktop-demo-remove-demo:dac'));
          await tester.pumpAndSettle();
          expect(find.text(tr('Demo-Gerät entfernen?')), findsOneWidget);
          expect(
            find.text(
              trf(
                '„{name}“ wird aus der Geräteauswahl entfernt. Vorbereitete Einstellungen bleiben gespeichert.',
                {'name': 'My DAC'},
              ),
            ),
            findsOneWidget,
          );
          await tester.tap(find.text(tr('Abbrechen')));
          await tester.pumpAndSettle();
          expect(c.demoDevices, before);
          expect(c.selectedDemoDevice, selected);
          expect(c.leaves, 0);
          expect(key('desktop-demo-remove-demo:dac'), findsOneWidget);
          await tester.tap(key('desktop-demo-remove-demo:dac'));
          await tester.pumpAndSettle();
          c.leaveGate = Completer<void>();
          await tester.tap(find.text(tr('Entfernen')));
          await tester.pumpAndSettle();
          if (active) {
            expect(c.leaves, 1);
            expect(c.entryPresentOnLeave, isTrue);
            expect(
              c.demoDevices.containsKey('demo:dac'),
              isTrue,
              reason: 'Removal waits for leaveOffline to finish',
            );
          }
          c.leaveGate!.complete();
          await tester.pumpAndSettle();
          expect(c.demoDevices.containsKey('demo:dac'), isFalse);
          expect(c.offline, !active);
          expect(c.leaves, active ? 1 : 0);
          if (!active) expect(c.selectedDemoDevice, selected);
          expect(c.selections, 0);
          expect(hostSelections, 0);
          expect(
            find.byType(ListTile),
            findsNothing,
            reason: 'Chooser closes after removal',
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testDeviceWidgets(
    'Removing active demo preserves saved settings, presets and setups',
    (tester, c, np) async {
      await c.startOffline(Adi2Variant.dac);
      c.set(Adi2Addr.line, OutIdx.balance, 7);
      await c.storeEqPresetData(0, {4: -10}, {}, false, 'Prepared EQ');
      await c.saveSetup(1);
      await c.renameSetup(1, 'Prepared setup');
      await c.saveOfflineState();
      final prefs = await SharedPreferences.getInstance();
      final saved = {
        for (final name in [
          'offline_dac',
          'offline_presets_dac',
          'offline_setups_dac',
        ])
          name: prefs.getString(name),
      };
      expect(saved.values, everyElement(isNotNull));
      await c.removeDemoDevice('demo:dac');
      expect(c.offline, isFalse);
      expect(c.demoDevices, isEmpty);
      for (final e in saved.entries) {
        expect(prefs.getString(e.key), e.value);
      }
      await c.startOffline(Adi2Variant.dac);
      expect(c.value(Adi2Addr.line, OutIdx.balance), 7);
      expect(c.isPresetPrepared(0), isTrue);
      expect(c.isSetupPrepared(1), isTrue);
    },
  );
}
