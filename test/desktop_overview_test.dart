import 'support/desktop_typography.dart';

import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;

import 'support/desktop_pump.dart';

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/header_content.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/desktop/desktop_autostart.dart';
import 'package:adi2_remote/desktop/desktop_windows.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/backup.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/eq/eq_math.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/app_settings_page.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/eq_page.dart';
import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/desktop/desktop_loopback_flow.dart';
import 'package:adi2_remote/ui/desktop/desktop_eq_window.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/protection_page.dart';
import 'package:adi2_remote/ui/responsive_layout.dart';
import 'package:adi2_remote/ui/setups_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  final commands = <String>[];
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {
    if (type == 'player_command') commands.add(payload['command'] as String);
  }
}

/// Device echoes only; writes are recorded at the existing controller API.
/// Safety ramp behavior itself remains covered by the existing guard/EQ tests.
class _Controller extends Adi2Controller {
  _Controller(this.deviceVariant, _Host host)
    : values = offlineDefaults(deviceVariant),
      super(host: host) {
    state = ConnState.connected;
    selectedOutput = deviceVariant.isDac ? Adi2Addr.ph12 : Adi2Addr.ph34;
    for (final output in outputsFor(deviceVariant)) {
      values[output.address << 8 | OutIdx.volume] = -300;
    }
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  final volumeWrites = <(int, int)>[];
  final eqWrites = <(int, int, int)>[];
  final loadedPresets = <(int, int)>[];
  final loadedSetups = <int>[];
  final savedSetups = <int>[];
  final renamedSetups = <(int, String)>[];
  int factoryLoads = 0;
  bool embedded = true, remote = true, local = true;
  @override
  String? get deviceSerial => 'desktop-round-a';
  int limit = 0;
  bool hitLimit = false;
  @override
  bool limitHit(int address) => hitLimit;
  @override
  bool get embeddedHost => embedded;
  @override
  bool get usesLocalHost => local;
  @override
  bool get viaHost => remote;
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int address, int index) => values[address << 8 | index];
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
  void setEq(int address, int index, int raw) {
    eqWrites.add((address, index, raw));
    values[address << 8 | index] = raw;
    notifyListeners();
  }

  @override
  void setVolume(int address, int raw, {bool followLink = true}) {
    volumeWrites.add((address, raw));
    values[address << 8 | OutIdx.volume] = raw;
    notifyListeners();
  }

  @override
  int volumeLimit(int address) => limit;
  @override
  Future<void> loadEqPreset(int leftAddr, int select) async {
    loadedPresets.add((leftAddr, select));
    values[leftAddr << 8 | EqIdx2.presetSelect] = select;
    notifyListeners();
  }

  @override
  List<EqPresetData> get eqPresets => [
    for (var slot = 0; slot < 20; slot++)
      EqPresetData(
        number: slot,
        name: presetName(slot),
        empty: false,
        dual: false,
        left: {4: -2},
      ),
  ];

  @override
  Future<void> loadSetup(int n) async => loadedSetups.add(n);
  @override
  Future<void> saveSetup(int n) async => savedSetups.add(n);
  @override
  Future<void> renameSetup(int n, String name) async {
    renamedSetups.add((n, name));
    names[0x20 + n] = name;
    notifyListeners();
  }

  final resetOutputs = <int>[];
  @override
  void resetEq(int channelAddr) => resetOutputs.add(channelAddr);
  @override
  void loadFactory() => factoryLoads++;
}

class _Windows extends DesktopWindows {
  final active = <AuxiliaryWindow>{};
  final opened = <AuxiliaryWindow>[];
  final closed = <AuxiliaryWindow>[];
  @override
  bool isOpen(AuxiliaryWindow kind) => active.contains(kind);
  @override
  Future<void> open(AuxiliaryWindow kind) async {
    opened.add(kind);
    active.add(kind);
    notifyListeners();
  }

  @override
  Future<void> close(AuxiliaryWindow kind) async {
    closed.add(kind);
    active.remove(kind);
    notifyListeners();
  }
}

class _Analyzer extends AnalyzerController {
  int resets = 0;
  @override
  void resetPeaks() {
    resets++;
    super.resetPeaks();
  }

  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
}

void main() {
  setUpAll(loadDesktopFonts);
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _Host host;
  late _Controller ctrl;
  late NowPlaying np;
  late AppLanguage language;
  late Directory directory;
  var paired = 0;

  Finder key(String name) => find.byKey(ValueKey(name));
  Finder nav(String page) => key('desktop-nav-$page');

  void expectPopupFits(WidgetTester tester) {
    for (final state in tester.stateList<ScrollableState>(
      find.descendant(
        of: key('desktop-popup'),
        matching: find.byType(Scrollable),
      ),
    )) {
      expect(state.position.maxScrollExtent, 0);
    }
    expect(tester.takeException(), isNull);
  }

  // Measure the painted track in window pixels, including the overview's
  // FittedBox/RotatedBox transforms. Slider widget height includes end insets.
  Rect trackRect(WidgetTester tester, Finder slider) {
    final box = tester.renderObject<RenderBox>(slider);
    final theme = SliderTheme.of(tester.element(slider));
    final track = theme.trackShape!.getPreferredRect(
      parentBox: box,
      sliderTheme: theme,
    );
    return MatrixUtils.transformRect(box.getTransformTo(null), track);
  }

  Future<FocusNode> focusCell(WidgetTester tester, Finder cell) async {
    final node = Focus.of(
      tester.element(
        find.descendant(of: cell, matching: find.byType(Semantics)).first,
      ),
    );
    node.requestFocus();
    await tester.pump(); // Focus requests are applied in a microtask.
    expect(node.hasPrimaryFocus, isTrue);
    return node;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setHeaderContent(HeaderContent.none);
    await AppSettings.instance.setAutoFullscreenEq(false);
    language = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('adi2_desktop_overview_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    host = _Host();
    ctrl = _Controller(Adi2Variant.pro, host);
    np = NowPlaying(hostOnly: true);
    paired = 0;
  });
  tearDown(() async {
    ctrl.dispose();
    np.dispose();
    AppLang.instance.language = language;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await directory.delete(recursive: true);
  });

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    bool compactScale = false,
    bool pairingAvailable = true,
    VoidCallback? onQuit,
    DesktopWindows? windows,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
    final app = DesktopHostActions(
      clientCount: 2,
      onQuit: onQuit,
      onPair: pairingAvailable ? () => paired++ : null,
      child: MaterialApp(
        theme: buildTheme(),
        builder: (context, child) => TabletOrientation(
          child: compactScale
              ? DesktopCompactScale(preferDesktop: true, child: child!)
              : child!,
        ),
        home: HomePage(ctrl: ctrl, np: np, updatesReady: false),
      ),
    );
    await tester.pumpWidget(
      windows == null ? app : DesktopWindowScope(windows: windows, child: app),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Round 73b: gear menu uses desktop dropdowns including Linux audio',
    (tester) async {
      host.linuxAudio = {
        'system': 'PipeWire 1.6.2',
        'enabled': true,
        'busy': false,
        'restart': false,
        'selectedRate': 48000,
        'followSpdif': false,
        'spdifRate': 44100,
      };
      await show(tester);
      await tester.tap(key('desktop-settings'));
      await tester.pumpAndSettle();
      final menu = key('desktop-settings-popover');
      expect(
        find.descendant(
          of: menu,
          matching: find.byWidgetPredicate((w) => w is DropdownButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: menu, matching: find.byType(DesktopDropdown<int>)),
        findsNWidgets(2),
      );
      expect(
        find.descendant(
          of: menu,
          matching: find.byType(DesktopDropdown<AppLanguage>),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  for (final platform in [
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    testWidgets('Round 73b: quit host placement on $platform', (tester) async {
      var quits = 0;
      await show(tester, onQuit: () => quits++);
      if (platform == TargetPlatform.linux) {
        expect(key('linux-quit'), findsOneWidget);
        expect(
          find.descendant(
            of: key('desktop-header'),
            matching: key('linux-quit'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: key('linux-quit'),
            matching: find.text('Host beenden'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key('linux-quit'),
            matching: find.byIcon(Icons.power_settings_new),
          ),
          findsOneWidget,
        );
        expect(
          tester.getRect(key('linux-quit')).top,
          greaterThan(tester.getRect(key('desktop-demo-button')).bottom),
        );
        expect(tester.getRect(key('linux-quit')).right, lessThanOrEqualTo(104));
        expect(
          find.byTooltip(
            'Beendet den Host ganz. Fenster schließen blendet ihn nur aus.',
          ),
          findsOneWidget,
        );
        await tester.tap(key('linux-quit'));
        expect(quits, 1);
        await AppSettings.instance.setDesktopDesign(false);
        await tester.pumpAndSettle();
        expect(key('linux-quit'), findsNothing);
        await tester.pumpWidget(
          DesktopHostActions(
            clientCount: 0,
            onPair: null,
            onQuit: () => quits++,
            child: MaterialApp(
              theme: buildTheme(),
              home: AppSettingsPage(ctrl: ctrl, np: np),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: key('linux-quit'),
            matching: find.text('Host beenden'),
          ),
          findsOneWidget,
        );
        await tester.tap(key('linux-quit'));
        expect(quits, 2);
      } else {
        expect(key('linux-quit'), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets(
    'Round 70: Toggle follows device configuration and sends command 63',
    (tester) async {
      await show(tester);
      expect(key('desktop-toggle-outputs'), findsNothing);
      ctrl.values[Adi2Addr.device << 8 | 10] = 2;
      ctrl.notifyListeners();
      await tester.pump();
      await tester.tap(key('desktop-toggle-outputs'));
      expect(
        ctrl.writes,
        contains((Adi2Addr.device, DevIdx.doToggleOutputs, 0)),
      );
      ctrl.values[Adi2Addr.device << 8 | 10] = 0;
      ctrl.notifyListeners();
      await tester.pump();
      expect(key('desktop-toggle-outputs'), findsNothing);
    },
    variant: macOS,
  );

  testWidgets(
    'Round 70: first wheel event selects and edits an unselected fader',
    (tester) async {
      await show(tester);
      expect(ctrl.selectedOutput, Adi2Addr.ph34);
      final fader = key('desktop-volume-slider-${Adi2Addr.line}');
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(fader),
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pump();
      expect(ctrl.selectedOutput, Adi2Addr.line);
      expect(ctrl.volumeWrites, [(Adi2Addr.line, -299)]);
    },
    variant: macOS,
  );

  testWidgets(
    'Desktop volume wheel uses 0.1 dB, clamps and ignores small deltas',
    (tester) async {
      await show(tester);
      const output = Adi2Addr.ph34;
      final fader = key('desktop-volume-slider-$output');
      Future<void> wheel(double delta) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(fader),
            scrollDelta: Offset(0, delta),
          ),
        );
        await tester.pumpAndSettle();
      }

      await wheel(-120);
      expect(ctrl.volumeWrites, [(output, -299)]);
      await wheel(120);
      expect(ctrl.volumeWrites.last, (output, -300));
      await wheel(-3);
      expect(ctrl.volumeWrites, hasLength(2));
      ctrl.values[output << 8 | OutIdx.volume] = 0;
      ctrl.notifyListeners();
      await tester.pump();
      await wheel(-120);
      expect(ctrl.volumeWrites, hasLength(2));
      ctrl.values[output << 8 | OutIdx.volume] = -900;
      ctrl.notifyListeners();
      await tester.pump();
      await wheel(120);
      expect(ctrl.volumeWrites, hasLength(2));
      // The existing per-output safety limit also applies to wheel edits.
      ctrl.limit = -400;
      ctrl.values[output << 8 | OutIdx.volume] = -401;
      ctrl.notifyListeners();
      await tester.pump();
      await wheel(-120);
      expect(ctrl.volumeWrites.last, (output, -400));
      await wheel(-120);
      expect(ctrl.volumeWrites, hasLength(3));
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Desktop tone and balance wheel reuse the throttled setters', (
    tester,
  ) async {
    ctrl.values[(Adi2Addr.ph34 + 1) << 8 | EqIdx2.btEnable] = 1;
    await show(tester);
    for (final (name, address, index, eq) in [
      (
        'desktop-Bass-${Adi2Addr.ph34}',
        Adi2Addr.ph34 + 1,
        eqBands[5].gainIdx,
        true,
      ),
      (
        'desktop-Treble-${Adi2Addr.ph34}',
        Adi2Addr.ph34 + 1,
        eqBands[6].gainIdx,
        true,
      ),
      (
        'desktop-balance-${Adi2Addr.ph34}',
        Adi2Addr.ph34,
        OutIdx.balance,
        false,
      ),
    ]) {
      final slider = key('$name-slider');
      final before = ctrl.value(address, index)!;
      ctrl.writes.clear();
      ctrl.eqWrites.clear();
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(slider),
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pump(const Duration(milliseconds: 59));
      expect(eq ? ctrl.eqWrites : ctrl.writes, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(eq ? ctrl.eqWrites : ctrl.writes, [(address, index, before + 1)]);
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    testWidgets('Round 5 long aligned faders and bounded options at $size', (
      tester,
    ) async {
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        await show(tester, size: size);
        for (final output in outputsFor(ctrl.variant)) {
          final address = output.address;
          final volume = trackRect(
            tester,
            key('desktop-volume-slider-$address'),
          );
          final meterBox = tester.renderObject<RenderBox>(
            key('desktop-meter-$address'),
          );
          final meter = MatrixUtils.transformRect(
            meterBox.getTransformTo(null),
            Offset.zero & meterBox.size,
          );
          // Geräte-Setups stehen auf Nutzerwunsch links unter den Kanälen;
          // die Fader behalten trotzdem eine gut greifbare Mindestlänge.
          if (size.width == 1440) {
            expect(volume.height, greaterThanOrEqualTo(150));
          }
          expect(meter.height, closeTo(volume.height, 2));
          expect(meter.top, closeTo(volume.top, 2));
          expect(meter.bottom, closeTo(volume.bottom, 2));
          for (final tone in ['Bass', 'Treble']) {
            final track = trackRect(
              tester,
              key('desktop-$tone-$address-slider'),
            );
            expect(track.height, closeTo(volume.height, 2));
            expect(track.top, closeTo(volume.top, 2));
          }
          final source = address == Adi2Addr.ph12
              ? key('desktop-follow-source-$address')
              : key('desktop-choice-$address-${OutIdx.source}');
          expect(tester.getBottomLeft(source).dy, lessThan(volume.top));
          expect(
            tester.getTopLeft(key('desktop-ref-level-$address')).dy,
            greaterThan(volume.bottom),
          );
        }
        expect(tester.takeException(), isNull);
      }
    }, variant: macOS);

    testWidgets('Round 4 overview controls and confirmed Clear at $size', (
      tester,
    ) async {
      await show(tester, size: size);
      final panel = key('desktop-eq-panel');
      final title = find.descendant(
        of: panel,
        matching: find.text('Parametric EQ'),
      );
      final enable = key('desktop-eq-enable');
      expect(
        (tester.getCenter(enable).dy - tester.getCenter(title).dy).abs(),
        lessThan(18),
      );
      await tester.tap(enable);
      await tester.pumpAndSettle();
      expect(ctrl.writes.last, (Adi2Addr.ph34 + 1, EqIdx2.enable, 1));
      await tester.tap(key('desktop-eq-clear'));
      await tester.pumpAndSettle();
      expect(find.text('EQ zurücksetzen?'), findsOneWidget);
      expect(ctrl.resetOutputs, isEmpty);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      await tester.pumpAndSettle();
      expect(ctrl.resetOutputs, isEmpty);
      await tester.tap(key('desktop-eq-clear'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
      await tester.pumpAndSettle();
      expect(ctrl.resetOutputs, [Adi2Addr.ph34]);
      final status = key('desktop-options-source-status');
      expect(status, findsNothing);
      expect(key('desktop-filters-${Adi2Addr.ph34}'), findsOneWidget);
      for (final o in outputsFor(ctrl.variant)) {
        final choice = o.address == Adi2Addr.ph12
            ? key('desktop-follow-source-${o.address}')
            : key('desktop-choice-${o.address}-${OutIdx.source}');
        expect(
          find.descendant(
            of: key('desktop-channel-${o.address}'),
            matching: choice,
          ),
          findsOneWidget,
        );
      }
      final mode = key('desktop-analyzer-mode');
      expect(
        find.descendant(of: mode, matching: key('desktop-analyzer-bars')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: mode, matching: key('desktop-analyzer-line')),
        findsOneWidget,
      );
      final analyzer = tester.widget<AnalyzerPanel>(find.byType(AnalyzerPanel));
      await tester.tap(key('desktop-analyzer-line'));
      await tester.pumpAndSettle();
      expect(analyzer.controller!.bars, isFalse);
      await tester.tap(key('desktop-analyzer-bars'));
      await tester.pumpAndSettle();
      expect(analyzer.controller!.bars, isTrue);
      ctrl.set(Adi2Addr.ph34, OutIdx.mute, 1);
      await tester.pumpAndSettle();
      // MUTE-Abzeichen entfällt auf Nutzerwunsch; der rote Mute-Schalter zeigt den Status.
      expect(key('desktop-mute-badge-${Adi2Addr.ph34}'), findsNothing);
      final mute = tester.widget<DesktopToggle>(
        find.byWidgetPredicate(
          (w) => w is DesktopToggle && w.label == 'Mute' && w.value,
        ),
      );
      expect(mute.color, Palette.red);
      expect(tester.takeException(), isNull);
    }, variant: macOS);

    testWidgets('Fullscreen desktop EQ uses raw single steps at $size', (
      tester,
    ) async {
      final addr = Adi2Addr.ph34 + 1;
      final band = eqBands[0];
      ctrl.values[addr << 8 | band.gainIdx] = 0;
      ctrl.values[addr << 8 | band.qIdx] = 10;
      ctrl.values[addr << 8 | band.freqIdx] = 100;
      await show(tester, size: size);
      await tester.tap(
        find.descendant(
          of: key('desktop-eq-panel'),
          matching: find.byIcon(Icons.fullscreen),
        ),
      );
      await tester.pumpAndSettle();
      expect(key('desktop-eq-close'), findsOneWidget);
      expect(find.text('Parametric EQ'), findsOneWidget);
      final panelRect = tester.getRect(key('desktop-eq-panel'));
      expect(panelRect.width, greaterThan(size.width - 30));
      expect(panelRect.height, greaterThan(size.height - 30));
      for (final param in [('Gain', band.gainIdx), ('Q', band.qIdx)]) {
        final cell = key('desktop-eq-0-${param.$1}');
        final before = ctrl.eqValue(addr, param.$2)!;
        await tester.tap(
          find.descendant(of: cell, matching: find.byIcon(Icons.add)),
        );
        await tester.pumpAndSettle();
        expect(ctrl.eqWrites.last, (addr, param.$2, before + 1));
        await tester.tap(
          find.descendant(of: cell, matching: find.byIcon(Icons.remove)),
        );
        await tester.pumpAndSettle();
        expect(ctrl.eqWrites.last, (addr, param.$2, before));
        await focusCell(tester, cell);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.eqWrites.last, (addr, param.$2, before + 1));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.eqWrites.last, (addr, param.$2, before));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.eqWrites.last, (addr, param.$2, before + 1));
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(cell),
            scrollDelta: const Offset(0, 20),
          ),
        );
        await tester.pumpAndSettle();
        expect(ctrl.eqWrites.last, (addr, param.$2, before));
      }
      final freq = key('desktop-eq-0-Freq');
      await tester.tap(
        find.descendant(of: freq, matching: find.byIcon(Icons.add)),
      );
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (
        addr,
        band.freqIdx,
        stepFreqFine(band, 100, 1),
      ));
      await tester.tap(
        find.descendant(of: freq, matching: find.byIcon(Icons.remove)),
      );
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (addr, band.freqIdx, 100));
      await focusCell(tester, freq);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (addr, band.freqIdx, stepFreq(band, 100, 1)));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(freq),
          scrollDelta: const Offset(0, 20),
        ),
      );
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (
        addr,
        band.freqIdx,
        stepFreqFine(band, stepFreq(band, 100, 1), -1),
      ));
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(key('desktop-eq-close'));
      await tester.pumpAndSettle();
      expect(key('desktop-eq-close'), findsNothing);
    }, variant: macOS);
  }

  testWidgets(
    'Overview EQ keyboard focus, repeats, bounds and disabled cells',
    (tester) async {
      final address = Adi2Addr.ph34 + 1;
      final band = eqBands[0];
      ctrl.values[address << 8 | band.gainIdx] = 0;
      ctrl.values[address << 8 | band.qIdx] = 10;
      ctrl.values[address << 8 | band.freqIdx] = 100;
      await show(tester);

      // Keyboard editing also works without a preceding +/- click or dialog.
      final gainFocus = await focusCell(tester, key('desktop-eq-0-Gain'));
      var writes = ctrl.eqWrites.length;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(ctrl.eqWrites.last, (address, band.gainIdx, 1));
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(ctrl.eqWrites.last, (address, band.gainIdx, 2));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(ctrl.eqWrites.length, writes + 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (address, band.gainIdx, 1));

      ctrl.setEq(address, band.gainIdx, eqGainMaxRaw);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(ctrl.eqValue(address, band.gainIdx), eqGainMaxRaw);

      await focusCell(tester, key('desktop-eq-0-Q'));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (address, band.qIdx, 9));
      await focusCell(tester, key('desktop-eq-0-Freq'));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (
        address,
        band.freqIdx,
        stepFreq(band, 100, 1),
      ));

      await focusCell(tester, key('desktop-eq-0-Gain'));
      // Band 1's high-pass has no gain control; focus must leave that cell.
      final highPass = band.types.indexWhere(
        (type) => type.$2 == FilterKind.highPass,
      );
      expect(highPass, greaterThanOrEqualTo(0));
      ctrl.setEq(address, band.typeIdx!, highPass);
      await tester.pumpAndSettle();
      expect(gainFocus.canRequestFocus, isFalse);
      expect(gainFocus.hasPrimaryFocus, isFalse);
      writes = ctrl.eqWrites.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.length, writes);
      // No focus is silently restored to Freq/Q; explicitly focusing an
      // enabled cell must still permit keyboard editing after this change.
      expect(ctrl.eqValue(address, band.gainIdx), eqGainMaxRaw);
      expect(ctrl.eqValue(address, band.freqIdx), stepFreq(band, 100, 1));
      expect(ctrl.eqValue(address, band.qIdx), 9);
      await focusCell(tester, key('desktop-eq-0-Q'));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.length, writes + 1);
      expect(ctrl.eqWrites.last, (address, band.qIdx, 10));
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final model in Adi2Variant.values) {
    for (final outputsOnly in [false, true]) {
      testWidgets(
        'Round 37 ${model.name}: direct Lock and Link outputsOnly=$outputsOnly',
        (tester) async {
          ctrl.dispose();
          host = _Host();
          ctrl = _Controller(model, host);
          ctrl.values[Adi2Addr.device << 8 | 8] = 1;
          await show(tester);
          if (outputsOnly) {
            await tester.tap(nav('outputs'));
            await tester.pumpAndSettle();
          }
          final address = ctrl.selectedOutput!;
          final options = key('desktop-options-$address');
          final lock = find.descendant(
            of: options,
            matching: key('desktop-option-Lock'),
          );
          expect(
            find.descendant(
              of: lock,
              matching: find.byIcon(Icons.settings_outlined),
            ),
            findsNothing,
          );
          final initial = ctrl.value(address, OutIdx.lockVolume)!;
          for (final raw in [initial == 0 ? 1 : 0, initial]) {
            await tester.tap(
              find.descendant(of: lock, matching: find.byType(TextButton)),
            );
            await tester.pumpAndSettle();
            expect(ctrl.writes.last, (address, OutIdx.lockVolume, raw));
            expect(
              tester
                  .widget<DesktopToggle>(
                    find.descendant(
                      of: lock,
                      matching: find.byType(DesktopToggle),
                    ),
                  )
                  .value,
              raw != 0,
            );
          }
          final links = key('desktop-link-$address');
          expect(
            find.descendant(
              of: links,
              matching: find.byIcon(Icons.settings_outlined),
            ),
            findsNothing,
          );
          final outs = outputsFor(model);
          for (final output in outs) {
            final choice = key('desktop-link-$address-${output.address}');
            await tester.tap(choice);
            await tester.pumpAndSettle();
            expect(ctrl.opts.linked, contains(output.address));
            final semantics = find
                .ancestor(of: choice, matching: find.byType(Semantics))
                .first;
            expect(
              tester.widget<Semantics>(semantics).properties.selected,
              isTrue,
            );
          }
          for (final output in outs) {
            await tester.tap(key('desktop-link-$address-${output.address}'));
            await tester.pumpAndSettle();
            expect(ctrl.opts.linked, isNot(contains(output.address)));
          }
          if (!model.isDac) {
            ctrl.values[Adi2Addr.device << 8 | 8] = 0;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(key('desktop-link-$address-${Adi2Addr.ph12}'), findsNothing);
          }
          ctrl.state = ConnState.reconnecting;
          ctrl.notifyListeners();
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<DesktopToggle>(
                  find.descendant(
                    of: lock,
                    matching: find.byType(DesktopToggle),
                  ),
                )
                .onChanged,
            isNull,
          );
          for (final button in tester.widgetList<OutlinedButton>(
            find.descendant(of: links, matching: find.byType(OutlinedButton)),
          )) {
            expect(button.onPressed, isNull);
          }
          expect(key('desktop-popup'), findsNothing);
          expect(tester.takeException(), isNull);
        },
        variant: macOS,
      );
    }
  }

  testWidgets('Desktop sound, mute, phones and reference menus use cards', (
    tester,
  ) async {
    await show(tester);
    for (final label in ['Loudness', 'Recall']) {
      await tester.tap(
        find.descendant(
          of: key('desktop-option-$label'),
          matching: find.byIcon(Icons.settings_outlined),
        ),
      );
      await tester.pumpAndSettle();
      expect(key('desktop-popup'), findsOneWidget, reason: label);
      expectPopupFits(tester);
      expect(find.byType(BottomSheet), findsNothing, reason: label);
      await tester.tap(find.byTooltip('Schließen'));
      await tester.pumpAndSettle();
    }
    final strip = key('desktop-channel-${Adi2Addr.ph34}');
    await tester.tap(
      find.descendant(
        of: strip,
        matching: find.descendant(
          of: key('desktop-option-Mute'),
          matching: find.byIcon(Icons.more_vert),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Mute und Umschalten'), findsOneWidget);
    expectPopupFits(tester);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.byTooltip('Schließen'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: strip,
        matching: find.descendant(
          of: key('desktop-option-Dim'),
          matching: find.byIcon(Icons.more_vert),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Dim senkt die Lautstärke um 20 dB. Am Gerät gibt es dafür keine Einstellungen.',
      ),
      findsOneWidget,
    );
    expectPopupFits(tester);
    await tester.tap(find.byTooltip('Schließen'));
    await tester.pumpAndSettle();
    expect(key('desktop-phones-settings'), findsNothing);
    expect(find.text(tr('Bal. Phones')), findsOneWidget);
    await tester.tap(key('desktop-bal-phones-2'));
    await tester.pumpAndSettle();
    expect(ctrl.writes.last, (Adi2Addr.device, 9, 2));
    expect(find.byType(Dialog), findsNothing);
    await tester.tap(key('desktop-ref-level-${Adi2Addr.ph34}'));
    await tester.pumpAndSettle();
    expect(find.text('Auto Ref Level'), findsOneWidget);
    expectPopupFits(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Schließen'));
    await tester.pumpAndSettle();
  }, variant: macOS);

  for (final pairingAvailable in [false, true]) {
    testWidgets('Settings pairing availability: $pairingAvailable', (
      tester,
    ) async {
      await show(tester, pairingAvailable: pairingAvailable);
      await tester.tap(key('desktop-settings'));
      await tester.pumpAndSettle();
      final pairing = find.widgetWithText(ListTile, tr('Client koppeln…'));
      expect(pairing, findsOneWidget);
      expect(
        tester.widget<ListTile>(pairing).onTap,
        pairingAvailable ? isNotNull : isNull,
      );
      await tester.tap(pairing);
      await tester.pumpAndSettle();
      expect(paired, pairingAvailable ? 1 : 0);
      expect(
        key('desktop-settings-popover'),
        pairingAvailable ? findsNothing : findsOneWidget,
      );
      expect(key('desktop-shell'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  testWidgets('Switching to Compact closes the settings popover', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(key('desktop-settings'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: key('desktop-settings-popover'),
        matching: key('design-smart'),
      ),
    );
    await tester.pumpAndSettle();
    expect(AppSettings.instance.desktopDesign, isFalse);
    expect(key('desktop-settings-popover'), findsNothing);
    expect(key('desktop-shell'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Host shell, navigation, pairing and compact player', (
    tester,
  ) async {
    host.playerAvailable = true;
    host.playerInfo = const NowPlayingInfo(
      title: 'Track',
      artist: 'Artist',
      playing: true,
    );
    await show(tester);
    expect(key('desktop-shell'), findsOneWidget);
    expect(key('desktop-navigation'), findsOneWidget);
    for (final page in [
      'overview',
      'outputs',
      'inputs',
      'eq',
      'setups',
      'device',
      'status',
    ]) {
      expect(nav(page), findsOneWidget);
    }
    expect(find.text('2 Clients verbunden'), findsOneWidget);
    expect(key('host-badge'), findsOneWidget);
    expect(find.text('Track'), findsOneWidget);
    expect(find.text('Artist'), findsOneWidget);
    expect(tester.getSize(key('desktop-player-cover')), const Size(44, 44));
    Finder playerButton(IconData icon) => find
        .ancestor(of: find.byIcon(icon), matching: find.byType(IconButton))
        .first;
    final previous = playerButton(Icons.skip_previous);
    final pause = playerButton(Icons.pause);
    final next = playerButton(Icons.skip_next);
    expect(tester.getSize(previous), const Size(32, 32));
    expect(tester.getSize(pause), const Size(40, 40));
    expect(tester.getSize(next), const Size(32, 32));
    final playerBounds = tester.getRect(key('desktop-player'));
    for (final button in [previous, pause, next]) {
      final bounds = tester.getRect(button);
      expect(bounds.left, greaterThanOrEqualTo(playerBounds.left));
      expect(bounds.right, lessThanOrEqualTo(playerBounds.right));
      expect(button.hitTestable(), findsOneWidget);
    }
    expect(
      tester.getTopLeft(pause).dx - tester.getTopRight(previous).dx,
      greaterThanOrEqualTo(12),
    );
    expect(
      tester.getTopLeft(next).dx - tester.getTopRight(pause).dx,
      greaterThanOrEqualTo(12),
    );
    await tester.tap(find.byIcon(Icons.skip_previous));
    await tester.tap(find.byIcon(Icons.pause));
    await tester.tap(find.byIcon(Icons.skip_next));
    expect(host.commands, ['previous', 'pause', 'next']);
    await tester.tap(key('desktop-pair-client'));
    expect(paired, 1);
    await tester.tap(nav('inputs'));
    await pumpDesktopIo(tester);
    expect(find.byType(InputPage), findsOneWidget);
    await tester.tap(nav('eq'));
    await pumpDesktopIo(tester);
    expect(find.byType(EqPage), findsOneWidget);
    expect(tester.widget<EqPage>(find.byType(EqPage)).desktop, isTrue);
    expect(
      tester.widget<SetupsPage>(find.byType(SetupsPage)).desktopEq,
      isTrue,
    );
    await tester.tap(nav('setups'));
    await pumpDesktopIo(tester);
    expect(find.byType(SetupsPage), findsOneWidget);
    await tester.tap(nav('device'));
    await tester.pumpAndSettle();
    expect(find.byType(DevicePage), findsOneWidget);
    await tester.tap(nav('status'));
    await tester.pumpAndSettle();
    expect(find.byType(StatusPage), findsOneWidget);
    await tester.tap(nav('overview'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopOverview), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Player-Abmeldung beim Host läuft bewusst verzögert (500 ms).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, variant: macOS);

  testWidgets('Desktop is default; both switches persist Compact and Desktop', (
    tester,
  ) async {
    expect(AppSettings.instance.desktopDesign, isTrue);
    await show(tester);
    await tester.tap(key('design-smart'));
    await tester.pumpAndSettle();
    expect(key('desktop-shell'), findsNothing);
    expect(find.byType(OutputsPage), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool('desktop_design'),
      isFalse,
    );
    await AppSettings.instance.load(reload: true);
    expect(AppSettings.instance.desktopDesign, isFalse);
    await tester.tap(key('design-desktop'));
    await tester.pumpAndSettle();
    expect(key('desktop-shell'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool('desktop_design'),
      isTrue,
    );
    await tester.tap(key('desktop-settings'));
    await tester.pumpAndSettle();
    expect(key('desktop-settings-popover'), findsOneWidget);
    expectPopupFits(tester);
    expect(find.byType(BottomSheet), findsNothing);
    // Analyzer-Bildrate direkt im Desktop-Menü einstellbar.
    expect(key('desktop-analyzer-fps'), findsOneWidget);
    await tester.scrollUntilVisible(
      key('desktop-all-settings'),
      180,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(key('desktop-all-settings'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopSettingsDialog), findsOneWidget);
    expect(key('desktop-shell'), findsOneWidget);
    await tester.scrollUntilVisible(
      key('desktop-design-setting'),
      180,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(key('desktop-design-setting'));
    await tester.pumpAndSettle();
    expect(AppSettings.instance.desktopDesign, isFalse);
    expect(
      (await SharedPreferences.getInstance()).getBool('desktop_design'),
      isFalse,
    );
    expect(key('desktop-shell'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final variant in Adi2Variant.values) {
    testWidgets('Correct output strips and sources for $variant', (
      tester,
    ) async {
      ctrl.dispose();
      host = _Host();
      ctrl = _Controller(variant, host);
      await show(tester);
      for (final output in outputsFor(variant)) {
        final strip = key('desktop-channel-${output.address}');
        expect(strip, findsOneWidget);
        expect(
          find.descendant(of: strip, matching: find.text(output.name)),
          findsOneWidget,
        );
      }
      expect(nav('inputs'), variant.hasInput ? findsOneWidget : findsNothing);
      expect(key('desktop-input-source'), findsNothing);
      for (final output in outputsFor(variant)) {
        final source = outputParams(
          variant,
          phones: output.phones,
          ph34: output.address == Adi2Addr.ph34,
        ).firstWhere((d) => d.index == OutIdx.source);
        final raw = ctrl.value(output.address, OutIdx.source);
        // Nur Pro-Modelle: Phones 1/2 folgt Line Out; DAC-Phones hat eine eigene Quelle.
        final follows = output.address == Adi2Addr.ph12 && variant.hasInput;
        expect(
          key('desktop-channel-source-${output.address}'),
          raw == null && !follows ? findsNothing : findsOneWidget,
        );
        if (raw != null || follows) {
          expect(
            tester
                .widget<Text>(key('desktop-channel-source-${output.address}'))
                .data,
            follows
                ? ctrl.formatOutputSource(output.address)
                : 'Quelle · ${source.format(raw!)}',
          );
        }
      }
      if (!variant.isDac) {
        expect(
          tester
              .widget<Slider>(key('desktop-volume-slider-${Adi2Addr.ph12}'))
              .onChanged,
          isNull,
        );
        // Ausgegrauter Zug: Hinweis statt Menü (Nutzerwunsch).
        await tester.tap(key('desktop-channel-${Adi2Addr.ph12}'));
        await tester.pump();
        expect(find.text('Kopfhörer-Ausgänge'), findsNothing);
        expect(find.textContaining('Dual Phones nicht aktiv'), findsOneWidget);
      }
      await tester.tap(nav('outputs'));
      await tester.pumpAndSettle();
      expect(key('desktop-outputs-page'), findsOneWidget);
      for (final output in outputsFor(variant)) {
        expect(key('desktop-channel-${output.address}'), findsOneWidget);
      }
      expect(find.byType(EqPage), findsNothing);
      expect(find.byType(AnalyzerPanel), findsNothing);
      expect(key('desktop-device-setups'), findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  testWidgets('Desktop balance uses a full-width track below its value', (
    tester,
  ) async {
    await show(tester);
    final address = ctrl.selectedOutput!;
    final channel = key('desktop-channel-$address');
    final slider = key('desktop-balance-$address-slider');
    final value = key('desktop-balance-$address-value');
    final balanceTrack = find
        .ancestor(of: slider, matching: find.byType(Row))
        .first;
    expect(
      tester.getTopLeft(slider).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(value).dy),
    );
    expect(
      tester.getSize(slider).width,
      greaterThan(tester.getSize(channel).width * 0.55),
    );
    expect(
      find.descendant(of: balanceTrack, matching: find.text('L')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: balanceTrack, matching: find.text('R')),
      findsOneWidget,
    );
    expect(
      tester
          .getTopRight(
            find.descendant(of: balanceTrack, matching: find.text('L')),
          )
          .dx,
      lessThanOrEqualTo(tester.getTopLeft(slider).dx),
    );
    expect(
      tester
          .getTopLeft(
            find.descendant(of: balanceTrack, matching: find.text('R')),
          )
          .dx,
      greaterThanOrEqualTo(tester.getTopRight(slider).dx),
    );
    expect(key('desktop-input-source'), findsNothing);
    expect(tester.widget<EqPlot>(find.byType(EqPlot)).bandCurves, isTrue);
    expect(
      tester.widget<AnalyzerPanel>(find.byType(AnalyzerPanel)).showLevelValues,
      isFalse,
    );
    final symbol = find.descendant(
      of: key('desktop-eq-type-0-0'),
      matching: find.byType(CustomPaint),
    );
    expect(tester.getSize(symbol).width, greaterThan(8));
    expect(tester.getSize(symbol).height, greaterThan(20));
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('EQ paints only the selected band outline before the sum', (
    tester,
  ) async {
    final left = ctrl.selectedOutput! + 1;
    ctrl.values[left << 8 | EqIdx2.enable] = 1;
    ctrl.values[left << 8 | EqIdx2.btEnable] = 1;
    for (var i = 0; i < eqBands.length; i++) {
      ctrl.values[left << 8 | eqBands[i].gainIdx] = i.isEven ? 4 : -4;
    }
    await show(tester);
    final drawing = tester
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byType(EqPlot),
            matching: find.byType(CustomPaint),
          ),
        )
        .firstWhere((paint) => paint.painter != null);
    // Only the selected band gets its own (thin) outline; others stay fills.
    var outlines = 0;
    final pattern = paints
      ..everything((method, arguments) {
        if (method == #drawPath) {
          final paint = arguments[1] as Paint;
          if (paint.style == PaintingStyle.stroke &&
              paint.strokeWidth < 2 &&
              Palette.bands.any(
                (c) =>
                    (c.toARGB32() & 0xFFFFFF) ==
                    (paint.color.toARGB32() & 0xFFFFFF),
              )) {
            outlines++;
          }
        }
        return true;
      });
    expect(
      (Canvas canvas) => drawing.painter!.paint(
        canvas,
        tester.getSize(find.byWidget(drawing)),
      ),
      pattern,
    );
    expect(outlines, 1);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Dual Phones writes device index 8 through the existing setter', (
    tester,
  ) async {
    ctrl.values[Adi2Addr.device << 8 | 8] = 0;
    await show(tester);
    expect(
      tester.widget<DesktopToggle>(key('desktop-dual-phones')).value,
      isFalse,
    );
    await tester.tap(key('desktop-dual-phones'));
    await tester.pumpAndSettle();
    expect(ctrl.writes, [(Adi2Addr.device, 8, 1)]);
    expect(
      tester.widget<DesktopToggle>(key('desktop-dual-phones')).value,
      isTrue,
    );
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(key('desktop-dual-phones'));
    await tester.pumpAndSettle();
    expect(ctrl.writes.last, (Adi2Addr.device, 8, 0));
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Bal. Phones exposes all device values and follows readbacks', (
    tester,
  ) async {
    for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        ctrl.values[Adi2Addr.device << 8 | 9] = 0;
        await show(tester, size: size);
        expect(key('desktop-phones-settings'), findsNothing);
        final caption = tester.getRect(
          find.descendant(
            of: key('desktop-bal-phones-row'),
            matching: find.text(tr('Bal. Phones')),
          ),
        );
        final divider = key('desktop-phones-divider');
        final dividerBox = tester.getRect(divider);
        final dual = tester.getRect(key('desktop-dual-phones'));
        expect(tester.widget<Container>(divider).color, Palette.line);
        expect(tester.getSize(divider), const Size(1, 24));
        expect(dividerBox.height, greaterThan(dividerBox.width));
        expect(dividerBox.left, greaterThan(dual.right));
        expect(dividerBox.right, lessThan(caption.left));
        expect(dividerBox.center.dy, closeTo(caption.center.dy, .01));
        // Both the overview canvas and the fitted header can scale these gaps.
        // Check the full 20 logical pixels on each side in screen coordinates.
        final headerScale = dividerBox.width / tester.getSize(divider).width;
        expect(dividerBox.left - dual.right, closeTo(20 * headerScale, .01));
        expect(caption.left - dividerBox.right, closeTo(20 * headerScale, .01));
        for (final value in [0, 1, 2]) {
          final choice = key('desktop-bal-phones-$value');
          final strips = tester.getRect(key('desktop-output-strips'));
          final bounds = tester.getRect(choice);
          // Keep the caption beside every choice, including the fitted header.
          expect(caption.right, lessThan(bounds.left));
          expect(caption.center.dy, closeTo(bounds.center.dy, .01));
          expect(caption.left, greaterThanOrEqualTo(strips.left));
          expect(bounds.left, greaterThanOrEqualTo(strips.left));
          // FittedBox transforms can round touching edges a few ULPs apart.
          // Allow only numerical noise, not a visible overlap with the strips.
          expect(bounds.right - strips.right, lessThanOrEqualTo(1e-9));
          expect(bounds.bottom - strips.top, lessThanOrEqualTo(1e-9));
          expect(choice.hitTestable(), findsOneWidget);
          await tester.tap(choice);
          await tester.pumpAndSettle();
          expect(ctrl.writes.last, (Adi2Addr.device, 9, value));
          final button = tester.widget<TextButton>(
            key('desktop-bal-phones-$value'),
          );
          expect(button.style!.foregroundColor!.resolve({}), Palette.amber);
          for (final option in [0, 1, 2]) {
            final style = tester
                .widget<TextButton>(key('desktop-bal-phones-$option'))
                .style!;
            expect(
              style.side!.resolve({})!.color,
              option == value ? Palette.amber : Colors.transparent,
            );
            expect(
              style.backgroundColor!.resolve({}),
              option == value
                  ? Palette.amber.withValues(alpha: .14)
                  : Colors.transparent,
            );
            expect(
              style.foregroundColor!.resolve({}),
              option == value ? Palette.amber : Palette.muted,
            );
          }
        }
        ctrl.values[Adi2Addr.device << 8 | 9] = 0;
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(key('desktop-bal-phones-0'))
              .style!
              .foregroundColor!
              .resolve({}),
          Palette.amber,
        );
        ctrl.values.remove(Adi2Addr.device << 8 | 9);
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        for (final value in [0, 1, 2]) {
          expect(
            tester
                .widget<TextButton>(key('desktop-bal-phones-$value'))
                .onPressed,
            isNull,
          );
        }
        expect(tester.takeException(), isNull);
      }
    }
  }, variant: macOS);

  testWidgets('Loopback pair and tap stay on separate lines in every strip', (
    tester,
  ) async {
    ctrl.values[Adi2Addr.line << 8 | OutIdx.loopback] = 8;
    ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 6;
    await show(tester);
    expect(
      tester.widget<Text>(key('desktop-loopback-route-${Adi2Addr.line}')).data,
      'Loopback → USB 5/6',
    );
    expect(
      tester.widget<Text>(key('desktop-loopback-route-${Adi2Addr.ph12}')).data,
      isEmpty,
    );
    expect(
      tester.widget<Text>(key('desktop-loopback-route-${Adi2Addr.ph34}')).data,
      'Loopback → USB 3/4',
    );
    for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
      // Without fresh USB levels the tap line shows the meter hint instead.
      final source = key('desktop-loopback-source-$a').evaluate().isNotEmpty
          ? key('desktop-loopback-source-$a')
          : key('desktop-meter-hint-$a');
      final sourceRect = tester.getRect(source);
      final meterRect = tester.getRect(key('desktop-meter-label-$a'));
      expect(sourceRect.bottom, lessThanOrEqualTo(meterRect.top));
      expect(
        tester
            .widget<Text>(key('desktop-meter-label-$a'))
            .textSpan!
            .toPlainText(),
        'L · RMS · R',
      );
    }
    ctrl.set(Adi2Addr.line, OutIdx.loopback, 0);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(key('desktop-loopback-route-${Adi2Addr.line}')).data,
      'kein Loopback',
    );
    expect(key('desktop-loopback-source-${Adi2Addr.line}'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('DAC has no Dual Phones switch even with a stray device value', (
    tester,
  ) async {
    ctrl.dispose();
    host = _Host();
    ctrl = _Controller(Adi2Variant.dac, host);
    ctrl.values[Adi2Addr.device << 8 | 8] = 1;
    await show(tester);
    expect(key('desktop-dual-phones'), findsNothing);
    expect(find.text('Dual Phones'), findsNothing);
    expect(find.text('Bal. Phones'), findsNothing);
    expect(key('desktop-bal-phones-0'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Inactive Phones 1/2 shows a translated hint without opening a sheet',
    (tester) async {
      ctrl.values[Adi2Addr.device << 8 | 8] = 0;
      await show(tester);
      final channel = key('desktop-channel-${Adi2Addr.ph12}');
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        await tester.tap(channel);
        await tester.pump();
        expect(find.byType(SnackBar), findsOneWidget);
        expect(
          find.text(
            language == AppLanguage.de
                ? 'Phones 1/2 ist aus, weil Dual Phones nicht aktiv ist. Mit dem Schalter Dual Phones einschalten.'
                : 'Phones 1/2 is off because Dual Phones is not active. Enable it with the Dual Phones switch.',
          ),
          findsOneWidget,
        );
        expect(find.byType(BottomSheet), findsNothing);
        expect(ctrl.selectedOutput, Adi2Addr.ph34);
        expect(ctrl.writes, isEmpty);
        ScaffoldMessenger.of(tester.element(channel)).removeCurrentSnackBar();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final outputsOnly in [false, true]) {
    testWidgets(
      'Round 31 first contact selects a strip; Round 70 volume wheel also edits (${outputsOnly ? 'outputs' : 'overview'})',
      (tester) async {
        ctrl.values[Adi2Addr.device << 8 | 8] = 1;
        ctrl.values[(Adi2Addr.line + 1) << 8 | EqIdx2.btEnable] = 1;
        await show(tester);
        if (outputsOnly) {
          await tester.tap(nav('outputs'));
          await tester.pumpAndSettle();
        }
        for (final name in [
          'desktop-volume-slider-${Adi2Addr.line}',
          'desktop-Bass-${Adi2Addr.line}-slider',
          'desktop-Treble-${Adi2Addr.line}-slider',
          'desktop-balance-${Adi2Addr.line}-slider',
        ]) {
          for (final wheel in [false, true]) {
            ctrl.selectedOutput = Adi2Addr.ph34;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            ctrl.volumeWrites.clear();
            ctrl.eqWrites.clear();
            ctrl.writes.clear();
            final slider = key(name);
            expect(slider, findsOneWidget);
            Future<void> act() async {
              if (wheel) {
                await tester.sendEventToBinding(
                  PointerScrollEvent(
                    position: tester.getCenter(slider),
                    scrollDelta: const Offset(0, -120),
                  ),
                );
              } else {
                final delta = name.contains('balance')
                    ? const Offset(30, 0)
                    : const Offset(0, -30);
                if (ctrl.selectedOutput != Adi2Addr.line) {
                  // The strip receives first contact while its controls are
                  // intentionally excluded from hit testing.
                  expect(
                    key('desktop-channel-${Adi2Addr.line}').hitTestable(),
                    findsOneWidget,
                  );
                  final gesture = await tester.startGesture(
                    tester.getCenter(slider),
                  );
                  await gesture.moveBy(delta);
                  await gesture.up();
                } else {
                  expect(slider.hitTestable(), findsOneWidget);
                  await tester.drag(slider, delta);
                }
              }
              await tester.pumpAndSettle();
            }

            await act();
            expect(ctrl.selectedOutput, Adi2Addr.line);
            expect(
              ctrl.volumeWrites,
              wheel && name.startsWith('desktop-volume-')
                  ? isNotEmpty
                  : isEmpty,
              reason:
                  'Round 70 explicitly operates the first volume wheel notch',
            );
            expect(ctrl.eqWrites, isEmpty);
            expect(ctrl.writes, isEmpty);
            await act();
            expect(
              ctrl.volumeWrites.length +
                  ctrl.eqWrites.length +
                  ctrl.writes.length,
              greaterThan(0),
              reason: 'Second contact operates $name',
            );
          }
        }
        // A toggle is also protected on the initial selection click.
        ctrl.selectedOutput = Adi2Addr.ph34;
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        ctrl.writes.clear();
        await tester.tapAt(
          tester.getCenter(key('desktop-strip-bt-${Adi2Addr.line}')),
        );
        await tester.pumpAndSettle();
        expect(ctrl.selectedOutput, Adi2Addr.line);
        expect(ctrl.writes, isEmpty);
        await tester.tap(key('desktop-strip-bt-${Adi2Addr.line}'));
        await tester.pumpAndSettle();
        expect(ctrl.writes, isNotEmpty);
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  testWidgets('Round 34 header fits without the removed clip reset', (
    tester,
  ) async {
    await show(tester);
    final header = key('desktop-header');
    expect(header, findsOneWidget);
    expect(
      find.descendant(of: header, matching: find.byType(ClipResetButton)),
      findsNothing,
    );
    final bounds = tester.getRect(header);
    expect(bounds.left, greaterThanOrEqualTo(0));
    expect(bounds.right, lessThanOrEqualTo(1440));
    expect(ctrl.volumeWrites, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Round 31 selection keeps the rendered volume number and dB size',
    (tester) async {
      await show(tester);
      final number = key('desktop-volume-number-${Adi2Addr.line}');
      final unit = find
          .descendant(
            of: key('desktop-channel-${Adi2Addr.line}'),
            matching: find.text('dB'),
          )
          .first;
      final originalNumber = tester.getSize(number);
      final originalUnit = tester.getSize(unit);
      final font = tester.widget<Text>(number).style!.fontSize;
      await tester.tap(key('desktop-channel-header-${Adi2Addr.line}'));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(number).style!.fontSize, font);
      expect(tester.getSize(number).height, closeTo(originalNumber.height, .5));
      expect(tester.getSize(number).width, closeTo(originalNumber.width, .5));
      expect(tester.getSize(unit).height, closeTo(originalUnit.height, .5));
      expect(tester.getSize(unit).width, closeTo(originalUnit.width, .5));
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Round 31 fader endpoints write exactly parameter max or limit and read back unchanged',
    (tester) async {
      await show(tester);
      await tester.tap(key('desktop-channel-header-${Adi2Addr.line}'));
      await tester.pumpAndSettle();
      final fader = key('desktop-volume-slider-${Adi2Addr.line}');
      for (final limit in [60, -125]) {
        ctrl.limit = limit;
        ctrl.notifyListeners();
        await tester.pump();
        final slider = tester.widget<Slider>(fader);
        expect(
          slider.max,
          outputParams(
            ctrl.variant,
            phones: false,
          ).firstWhere((d) => d.index == OutIdx.volume).max,
        );
        await tester.drag(fader, const Offset(0, -1500));
        await tester.pumpAndSettle();
        expect(ctrl.volumeWrites.last, (Adi2Addr.line, limit));
        final written = ctrl.volumeWrites.last.$2;
        ctrl.values[Adi2Addr.line << 8 | OutIdx.volume] = written;
        ctrl.notifyListeners();
        await tester.pump(const Duration(seconds: 1));
        expect(tester.widget<Slider>(fader).value, written.toDouble());
        expect(tester.takeException(), isNull);
      }
    },
    variant: macOS,
  );

  for (final model in Adi2Variant.values) {
    testWidgets(
      'Round 34 every ${model.name} output reaches +6 dB or its limit',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(model, host)..limit = 60;
        ctrl.values[Adi2Addr.device << 8 | 8] = 1;
        await show(tester);
        for (final output in outputsFor(model)) {
          final a = output.address;
          await tester.tap(key('desktop-channel-header-$a'));
          await tester.pumpAndSettle();
          final fader = key('desktop-volume-slider-$a');
          for (final ceiling in [60, -125]) {
            ctrl.limit = ceiling;
            ctrl.notifyListeners();
            await tester.pump();
            expect(tester.widget<Slider>(fader).max, 60);
            await tester.drag(fader, const Offset(0, -1500));
            await tester.pumpAndSettle();
            expect(ctrl.volumeWrites.last, (a, ceiling));
            ctrl.values[a << 8 | OutIdx.volume] = ceiling;
            ctrl.notifyListeners();
            await tester.pump(const Duration(seconds: 1));
            expect(tester.widget<Slider>(fader).value, ceiling.toDouble());
            expect(tester.takeException(), isNull);
          }
        }
      },
      variant: macOS,
    );
  }

  testWidgets(
    'Round 61 blocked zone stays on the fader track without a crossbar',
    (tester) async {
      await show(tester);
      const a = Adi2Addr.ph34;
      ctrl.limit = -200;
      ctrl.opts.of(a).limitDbu = 0;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      final zone = tester.widget<CustomPaint>(key('desktop-limit-zone-$a'));
      expect(zone.foregroundPainter, isNull);
      expect(zone.painter, isNotNull);
      final size = tester.getSize(key('desktop-limit-zone-$a'));
      final dynamic painter = zone.painter;
      final track = painter.trackHeight as double;
      final y =
          desktopFaderInset +
          (size.height - 2 * desktopFaderInset) * (1 - 70 / 96);
      expect(
        (Canvas canvas) => painter.paint(canvas, size),
        paints
          ..rrect(color: const Color(0xFF171D23))
          ..rect(
            rect: Rect.fromLTRB(
              (size.width - track) / 2,
              desktopFaderInset,
              (size.width + track) / 2,
              y,
            ),
            color: Palette.red.withValues(alpha: .30),
          ),
      );
      expect(
        (Canvas canvas) => painter.paint(canvas, size),
        isNot(paints..line(color: Palette.red)),
      );
      expect(key('desktop-limit-marker-$a'), findsNothing);
      final slider = key('desktop-volume-slider-$a');
      expect(
        SliderTheme.of(tester.element(slider)).inactiveTrackColor,
        Colors.transparent,
      );
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'limit zone is shared by overview and Outputs without any crossbar',
    (tester) async {
      await show(tester);
      const output = Adi2Addr.ph34;
      ctrl.limit = -200;
      ctrl.opts.of(output).limitDbu = 0;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      for (final page in ['overview', 'outputs']) {
        await tester.tap(key('desktop-nav-$page'));
        await tester.pumpAndSettle();
        final zone = tester.widget<CustomPaint>(
          key('desktop-limit-zone-$output'),
        );
        expect(zone.painter, isNotNull);
        final size = tester.getSize(key('desktop-limit-zone-$output'));
        expect(
          (Canvas canvas) => zone.painter!.paint(canvas, size),
          paints..rect(color: Palette.red.withValues(alpha: .30)),
        );
        expect(
          (Canvas canvas) => zone.painter!.paint(canvas, size),
          isNot(paints..line(color: Palette.red)),
        );
        expect(key('desktop-limit-marker-$output'), findsNothing);
        final scale = tester.widget<CustomPaint>(
          key('desktop-volume-scale-$output'),
        );
        expect(scale.foregroundPainter, isNull);
      }
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'connected host has no footer; pending and lost connections retain status',
    (tester) async {
      await show(tester);
      expect(key('desktop-connection-status'), findsNothing);
      expect(find.text(tr('Verbunden über Host')), findsNothing);
      final dot = key('desktop-connection-status-dot');
      for (final entry in [
        (ConnState.connecting, Palette.amber),
        (ConnState.idle, Palette.red),
      ]) {
        ctrl.state = entry.$1;
        ctrl.notifyListeners();
        // Connecting deliberately animates an indeterminate progress indicator.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byType(CircularProgressIndicator),
          entry.$1 == ConnState.connecting ? findsOneWidget : findsNothing,
        );
        expect(tester.widget<Icon>(dot).color, entry.$2);
        expect(
          find.descendant(of: key('desktop-connection-status'), matching: dot),
          findsOneWidget,
        );
        expect(
          find.descendant(of: key('desktop-header'), matching: dot),
          findsNothing,
        );
      }
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Volume fader lowers, respects limit, and Lock disables writes', (
    tester,
  ) async {
    await show(tester);
    final sliderKey = key('desktop-volume-slider-${Adi2Addr.ph34}');
    Slider slider() => tester.widget<Slider>(sliderKey);
    expect(slider().min, -900);
    expect(slider().max, 60);
    // Drag down the vertical slider: only attenuation is requested.
    await tester.drag(sliderKey, const Offset(0, 35));
    await tester.pumpAndSettle();
    expect(ctrl.volumeWrites, isNotEmpty);
    expect(
      ctrl.volumeWrites.every(
        (write) => write.$1 == Adi2Addr.ph34 && write.$2 <= -300,
      ),
      isTrue,
    );
    ctrl.limit = -700;
    slider().onChanged!(-600);
    await tester.pump();
    expect(ctrl.volumeWrites.last.$2, -700);
    ctrl.set(Adi2Addr.ph34, OutIdx.lockVolume, 1);
    await tester.pumpAndSettle();
    expect(slider().onChanged, isNull);
    final before = ctrl.volumeWrites.length;
    await tester.drag(sliderKey, const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(ctrl.volumeWrites.length, before);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'EQ order, table input, B/T lock, dual side, and preset readback',
    (tester) async {
      await show(tester);
      final columns = [
        for (final band in ['Bass', '1', '2', '3', '4', '5', 'Treble'])
          tester.getTopLeft(key('desktop-eq-band-$band')).dx,
      ];
      for (var i = 1; i < columns.length; i++) {
        expect(columns[i], greaterThan(columns[i - 1]));
      }
      final bass = key('desktop-eq-5-Gain');
      await tester.tap(bass);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '-2,5');
      await tester.tap(find.text('Übernehmen'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (Adi2Addr.ph34 + 1, eqBands[5].gainIdx, -5));
      await tester.tap(key('desktop-bt-toggle'));
      await tester.pumpAndSettle();
      expect(ctrl.writes.last, (Adi2Addr.ph34 + 1, EqIdx2.btEnable, 0));
      await tester.tap(bass);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      ctrl.set(Adi2Addr.ph34, OutIdx.dualEq, 1);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: key('desktop-eq-panel'), matching: find.text('R')),
      );
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-eq-0-Gain'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '-1');
      await tester.tap(find.text('Übernehmen'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.last, (Adi2Addr.ph34 + 2, eqBands[0].gainIdx, -2));
      expect(
        tester.getTopLeft(key('desktop-preset-1')).dy,
        greaterThan(tester.getBottomLeft(key('desktop-eq-band-Bass')).dy),
      );
      expect(key('desktop-preset-11'), findsNothing);
      final firstBankY = tester.getTopLeft(key('desktop-preset-1')).dy;
      await tester.tap(key('desktop-preset-bank-1'));
      await tester.pumpAndSettle();
      expect(key('desktop-preset-1'), findsNothing);
      expect(
        tester.getTopLeft(key('desktop-preset-11')).dy,
        closeTo(firstBankY, 2),
      );
      expect(key('desktop-preset-20'), findsOneWidget);
      await tester.tap(key('desktop-preset-bank-0'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-preset-7'));
      await tester.pumpAndSettle();
      expect(key('desktop-eq-discard-dialog'), findsOneWidget);
      expect(ctrl.loadedPresets, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, tr('Laden')));
      await tester.pumpAndSettle();
      expect(ctrl.loadedPresets, [(Adi2Addr.ph34 + 1, 8)]);
      final button = tester.widget<OutlinedButton>(key('desktop-preset-7'));
      expect(button.style!.side!.resolve({})!.color, Palette.amber);
      await tester.tap(key('desktop-preset-save'));
      await tester.pumpAndSettle();
      expect(find.text('Als Preset speichern'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('EQ table drag/scroll and type symbols use the existing EQ API', (
    tester,
  ) async {
    await show(tester);
    final cell = key('desktop-eq-1-Q');
    final original = ctrl.value(Adi2Addr.ph34 + 1, eqBands[1].qIdx)!;
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(cell),
        scrollDelta: const Offset(0, -20),
      ),
    );
    await tester.pumpAndSettle();
    expect(ctrl.eqWrites.last, (
      Adi2Addr.ph34 + 1,
      eqBands[1].qIdx,
      original + 1,
    ));
    // Über die Ziehschwelle hinaus, dann mehrere 6-px-Schritte.
    await tester.drag(cell, const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(ctrl.eqWrites.last.$2, eqBands[1].qIdx);
    expect(ctrl.eqWrites.last.$3, greaterThan(original + 1));
    for (var i = 0; i < eqBands.length; i++) {
      final count = eqBands[i].types.length <= 1 ? 0 : eqBands[i].types.length;
      if (count == 0) {
        expect(key('desktop-eq-fixed-type-$i'), findsOneWidget);
        final fixed = tester.widget<Text>(key('desktop-eq-fixed-type-$i'));
        expect(
          fixed.data,
          i == 5
              ? 'Low-Shelf'
              : i == 6
              ? 'High-Shelf'
              : 'Peak',
        );
      }
      for (var k = 0; k < count; k++) {
        expect(key('desktop-eq-type-$i-$k'), findsOneWidget);
      }
      expect(key('desktop-eq-type-$i-$count'), findsNothing);
    }
    await tester.tap(key('desktop-eq-type-0-0'));
    await tester.pumpAndSettle();
    expect(ctrl.eqWrites.last, (Adi2Addr.ph34 + 1, eqBands[0].typeIdx!, 0));
    final mute = find.descendant(
      of: key('desktop-channel-${Adi2Addr.ph34}'),
      matching: find.text('Mute'),
    );
    await tester.tap(
      mute,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Mute und Umschalten'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    testWidgets(
      '$variant: source menu highlights selection and gates Basic Modes',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(variant, host);
        void mode(int mode, {bool multi = false}) {
          ctrl.status = Adi2Status(
            List.filled(13, 0)
              ..[9] = mode
              ..[10] = multi ? 16 : 0,
          );
          ctrl.notifyListeners();
        }

        mode(2);
        ctrl.values[Adi2Addr.line << 8 | OutIdx.source] = 0;
        await show(tester);
        expect(
          tester
              .widget<Text>(key('desktop-channel-source-${Adi2Addr.line}'))
              .data,
          'Quelle · Auto → USB 1/2',
        );
        await tester.tap(key('desktop-channel-header-${Adi2Addr.line}'));
        await tester.pumpAndSettle();
        await tester.tap(
          key('desktop-choice-${Adi2Addr.line}-${OutIdx.source}'),
        );
        await tester.pumpAndSettle();
        for (final basicMode in [2, 3, 4, 1]) {
          mode(basicMode);
          await tester.pumpAndSettle();
          final allowed = switch (basicMode) {
            1 => {
              for (var i = 0; i <= ctrl.outputSourceDefinition.max; i++)
                if (!ctrl.outputSourceDefinition.options![i].startsWith('USB'))
                  i,
            },
            2 => {0, 4},
            3 => {0, 3},
            4 => {0, 1, 2},
            _ => {for (var i = 0; i <= ctrl.outputSourceDefinition.max; i++) i},
          };
          for (var raw = 0; raw <= ctrl.outputSourceDefinition.max; raw++) {
            final button = tester.widget<OutlinedButton>(
              key('desktop-source-option-${Adi2Addr.line}-$raw'),
            );
            expect(button.onPressed != null, allowed.contains(raw));
            final label = (button.child as FittedBox).child as Text;
            expect(
              label.style!.decoration,
              allowed.contains(raw) ? isNull : TextDecoration.lineThrough,
            );
            if (!allowed.contains(raw)) {
              final option = key('desktop-source-option-${Adi2Addr.line}-$raw');
              final tooltip = find
                  .ancestor(of: option, matching: find.byType(Tooltip))
                  .first;
              expect(
                tester.widget<Tooltip>(tooltip).message,
                ctrl.sourceDisabledReason(Adi2Addr.line, raw),
              );
              final opacity = find
                  .ancestor(of: option, matching: find.byType(Opacity))
                  .first;
              expect(tester.widget<Opacity>(opacity).opacity, 0.33);
              expect(
                button.style!.backgroundColor!.resolve({WidgetState.disabled}),
                Palette.bg,
              );
              expect(
                button.style!.side!.resolve({WidgetState.disabled})!.color,
                Palette.line,
              );
              final before = ctrl.writes.length;
              await tester.tap(option);
              await tester.pumpAndSettle();
              expect(ctrl.writes.length, before);
            }
          }
          final selected = tester.widget<OutlinedButton>(
            key('desktop-source-option-${Adi2Addr.line}-0'),
          );
          expect(selected.style!.side!.resolve({})!.color, Palette.amber);
          expect(
            selected.style!.backgroundColor!.resolve({}),
            Palette.amber.withValues(alpha: 0.14),
          );
          final expectedAuto = switch (basicMode) {
            2 => 'Auto → USB 1/2',
            3 => 'Auto → Analog',
            _ => 'Auto',
          };
          expect(
            ((selected.child as FittedBox).child as Text).data,
            expectedAuto,
          );
        }
        // A user choice immediately moves the amber border/fill.
        await tester.tap(key('desktop-source-option-${Adi2Addr.line}-1'));
        await tester.pumpAndSettle();
        expect(ctrl.writes.last, (Adi2Addr.line, OutIdx.source, 1));
        final selected = tester.widget<OutlinedButton>(
          key('desktop-source-option-${Adi2Addr.line}-1'),
        );
        expect(selected.style!.side!.resolve({})!.color, Palette.amber);
        expect(
          selected.style!.backgroundColor!.resolve({}),
          Palette.amber.withValues(alpha: 0.14),
        );
        expectPopupFits(tester);
        Navigator.of(tester.element(key('desktop-popup'))).pop();
        await tester.pumpAndSettle();
        await tester.tap(key('desktop-channel-header-${Adi2Addr.ph34}'));
        await tester.pumpAndSettle();
        await tester.tap(
          key('desktop-choice-${Adi2Addr.ph34}-${OutIdx.source}'),
        );
        await tester.pumpAndSettle();
        for (final multi in [false, true]) {
          mode(2); // Status bit stays off even in Multi-channel mode.
          ctrl.updateAnalyzerCaptureChannels(multi ? 6 : 2);
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<OutlinedButton>(
                  key('desktop-source-option-${Adi2Addr.ph34}-4'),
                )
                .onPressed,
            isNotNull,
          );
          expect(
            tester
                    .widget<OutlinedButton>(
                      key('desktop-source-option-${Adi2Addr.ph34}-5'),
                    )
                    .onPressed !=
                null,
            isTrue,
          );
          final option = key('desktop-source-option-${Adi2Addr.ph34}-5');
          final label = multi ? 'USB 3/4' : 'USB 3/4 → USB 1/2';
          expect(
            find.descendant(of: option, matching: find.text(label)),
            findsOneWidget,
          );
          await tester.tap(option);
          await tester.pumpAndSettle();
          expect(ctrl.writes.last, (Adi2Addr.ph34, OutIdx.source, 5));
          expect(
            tester
                .widget<Text>(key('desktop-channel-source-${Adi2Addr.ph34}'))
                .data,
            contains(label),
          );
        }
        expectPopupFits(tester);
      },
      variant: macOS,
    );

    testWidgets(
      '$variant: DAC-mode source indices and Phones follow Line live',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(variant, host);
        ctrl.status = Adi2Status(List.filled(13, 0)..[9] = 5);
        ctrl.values[Adi2Addr.line << 8 | OutIdx.source] = 0;
        ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 2;
        await show(tester);
        expect(
          tester
              .widget<Text>(key('desktop-channel-source-${Adi2Addr.ph34}'))
              .data,
          'Quelle · wie Line Out',
        );
        await tester.tap(key('desktop-channel-header-${Adi2Addr.line}'));
        await tester.pumpAndSettle();
        await tester.tap(
          key('desktop-choice-${Adi2Addr.line}-${OutIdx.source}'),
        );
        await tester.pumpAndSettle();
        for (final (raw, label) in [(4, 'Analog'), (5, 'USB 1/2')]) {
          final option = key('desktop-source-option-${Adi2Addr.line}-$raw');
          expect(
            ((tester.widget<OutlinedButton>(option).child as FittedBox).child
                    as Text)
                .data,
            label,
          );
          await tester.tap(option);
          await tester.pumpAndSettle();
          expect(ctrl.writes.last, (Adi2Addr.line, OutIdx.source, raw));
          expect(
            tester
                .widget<Text>(key('desktop-channel-source-${Adi2Addr.ph34}'))
                .data,
            'Quelle · wie Line Out → $label',
          );
        }
        expect(key('desktop-source-option-${Adi2Addr.line}-7'), findsNothing);
        expectPopupFits(tester);
        Navigator.of(tester.element(key('desktop-popup'))).pop();
        await tester.pumpAndSettle();
        final volume = tester.widget<Slider>(
          key('desktop-volume-slider-${Adi2Addr.ph34}'),
        );
        expect(volume.onChanged, isNotNull);
        await tester.tap(key('desktop-channel-header-${Adi2Addr.ph34}'));
        await tester.pumpAndSettle();
        await tester.tap(
          key('desktop-choice-${Adi2Addr.ph34}-${OutIdx.source}'),
        );
        await tester.pumpAndSettle();
        for (var raw = 0; raw <= 6; raw++) {
          expect(
            tester
                .widget<OutlinedButton>(
                  key('desktop-source-option-${Adi2Addr.ph34}-$raw'),
                )
                .onPressed,
            isNull,
          );
          final tooltip = find
              .ancestor(
                of: key('desktop-source-option-${Adi2Addr.ph34}-$raw'),
                matching: find.byType(Tooltip),
              )
              .first;
          expect(tester.widget<Tooltip>(tooltip).message, 'Folgt Line Out');
        }
        expect(find.text('wie Line Out → USB 1/2'), findsOneWidget);
        // Source is locked; the menu still offers explicit, independent loopback.
        expect(
          find.descendant(
            of: key('desktop-popup'),
            matching: find.byType(DesktopLoopbackFlow),
          ),
          findsOneWidget,
        );
        expectPopupFits(tester);
      },
      variant: macOS,
    );
  }

  testWidgets(
    'External clock warning appears in status and empty USB meters, except DAC mode',
    (tester) async {
      await show(tester);
      for (final (mode, clock, warning) in [
        (2, 1, true),
        (2, 2, true),
        (2, 0, false),
        (2, 3, false),
        (5, 1, false),
      ]) {
        final io = clock << 6;
        ctrl.status = Adi2Status(
          List.filled(13, 0)
            ..[1] = io & 127
            ..[2] = io >> 7
            ..[9] = mode,
        );
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        expect(
          key('desktop-usb-clock-warning'),
          warning ? findsOneWidget : findsNothing,
        );
        if (warning) {
          final hint = tester.widget<Text>(
            key('desktop-meter-hint-${Adi2Addr.line}'),
          );
          expect(hint.data, 'USB stumm: Clock nicht intern');
          expect(
            find.text('USB stumm: Clock nicht intern'),
            findsAtLeastNWidgets(2),
          );
        } else {
          expect(find.text('USB stumm: Clock nicht intern'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      }
      ctrl.status = Adi2Status(
        List.filled(13, 0)
          ..[1] = 64
          ..[9] = 2,
      );
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      await tester.tap(nav('inputs'));
      await tester.pumpAndSettle();
      expect(key('desktop-input-levels-unavailable'), findsOneWidget);
      // This fixture has no confirmed loopback readbacks. The Analog-only
      // Input tab must explain the unknown route before USB capture status.
      expect(
        tester.widget<Text>(key('desktop-input-levels-hint')).data,
        'Aufnahme 1/2 nicht als Analog-Eingang bestätigt',
      );
      expect(key('desktop-input-meter'), findsNothing);
      expect(key('desktop-usb-clock-warning'), findsOneWidget);
      expect(find.text('USB stumm: Clock nicht intern'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Output source chooser uses model definitions and hides absent parameters',
    (tester) async {
      ctrl.dispose();
      host = _Host();
      ctrl = _Controller(Adi2Variant.dac, host);
      await show(tester);
      await tester.tap(key('desktop-channel-${Adi2Addr.line}'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-choice-${Adi2Addr.line}-${OutIdx.source}'));
      await tester.pumpAndSettle();
      final source = outputParams(
        Adi2Variant.dac,
        phones: false,
      ).firstWhere((d) => d.index == OutIdx.source);
      expect(find.byType(BottomSheet), findsNothing);
      final choices = [
        for (var i = source.min; i <= source.max; i++)
          tester.widget<OutlinedButton>(
            key('desktop-source-option-${Adi2Addr.line}-$i'),
          ),
      ];
      // One line: every option shares the same top edge.
      final tops = {
        for (var i = source.min; i <= source.max; i++)
          tester
              .getTopLeft(key('desktop-source-option-${Adi2Addr.line}-$i'))
              .dy,
      };
      expect(tops, hasLength(1));
      expect(choices.map((b) => ((b.child as FittedBox).child as Text).data), [
        for (var i = source.min; i <= source.max; i++) source.format(i),
      ]);
      expect(
        find.descendant(
          of: key('desktop-popup'),
          matching: find.text('Analog'),
        ),
        findsNothing,
      );
      await tester.tap(
        find.descendant(of: key('desktop-popup'), matching: find.text('USB')),
      );
      await tester.pumpAndSettle();
      expect(ctrl.writes.last, (Adi2Addr.line, OutIdx.source, 3));
      // The source menu stays open for the loopback choice; close it.
      Navigator.of(tester.element(key('desktop-popup'))).pop();
      await tester.pumpAndSettle();
      ctrl.values.remove(Adi2Addr.ph12 << 8 | OutIdx.source);
      await tester.tap(key('desktop-channel-${Adi2Addr.ph12}'));
      await tester.pumpAndSettle();
      expect(
        key('desktop-choice-${Adi2Addr.ph12}-${OutIdx.source}'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Setup slots select without loading; actions preserve remote host lock and management',
    (tester) async {
      ctrl.local = false;
      await show(tester);
      for (var n = 1; n <= 9; n++) {
        expect(
          tester.widget<OutlinedButton>(key('desktop-setup-$n')).onPressed,
          isNotNull,
        );
      }
      await tester.tap(key('desktop-setup-3'));
      await tester.pumpAndSettle();
      final selected = tester.widget<OutlinedButton>(key('desktop-setup-3'));
      expect(selected.style!.side!.resolve({})!.color, Palette.amber);
      expect(
        tester.widget<OutlinedButton>(key('desktop-setup-load')).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(key('desktop-setup-factory')).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(key('desktop-setup-save')).onPressed,
        isNotNull,
      );
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(find.text('Verwalten'));
      await tester.pumpAndSettle();
      expect(find.byType(SetupsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Header signal info reads status and has no source selector', (
    tester,
  ) async {
    final raw = List<int>.filled(13, 0);
    // io1: internal rate index 6 = 96 kHz (internalRates), clock 2 = SPDIF.
    final io1 = (6 << 16) | (2 << 6);
    for (var byte = 0; byte < 4; byte++) {
      raw[1 + byte] = (io1 >> (7 * byte)) & 0x7f;
    }
    ctrl.status = Adi2Status(raw);
    await show(tester);
    expect(tester.widget<Text>(key('desktop-signal-info')).data, '96k · SPDIF');
    expect(key('desktop-input-source'), findsNothing);
    expect(
      find.descendant(
        of: key('desktop-header'),
        matching: find.byType(DropdownButton<int>),
      ),
      findsNothing,
    );
    expect(ctrl.writes, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Analyzer stays spectrum-only in all shared main views and switches bars/line',
    (tester) async {
      final analyzer = _Analyzer();
      addTearDown(analyzer.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 700,
              height: 250,
              child: AnalyzerPanel(
                controller: analyzer,
                desktopOverview: true,
                allowFullscreen: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = key('desktop-analyzer-card');
      final forbidden = find.descendant(
        of: card,
        matching: find.textContaining(
          RegExp(r'Peak / RMS|Pegel|−?12[.,]0|−?13[.,]0|−?20[.,]0|−?21[.,]0'),
        ),
      );
      expect(forbidden, findsNothing);
      expect(key('analyzer-peak-hold'), findsOneWidget);
      expect(key('analyzer-peak-reset'), findsOneWidget);
      analyzer.setPeakHold(false);
      await tester.pumpAndSettle();
      expect(
        tester.widget<IconButton>(key('analyzer-peak-reset')).onPressed,
        isNull,
      );
      await tester.tap(key('analyzer-peak-hold'));
      await tester.pumpAndSettle();
      expect(analyzer.peakHold, isTrue);
      await tester.tap(key('analyzer-peak-reset'));
      await tester.pumpAndSettle();
      expect(analyzer.resets, 1);
      await tester.tap(key('analyzer-peak-hold'));
      await tester.pumpAndSettle();
      expect(analyzer.peakHold, isFalse);
      expect(
        find.descendant(of: card, matching: key('analyzer-info-toggle')),
        findsNothing,
      );
      analyzer
        ..status = AnalyzerStatus.running
        ..frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [-12, -13],
          rms: [-20, -21],
          clipped: [false, false],
        )
        ..notifyListeners();
      for (final mainView in AnalyzerMainView.values) {
        await AppSettings.instance.setAnalyzerMainView(mainView);
        await tester.pumpAndSettle();
        expect(key('analyzer-spectrum'), findsOneWidget);
        expect(forbidden, findsNothing);
        expect(find.byType(AnalyzerLevelBar), findsNothing);
        expect(key('analyzer-main-view-toggle'), findsNothing);
        expect(key('analyzer-info-toggle'), findsNothing);
        expect(key('desktop-analyzer-menu'), findsNothing);
        await tester.tap(key('desktop-analyzer-line'));
        await tester.pumpAndSettle();
        expect(analyzer.bars, isFalse);
        await tester.tap(key('desktop-analyzer-bars'));
        await tester.pumpAndSettle();
        expect(analyzer.bars, isTrue);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
    variant: macOS,
  );

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    testWidgets('Analyzer settings use an anchored desktop popover at $size', (
      tester,
    ) async {
      final analyzer = _Analyzer();
      addTearDown(analyzer.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomRight,
              child: SizedBox(
                width: 700,
                height: 230,
                child: AnalyzerPanel(
                  controller: analyzer,
                  deviceController: ctrl,
                  desktopOverview: true,
                  allowFullscreen: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final anchor = tester.getRect(key('desktop-analyzer-settings'));
      await tester.tap(key('desktop-analyzer-settings'));
      await tester.pumpAndSettle();
      final popover = key('desktop-analyzer-settings-popover');
      expect(popover, findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      final rect = tester.getRect(key('desktop-popup'));
      final scale = math.min(size.width / 1440, size.height / 900);
      expect(rect.width, closeTo(1120 * scale, .01));
      expectPopupFits(tester);
      // The fixed desktop canvas, including its margins, scales as a unit.
      final expectedRight = anchor.right.clamp(
        rect.width + 16 * scale,
        size.width - 16 * scale,
      );
      expect(rect.right, closeTo(expectedRight, 2));
      expect(rect.left, greaterThanOrEqualTo(16 * scale));
      expect(rect.top, greaterThanOrEqualTo(16 * scale));
      expect(rect.bottom, lessThanOrEqualTo(size.height - 16 * scale));
      expect(ctrl.writes, isEmpty);
      expect(
        find.descendant(of: popover, matching: find.byType(SwitchListTile)),
        findsNothing,
      );
      expect(
        find.descendant(of: popover, matching: find.byType(DesktopToggle)),
        findsWidgets,
      );
      // Wählbar: 1/3 und 1/6; 1/12 bleibt intern.
      expect(find.text('1/6 Oktave'), findsOneWidget);
      expect(find.text('1/12 Oktave'), findsNothing);
      expect(
        AppSettings.instance.analyzerBandResolution,
        AnalyzerBandResolution.third,
      );
      expect(popover, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(popover, findsNothing);
      await tester.tap(key('desktop-analyzer-settings'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(popover, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, variant: macOS);
  }

  testWidgets(
    'Overview setup load confirms and marks loaded slot independently of selection',
    (tester) async {
      ctrl.remote = false;
      ctrl.values[Adi2Addr.device << 8 | DevIdx.loadVolumeWithSetup] = 1;
      await show(tester);
      await tester.tap(key('desktop-setup-3'));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(key('desktop-setup-load'));
      await tester.pumpAndSettle();
      expect(find.text('Setup laden?'), findsOneWidget);
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, isEmpty);
      expect(key('desktop-setup-loaded-3'), findsNothing);
      await tester.tap(key('desktop-setup-load'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Laden'));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, [3]);
      expect(key('desktop-setup-loaded-3'), findsOneWidget);
      await tester.tap(key('desktop-setup-4'));
      await tester.pumpAndSettle();
      expect(key('desktop-setup-loaded-3'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(key('desktop-setup-4'))
            .style!
            .side!
            .resolve({})!
            .color,
        Palette.amber,
      );
      expect(ctrl.loadedSetups, [3]);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Overview setup save keeps name and confirmation; factory requires confirmation',
    (tester) async {
      ctrl.remote = false;
      await show(tester);
      await tester.tap(key('desktop-setup-2'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-setup-save'));
      await tester.pumpAndSettle();
      expect(find.text('Setup 2 überschreiben?'), findsOneWidget);
      expect(find.byType(TextFormField), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'Monitore');
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      await tester.pumpAndSettle();
      expect(ctrl.savedSetups, isEmpty);
      expect(ctrl.renamedSetups, isEmpty);
      await tester.tap(key('desktop-setup-save'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '');
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await tester.pumpAndSettle();
      expect(find.text('Bitte einen Namen eingeben.'), findsOneWidget);
      expect(ctrl.savedSetups, isEmpty);
      await tester.enterText(find.byType(TextFormField), 'Monitore');
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await tester.pumpAndSettle();
      expect(ctrl.savedSetups, [2]);
      expect(ctrl.renamedSetups, [(2, 'Monitore')]);
      await tester.tap(key('desktop-setup-factory'));
      await tester.pumpAndSettle();
      expect(find.text('Werkseinstellung laden?'), findsOneWidget);
      expect(ctrl.factoryLoads, 0);
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      await tester.pumpAndSettle();
      expect(ctrl.factoryLoads, 0);
      await tester.tap(key('desktop-setup-factory'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Werkseinstellung'));
      await tester.pumpAndSettle();
      expect(ctrl.factoryLoads, 1);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final size in [
    const Size(1440, 900),
    const Size(1100, 700),
    const Size(1920, 1080),
  ]) {
    testWidgets('Desktop fits $size without overflow', (tester) async {
      await show(tester, size: size);
      expect(key('desktop-shell'), findsOneWidget);
      expect(
        tester.getRect(key('desktop-preset-10')).bottom,
        lessThanOrEqualTo(size.height),
      );
      expect(
        tester.getRect(key('desktop-device-setups')).bottom,
        lessThanOrEqualTo(size.height),
      );
      for (final control in [
        'desktop-dual-phones',
        'desktop-bt-toggle',
        'analyzer-peak-hold',
        'analyzer-peak-reset',
        'desktop-channel-${Adi2Addr.ph34}',
      ]) {
        final rect = tester.getRect(key(control));
        expect(rect.left, greaterThanOrEqualTo(0), reason: control);
        expect(rect.top, greaterThanOrEqualTo(0), reason: control);
        expect(rect.right, lessThanOrEqualTo(size.width), reason: control);
        expect(rect.bottom, lessThanOrEqualTo(size.height), reason: control);
      }
      final setupButtons = [
        for (final action in ['load', 'save', 'factory', 'manage'])
          tester.getRect(key('desktop-setup-$action')),
      ];
      for (final rect in setupButtons.skip(1)) {
        expect(rect.width, closeTo(setupButtons.first.width, 0.01));
        expect(rect.top, setupButtons.first.top);
      }
      final options = [
        for (final label in ['Lock', 'Loudness', 'Recall'])
          tester.getRect(key('desktop-option-$label')),
      ];
      for (final rect in options.skip(1)) {
        expect(rect.width, closeTo(options.first.width, 0.01));
        expect(rect.top, options.first.top);
      }
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  for (final size in [
    const Size(1099, 900),
    const Size(1440, 699),
    const Size(640, 800),
  ]) {
    testWidgets('Small host window keeps the scaled desktop design at $size', (
      tester,
    ) async {
      await show(tester, size: size, compactScale: true);
      expect(key('desktop-shell'), findsOneWidget);
      expect(key('desktop-shell-scale'), findsOneWidget);
      final shell = tester.getRect(key('desktop-shell'));
      final scale = math.min(
        size.width / desktopShellSize.width,
        size.height / desktopShellSize.height,
      );
      expect(shell.width, closeTo(desktopShellSize.width * scale, 0.5));
      expect(shell.height, closeTo(desktopShellSize.height * scale, 0.5));
      expect(AppSettings.instance.desktopDesign, isTrue);
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  testWidgets(
    'Desktop choice overrides old compact scaling at large window sizes',
    (tester) async {
      await AppSettings.instance.setLinuxCompact(true);
      await show(tester, compactScale: true);
      expect(key('desktop-shell'), findsOneWidget);
      expect(key('desktop-compact-scale'), findsNothing);
      await tester.tap(key('design-smart'));
      await tester.pumpAndSettle();
      expect(key('desktop-compact-scale'), findsOneWidget);
      expect(key('desktop-shell'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Offline host keeps the overview and the offline exit visible', (
    tester,
  ) async {
    ctrl.state = ConnState.offline;
    await show(tester);
    expect(key('desktop-shell'), findsOneWidget);
    expect(find.text('OFFLINE'), findsOneWidget);
    expect(find.text('Beenden'), findsOneWidget);
    expect(key('desktop-eq-panel'), findsOneWidget);
    for (var n = 1; n <= 9; n++) {
      expect(
        tester.widget<OutlinedButton>(key('desktop-setup-$n')).onPressed,
        isNotNull,
      );
    }
    for (final action in ['load', 'save', 'factory']) {
      expect(
        tester.widget<OutlinedButton>(key('desktop-setup-$action')).onPressed,
        isNull,
      );
    }
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Disconnected host retains desktop shell and existing connect view',
    (tester) async {
      ctrl.state = ConnState.idle;
      await show(tester);
      expect(key('desktop-shell'), findsOneWidget);
      expect(find.byType(ConnectPage), findsOneWidget);
      expect(find.byType(DesktopOverview), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    testWidgets('Round 6 overview rows share exact edges at $size', (
      tester,
    ) async {
      await show(tester, size: size);
      final eq = tester.getRect(key('desktop-eq-panel'));
      final outputs = tester.getRect(key('desktop-output-strips'));
      final left = tester.getRect(key('desktop-overview-lower-left'));
      final analyzer = tester.getRect(key('desktop-analyzer-card'));
      final right = tester.getRect(key('desktop-overview-lower-right'));
      expect(eq.bottom, closeTo(outputs.bottom, 2));
      expect(analyzer.top, closeTo(left.top, 2));
      expect(right.bottom, closeTo(left.bottom, 2));
      expect(right.height, closeTo(left.height, 2));
      expect(analyzer.bottom, closeTo(left.bottom, 2));
      expect(key('desktop-filter-bank'), findsNothing);
      expect(
        tester.getRect(key('desktop-filters-${ctrl.selectedOutput}')).right,
        lessThan(analyzer.left),
      );
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  testWidgets(
    'Overview fills the full 1920×1080 workspace and grows both columns',
    (tester) async {
      await show(tester);
      final narrowStrips = tester.getRect(key('desktop-output-strips'));
      final narrowEq = tester.getRect(key('desktop-eq-panel'));
      tester.view.physicalSize = const Size(1920, 1080);
      await tester.pumpAndSettle();
      final strips = tester.getRect(key('desktop-output-strips'));
      final eq = tester.getRect(key('desktop-eq-panel'));
      final analyzer = tester.getRect(key('desktop-analyzer-card'));
      final right = tester.getRect(key('desktop-overview-lower-right'));
      final left = tester.getRect(key('desktop-overview-lower-left'));
      expect(strips.width, greaterThan(narrowStrips.width));
      expect(eq.width, greaterThan(narrowEq.width));
      expect(eq.right, closeTo(1920 - 22, 1));
      expect(analyzer.right, closeTo(eq.right, 1));
      expect(
        strips.left,
        closeTo(tester.getRect(key('desktop-navigation')).right + 1 + 22, 1),
      );
      expect(eq.bottom, closeTo(strips.bottom, 2));
      expect(analyzer.top, closeTo(left.top, 2));
      // Round 62 gives the former connected-host footer space to the content.
      expect(key('desktop-connection-status'), findsNothing);
      expect(right.bottom, closeTo(1080 - 20, 1));
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final size in [
    const Size(1100, 700),
    const Size(1440, 900),
    const Size(1920, 1080),
  ]) {
    testWidgets(
      'Outputs has large functional strips and selected options only at $size',
      (tester) async {
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          await show(tester, size: size);
          final overviewTrack = trackRect(
            tester,
            key('desktop-volume-slider-${Adi2Addr.line}'),
          );
          final overviewVolume = tester.getRect(
            key('desktop-volume-${Adi2Addr.line}'),
          );
          final overviewTone = trackRect(
            tester,
            key('desktop-Bass-${Adi2Addr.line}-slider'),
          );
          final overviewRef = tester.getRect(
            key('desktop-ref-level-${Adi2Addr.line}'),
          );
          final overviewNav = tester.getRect(nav('overview'));
          final outputNav = tester.getRect(nav('outputs'));
          final inputNav = tester.getRect(nav('inputs'));
          expect(inputNav.top, greaterThan(overviewNav.bottom));
          expect(inputNav.bottom, lessThan(outputNav.top));
          await tester.tap(nav('outputs'));
          await tester.pumpAndSettle();
          expect(key('desktop-outputs-page'), findsOneWidget);
          expect(find.byType(EqPage), findsNothing);
          expect(find.byType(AnalyzerPanel), findsNothing);
          expect(key('desktop-device-setups'), findsNothing);
          for (final output in outputsFor(ctrl.variant)) {
            final address = output.address;
            expect(key('desktop-channel-$address'), findsOneWidget);
            for (final control in [
              'desktop-volume-slider-$address',
              'desktop-meter-$address',
              'desktop-balance-$address-slider',
              'desktop-Bass-$address-slider',
              'desktop-Treble-$address-slider',
              'desktop-ref-level-$address',
              if (address == Adi2Addr.ph12)
                'desktop-follow-source-$address'
              else
                'desktop-choice-$address-${OutIdx.source}',
            ]) {
              expect(key(control), findsOneWidget);
            }
          }
          final track = trackRect(
            tester,
            key('desktop-volume-slider-${Adi2Addr.line}'),
          );
          expect(track.height, greaterThan(overviewTrack.height));
          expect(track.width, greaterThan(overviewTrack.width));
          expect(
            tester.getRect(key('desktop-volume-${Adi2Addr.line}')).width,
            greaterThan(overviewVolume.width),
          );
          for (final tone in ['Bass', 'Treble']) {
            final toneTrack = trackRect(
              tester,
              key('desktop-$tone-${Adi2Addr.line}-slider'),
            );
            expect(toneTrack.width, greaterThan(overviewTone.width));
            expect(toneTrack.top, closeTo(track.top, 1));
            expect(toneTrack.bottom, closeTo(track.bottom, 1));
          }
          final outputRef = tester.getRect(
            key('desktop-ref-level-${Adi2Addr.line}'),
          );
          expect(outputRef.width, greaterThan(overviewRef.width));
          expect(outputRef.height, greaterThan(overviewRef.height));
          expect(
            outputRef.width,
            closeTo(
              tester.getRect(key('desktop-ref-row-${Adi2Addr.line}')).width,
              .01,
            ),
          );
          ctrl.set(Adi2Addr.line, OutIdx.autoRef, 1);
          await tester.pumpAndSettle();
          expect(
            tester.widget<Text>(key('desktop-ref-value-${Adi2Addr.line}')).data,
            isNot(contains('\n')),
          );
          expect(key('desktop-ref-auto-${Adi2Addr.line}'), findsOneWidget);
          await tester.tap(key('desktop-channel-${Adi2Addr.line}'));
          await tester.pumpAndSettle();
          expect(ctrl.selectedOutput, Adi2Addr.line);
          expect(key('desktop-options-source-status'), findsNothing);
          final options = find
              .ancestor(
                of: key('desktop-filters-${Adi2Addr.line}'),
                matching: find.byType(Column),
              )
              .first;
          expect(
            find.descendant(
              of: options,
              matching: find.text('${tr('DA-Filter')} · ${tr('Line Out')}'),
            ),
            findsOneWidget,
          );
          final mute = find.descendant(
            of: key('desktop-channel-${Adi2Addr.line}'),
            matching: key('desktop-option-${tr('Mute')}'),
          );
          final mutedBefore = ctrl.valueOr(Adi2Addr.line, OutIdx.mute, 0);
          await tester.tap(
            find.descendant(of: mute, matching: find.byType(DesktopToggle)),
          );
          await tester.pumpAndSettle();
          expect(ctrl.writes.last, (
            Adi2Addr.line,
            OutIdx.mute,
            mutedBefore == 0 ? 1 : 0,
          ));
          expect(tester.takeException(), isNull);
          await tester.tap(nav('overview'));
          await tester.pumpAndSettle();
          expect(find.byType(DesktopOverview), findsOneWidget);
          expect(key('desktop-eq-panel'), findsOneWidget);
        }
      },
      variant: macOS,
    );
  }

  testWidgets('Round 6 preset bank follows external device selection', (
    tester,
  ) async {
    await show(tester);
    ctrl.set(Adi2Addr.ph34 + 1, EqIdx2.presetSelect, 18);
    await tester.pumpAndSettle();
    expect(key('desktop-preset-17'), findsOneWidget);
    expect(key('desktop-preset-1'), findsNothing);
    await tester.tap(key('desktop-preset-bank-0'));
    await tester.pumpAndSettle();
    expect(key('desktop-preset-1'), findsOneWidget);
    ctrl.notifyListeners();
    await tester.pumpAndSettle();
    expect(key('desktop-preset-1'), findsOneWidget); // browsing is retained
    ctrl.set(Adi2Addr.ph34 + 1, EqIdx2.presetSelect, 20);
    await tester.pumpAndSettle();
    expect(key('desktop-preset-19'), findsOneWidget);
    expect(ctrl.loadedPresets, isEmpty); // bank changes never load a preset
    await tester.tap(key('desktop-preset-20'));
    await tester.pumpAndSettle();
    expect(ctrl.loadedPresets, [(Adi2Addr.ph34 + 1, 21)]);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Round 6 complete EQ frequency labels fit the plot', (
    tester,
  ) async {
    await show(tester);
    final paint = find.descendant(
      of: find.byType(EqPlot),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter?.semanticsBuilder != null,
      ),
    );
    expect(paint, findsOneWidget);
    final size = tester.getSize(paint);
    final labels = tester.widget<CustomPaint>(paint).painter!.semanticsBuilder!(
      size,
    );
    expect(labels.map((label) => label.properties.label), [
      '20',
      '50',
      '100',
      '200',
      '500',
      '1k',
      '2k',
      '5k',
      '10k',
      '20k',
    ]);
    for (final label in labels) {
      expect(label.rect.left, greaterThanOrEqualTo(0));
      expect(label.rect.right, lessThanOrEqualTo(size.width));
      expect(label.rect.bottom, lessThanOrEqualTo(size.height));
    }
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Round 41 dBu stays in the channel header without a MUTE badge', (
    tester,
  ) async {
    ctrl.set(Adi2Addr.ph34, OutIdx.mute, 1);
    await show(tester);
    final channel = key('desktop-channel-${Adi2Addr.ph34}');
    final title = find.descendant(
      of: channel,
      matching: find.text('Phones 3/4'),
    );
    // Kein MUTE-Abzeichen mehr in der Titelzeile (Nutzerwunsch).
    expect(key('desktop-mute-badge-${Adi2Addr.ph34}'), findsNothing);
    final dbu = key('desktop-dbu-${Adi2Addr.ph34}');
    // Round 43 uses one common smaller font beside the channel name.
    expect(tester.getRect(dbu).top, closeTo(tester.getRect(title).top, .01));
    expect(
      tester.getBottomLeft(dbu).dy,
      lessThan(
        trackRect(tester, key('desktop-volume-slider-${Adi2Addr.ph34}')).top,
      ),
    );
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    testWidgets(
      'Round 15 inline AUTO, compact Ref/Level and channel geometry at $size',
      (tester) async {
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          ctrl.values[Adi2Addr.line << 8 | OutIdx.autoRef] = 1;
          ctrl.values[Adi2Addr.line << 8 | OutIdx.refLevel] = 1;
          await show(tester, size: size, compactScale: true);
          for (final page in ['overview', 'outputs']) {
            await tester.tap(nav(page));
            await tester.pumpAndSettle();
            for (final output in outputsFor(ctrl.variant)) {
              final address = output.address;
              final channel = key('desktop-channel-$address');
              final header = key('desktop-channel-header-$address');
              final dbu = key('desktop-dbu-$address');
              expect(
                find.descendant(of: header, matching: dbu),
                findsOneWidget,
              );
              final title = find.descendant(
                of: header,
                matching: find.text(output.name),
              );
              // Round 43 returns the readout to the name's top line.
              expect(
                tester.getRect(dbu).top,
                closeTo(tester.getRect(title).top, .01),
              );
              expect(
                tester.widget<Text>(dbu).style!.fontSize,
                desktopFontSize(11),
              );
              expect(
                tester.getRect(dbu).right,
                closeTo(tester.getRect(header).right, .01),
              );
              expect(tester.widget<Text>(dbu).textAlign, TextAlign.right);
              final box = tester.renderObject<RenderBox>(channel);
              final scale = box.getTransformTo(null).entry(1, 1).abs();
              final balance = trackRect(
                tester,
                key('desktop-balance-$address-slider'),
              );
              expect(
                tester.getRect(channel).bottom - balance.bottom,
                greaterThanOrEqualTo(8 * scale),
              );
              if (page == 'overview') {
                final label = key('desktop-ref-label-$address');
                final ref = tester.renderObject<RenderParagraph>(
                  find.descendant(of: label, matching: find.text(tr('Ref'))),
                );
                final level = tester.renderObject<RenderParagraph>(
                  find.descendant(of: label, matching: find.text(tr('Level'))),
                );
                // Baseline queries outside layout/paint must use dry layout.
                // Keep the real paragraph constraints and canvas transform so
                // the assertion still measures the visible baseline spacing.
                final firstBaseline = ref
                    .localToGlobal(
                      Offset(
                        0,
                        ref.getDryBaseline(
                          ref.constraints,
                          TextBaseline.alphabetic,
                        )!,
                      ),
                    )
                    .dy;
                final secondBaseline = level
                    .localToGlobal(
                      Offset(
                        0,
                        level.getDryBaseline(
                          level.constraints,
                          TextBaseline.alphabetic,
                        )!,
                      ),
                    )
                    .dy;
                final fontSize = ref.textScaler.scale(
                  ref.text.style!.fontSize!,
                );
                final scaledFontSize =
                    (ref.localToGlobal(Offset(0, fontSize)) -
                            ref.localToGlobal(Offset.zero))
                        .distance;
                expect(secondBaseline - firstBaseline, greaterThan(0));
                expect(
                  secondBaseline - firstBaseline,
                  lessThanOrEqualTo(1.2 * scaledFontSize),
                );
              }
            }
            final value = key('desktop-ref-value-${Adi2Addr.line}');
            expect(tester.widget<Text>(value).data, '+13 dBu');
            expect(tester.widget<Text>(value).maxLines, 1);
            final paragraph = tester.renderObject<RenderParagraph>(value);
            final painter = TextPainter(
              text: paragraph.text,
              textDirection: paragraph.textDirection,
              textScaler: paragraph.textScaler,
            )..layout(maxWidth: paragraph.size.width);
            final lines = painter.computeLineMetrics();
            expect(lines, hasLength(1));
            final badge = key('desktop-ref-auto-${Adi2Addr.line}');
            final badgeText = find.descendant(
              of: badge,
              matching: find.text(tr('AUTO')),
            );
            expect(badgeText, findsOneWidget);
            expect(
              tester.getRect(badge).right,
              lessThan(tester.getRect(value).left),
            );
            expect(
              tester.getCenter(badge).dy,
              closeTo(tester.getCenter(value).dy, .01),
            );
            final badgeWidget = tester.widget<Container>(badge);
            final decoration = badgeWidget.decoration! as BoxDecoration;
            expect(decoration.borderRadius, isNull);
            expect((decoration.border! as Border).top.color, Palette.amber);
            final badgeStyle = tester.widget<Text>(badgeText).style!;
            expect(badgeStyle.color, Palette.amber);
            expect(
              badgeStyle.fontSize,
              lessThan(paragraph.text.style!.fontSize!),
            );
            painter.dispose();
            // Reduced field height leaves more of the fixed canvas for faders.
            expect(
              tester.getSize(key('desktop-ref-level-${Adi2Addr.line}')).height,
              lessThan(
                page == 'overview' ? 2 * desktopFontSize(12) * 1.1 + 6 : 40,
              ),
            );
            expect(tester.takeException(), isNull);
          }
        }
      },
      variant: macOS,
    );

    testWidgets(
      'Round 7 channel fields, header controls and preset segment at $size',
      (tester) async {
        ctrl.values[Adi2Addr.line << 8 | OutIdx.autoRef] = 1;
        ctrl.values[Adi2Addr.line << 8 | OutIdx.refLevel] = 1;
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          await show(tester, size: size);
          expect(find.textContaining(tr('Meter vor Mute')), findsNothing);
          for (final output in outputsFor(ctrl.variant)) {
            final address = output.address;
            final fader = tester.getRect(key('desktop-volume-$address'));
            final meter = tester.getRect(key('desktop-meter-$address'));
            expect(meter.left - fader.right, inInclusiveRange(0, 6));
            final channel = key('desktop-channel-$address');
            for (final label in ['Mute', 'Dim']) {
              final field = find.descendant(
                of: channel,
                matching: key('desktop-option-${tr(label)}'),
              );
              final toggle = find.descendant(
                of: field,
                matching: find.byType(DesktopToggle),
              );
              final indicator = find.descendant(
                of: toggle,
                matching: find.byType(AnimatedContainer),
              );
              final text = find.descendant(
                of: toggle,
                matching: find.text(tr(label)),
              );
              expect(
                tester.getRect(indicator).right,
                lessThan(tester.getRect(text).left),
              );
              expect(
                tester.getCenter(indicator).dy,
                closeTo(tester.getCenter(text).dy, 2),
              );
              // Minimum height is in the fixed 1440×900 desktop canvas;
              // getRect includes the whole-window scale at smaller sizes.
              expect(tester.getSize(field).height, greaterThanOrEqualTo(25));
              expect(
                find.descendant(
                  of: field,
                  matching: find.byIcon(Icons.more_vert),
                ),
                findsOneWidget,
              );
            }
            final ref = key('desktop-ref-label-$address');
            expect(
              find.descendant(of: ref, matching: find.text(tr('Ref'))),
              findsOneWidget,
            );
            expect(
              find.descendant(of: ref, matching: find.text(tr('Level'))),
              findsOneWidget,
            );
            expect(
              tester.getRect(ref).right,
              lessThan(tester.getRect(key('desktop-ref-level-$address')).left),
            );
          }
          final value = tester.widget<Text>(
            key('desktop-ref-value-${Adi2Addr.line}'),
          );
          expect(value.data, '+13 dBu');
          expect(value.maxLines, 1);
          expect(key('desktop-ref-auto-${Adi2Addr.line}'), findsOneWidget);
          final header = tester.getRect(key('desktop-eq-header'));
          for (final control in [
            'desktop-eq-enable',
            'desktop-eq-clear',
            'desktop-dual-eq-toggle',
            'desktop-bt-toggle',
          ]) {
            final rect = tester.getRect(key(control));
            expect(rect.top, greaterThanOrEqualTo(header.top));
            expect(rect.bottom, lessThanOrEqualTo(header.bottom));
          }
          final primary = tester.getRect(key('desktop-eq-controls-primary'));
          final secondary = tester.getRect(
            key('desktop-eq-controls-secondary'),
          );
          expect(
            secondary.top - primary.bottom,
            closeTo(4 * primary.height / 28, .01),
          );
          expect(primary.right, closeTo(secondary.right, .01));
          await tester.tap(key('desktop-preset-bank-0'));
          await tester.pumpAndSettle();
          final active = tester.widget<TextButton>(
            key('desktop-preset-bank-0'),
          );
          expect(active.style!.side!.resolve({})!.color, Palette.amber);
          expect(
            active.style!.backgroundColor!.resolve({}),
            Palette.amber.withValues(alpha: 0.20),
          );
          await tester.tap(key('desktop-preset-bank-1'));
          await tester.pumpAndSettle();
          final second = tester.widget<TextButton>(
            key('desktop-preset-bank-1'),
          );
          expect(second.style!.side!.resolve({})!.color, Palette.amber);
          expect(ctrl.loadedPresets, isEmpty);
          final filter = key('desktop-filter-${Adi2Addr.ph34}-0');
          final filterText = find.descendant(
            of: filter,
            matching: find.byType(Text),
          );
          expect(tester.widget<Text>(filterText).data, contains('SD\nSharp'));
          final paragraph = tester.renderObject<RenderParagraph>(filterText);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(key('desktop-analyzer-fullscreen'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        ctrl.set(Adi2Addr.line, OutIdx.autoRef, 0);
        await tester.pumpAndSettle();
        expect(key('desktop-ref-auto-${Adi2Addr.line}'), findsNothing);
        expect(
          tester.widget<Text>(key('desktop-ref-value-${Adi2Addr.line}')).data,
          '+13 dBu',
        );
        expect(
          tester
              .widget<Text>(key('desktop-ref-value-${Adi2Addr.line}'))
              .maxLines,
          1,
        );
      },
      variant: macOS,
    );

    testWidgets('Round 7 Outputs opens and closes EQ and Analyzer at $size', (
      tester,
    ) async {
      final windows = _Windows();
      addTearDown(windows.dispose);
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        await show(tester, size: size, windows: windows);
        await tester.tap(nav('outputs'));
        await tester.pumpAndSettle();
        expect(key('desktop-auxiliary-windows'), findsOneWidget);
        for (final kind in [AuxiliaryWindow.eq, AuxiliaryWindow.analyzer]) {
          final button = key('desktop-window-${kind.name}');
          final rect = tester.getRect(button);
          expect(rect.bottom, lessThanOrEqualTo(size.height));
          expect(button.hitTestable(), findsOneWidget);
          final label = kind == AuxiliaryWindow.eq
              ? tr('EQ in eigenem Fenster öffnen')
              : tr('Analyzer in eigenem Fenster öffnen');
          expect(find.byTooltip(label), findsOneWidget);
          expect(
            find.descendant(of: button, matching: find.text(tr('Geschlossen'))),
            findsOneWidget,
          );
          expect(
            find.descendant(of: button, matching: find.text(tr('Öffnen'))),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: button,
              matching: find.text(
                kind == AuxiliaryWindow.eq ? tr('EQ') : tr('Analyzer'),
              ),
            ),
            findsOneWidget,
          );
          final other = tester.getRect(
            key(
              'desktop-window-${kind == AuxiliaryWindow.eq ? 'analyzer' : 'eq'}',
            ),
          );
          expect(rect.width, closeTo(other.width, .01));
          expect(rect.height, closeTo(other.height, .01));
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(windows.opened.last, kind);
          expect(windows.isOpen(kind), isTrue);
          final close = kind == AuxiliaryWindow.eq
              ? tr('EQ · Fenster schließen')
              : tr('Analyzer · Fenster schließen');
          expect(find.byTooltip(close), findsOneWidget);
          expect(
            find.descendant(of: button, matching: find.text(tr('Offen'))),
            findsOneWidget,
          );
          expect(
            find.descendant(of: button, matching: find.text(tr('Schließen'))),
            findsOneWidget,
          );
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(windows.closed.last, kind);
          expect(windows.isOpen(kind), isFalse);
        }
        expect(tester.takeException(), isNull);
        await tester.tap(nav('overview'));
        await tester.pumpAndSettle();
      }
    }, variant: macOS);
  }

  testWidgets(
    'Round 7 desktop EQ window reuses EqPage and follows its output selector',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: DesktopEqWindow(controller: ctrl)),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<EqPage>(find.byType(EqPage)).desktop, isTrue);
      await tester.tap(key('desktop-eq-window-output'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(tr('Line Out')).last);
      await tester.pumpAndSettle();
      expect(ctrl.selectedOutput, Adi2Addr.line);
      expect(
        tester.widget<EqPage>(find.byType(EqPage)).channelAddr,
        Adi2Addr.line,
      );
      await tester.tap(key('desktop-eq-enable'));
      await tester.pumpAndSettle();
      expect(ctrl.writes.last, (Adi2Addr.line + 1, EqIdx2.enable, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
    variant: macOS,
  );

  testWidgets('Round 7 Analyzer fullscreen returns to the overview', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(key('desktop-analyzer-fullscreen'));
    await tester.pumpAndSettle();
    expect(key('analyzer-fullscreen-toolbar'), findsNothing);
    expect(key('desktop-analyzer-title'), findsOneWidget);
    expect(
      tester.widget<Text>(key('desktop-analyzer-title')).data,
      contains('Loopback:'),
    );
    expect(
      find.ancestor(
        of: key('desktop-analyzer-title'),
        matching: find.byType(Tooltip),
      ),
      findsNothing,
    );
    expect(key('desktop-analyzer-fullscreen-exit'), findsOneWidget);
    await tester.tap(key('desktop-analyzer-settings'));
    await tester.pumpAndSettle();
    expect(key('desktop-analyzer-settings-popover'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tapAt(const Offset(10, 500));
    await tester.pumpAndSettle();
    await tester.tap(key('desktop-analyzer-fullscreen-exit'));
    await tester.pumpAndSettle();
    expect(
      find.ancestor(
        of: key('desktop-analyzer-title'),
        matching: find.byType(Tooltip),
      ),
      findsNothing,
    );
    expect(key('desktop-analyzer-fullscreen').hitTestable(), findsOneWidget);
    expect(ctrl.writes, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final mode in ['overview', 'fullscreen', 'window', 'smart']) {
    testWidgets(
      'Round 7 $mode peak markers retain their color in bars and line modes',
      (tester) async {
        await AppSettings.instance.setAnalyzerColor(1);
        await AppSettings.instance.setDesktopDesign(
          mode != 'smart' && mode != 'window',
        );
        final analyzer = _Analyzer();
        addTearDown(analyzer.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1440, 900);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: AnalyzerPanel(
                controller: analyzer,
                expanded: true,
                desktopOverview: mode == 'overview' || mode == 'fullscreen',
                desktopPeaks: mode == 'window',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (mode == 'fullscreen') {
          await tester.tap(key('desktop-analyzer-fullscreen'));
          await tester.pumpAndSettle();
        }
        analyzer
          ..status = AnalyzerStatus.running
          ..frame = AnalyzerFrame(
            sampleRate: 48000,
            spectrum: List.filled(1025, -30),
            peak: const [-12, -13],
            rms: const [-20, -21],
            clipped: const [false, false],
          );
        analyzer.bands
          ..values = List.filled(analyzer.bandResolution.count, -30)
          ..held = List.filled(analyzer.bandResolution.count, -12);
        analyzer.spectrum
          ..values = List.filled(1025, -30)
          ..held = List.filled(1025, -12);
        analyzer.setPeakHold(true);
        for (final bars in [true, false]) {
          analyzer.setBars(bars);
          await tester.pumpAndSettle();
          final plot = key('analyzer-spectrum');
          final dynamic painter = tester.widget<CustomPaint>(plot).painter!;
          // Spitzen folgen in allen Ansichten der gewählten Analyzer-Farbe.
          final Color expected = Color.lerp(
            analyzerColor(ctrl),
            Colors.white,
            0.55,
          )!;
          expect(painter.peakColor, expected);
          if (mode == 'window') {
            expect(painter.color, isNot(Palette.amber));
          }
          if (mode == 'fullscreen') expect(painter.desktop, isTrue);
          final pattern = paints;
          if (bars) {
            pattern.line(color: expected);
          } else {
            pattern.path(color: painter.color);
            pattern.path(color: expected);
          }
          expect(
            (Canvas canvas) => painter.paint(canvas, tester.getSize(plot)),
            pattern,
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      },
      variant: macOS,
    );
  }

  testWidgets('Desktop preset buttons and EQ labels are centered and fit', (
    tester,
  ) async {
    await show(tester);
    for (var slot = 1; slot <= 10; slot++) {
      final preset = key('desktop-preset-$slot');
      expect(tester.getSize(preset).height, greaterThanOrEqualTo(52));
      final texts = find.descendant(of: preset, matching: find.byType(Text));
      final rows = texts
          .evaluate()
          .map((e) => find.byWidget(e.widget))
          .toList();
      expect(
        tester.getTopLeft(rows[1]).dy - tester.getBottomLeft(rows[0]).dy,
        greaterThanOrEqualTo(3),
      );
      expect(
        (tester.getRect(rows.first).top + tester.getRect(rows.last).bottom) / 2,
        closeTo(tester.getCenter(preset).dy, .01),
      );
      for (final text in texts.evaluate()) {
        expect(
          tester.getCenter(find.byWidget(text.widget)).dx,
          closeTo(tester.getCenter(preset).dx, .01),
        );
      }
    }
    for (var band = 0; band < 7; band++) {
      final badge = key('desktop-eq-band-badge-$band');
      expect(tester.getSize(badge), const Size(18, 18));
      final text = find.descendant(of: badge, matching: find.byType(Text));
      expect(
        (tester.getCenter(text) - tester.getCenter(badge)).distance,
        lessThan(.01),
      );
      expect(tester.widget<Text>(text).style!.height, 1);
      expect(
        tester.widget<Text>(text).style!.leadingDistribution,
        TextLeadingDistribution.even,
      );
      for (final value in ['Freq', 'Gain', 'Q']) {
        final cell = key('desktop-eq-$band-$value');
        if (cell.evaluate().isEmpty) continue;
        final label = find.descendant(of: cell, matching: find.byType(Text));
        final layout = find.descendant(
          of: cell,
          matching: find.byType(LayoutBuilder),
        );
        final content = tester.getRect(layout);
        final buttons = find.descendant(
          of: cell,
          matching: find.byType(IconButton),
        );
        expect(buttons, findsNWidgets(2));
        final minus = tester.getRect(buttons.first);
        final plus = tester.getRect(buttons.last);
        final valueArea = Rect.fromLTRB(
          minus.right,
          content.top,
          plus.left,
          content.bottom,
        );
        expect(
          (tester.getCenter(label) - valueArea.center).distance,
          lessThan(.01),
        );
        expect(content.contains(minus.center), isTrue);
        expect(content.contains(plus.center), isTrue);
        expect(minus.center.dy, closeTo(plus.center.dy, .01));
        expect(
          (minus.center.dx + plus.center.dx) / 2,
          closeTo(content.center.dx, .01),
        );
      }
    }
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Desktop limit reuses protection content in a popup and marks only active limits',
    (tester) async {
      await show(tester);
      final a = Adi2Addr.ph34;
      final limit = key('desktop-limit-$a');
      expect(limit, findsOneWidget);
      expect(
        find.descendant(of: limit, matching: find.text(tr('Aus'))),
        findsOneWidget,
      );
      expect(key('desktop-limit-marker-$a'), findsNothing);
      final route = ModalRoute.of(tester.element(limit));
      await tester.tap(limit);
      await tester.pumpAndSettle();
      expect(key('desktop-limit-popover-$a'), findsOneWidget);
      expect(find.byType(ProtectionContent), findsOneWidget);
      expect(find.byType(ProtectionPage), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(ModalRoute.of(tester.element(limit)), same(route));
      expect(
        ModalRoute.of(tester.element(find.byType(ProtectionContent))),
        isA<DialogRoute<void>>(),
      );
      await tester.tap(find.text(tr('Obergrenze aktiv')));
      await tester.pumpAndSettle();
      expect(ctrl.opts.of(a).limitDbu, isNotNull);
      await tester.tapAt(const Offset(10, 500));
      await tester.pumpAndSettle();
      expect(key('desktop-limit-marker-$a'), findsNothing);
      expect(
        tester.widget<CustomPaint>(key('desktop-limit-zone-$a')).painter,
        isNotNull,
      );
      expect(key('desktop-limit-marker-${Adi2Addr.line}'), findsNothing);
      expect(
        tester
            .widget<CustomPaint>(key('desktop-limit-zone-${Adi2Addr.line}'))
            .painter,
        isNull,
      );
      ctrl.hitLimit = true;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      expect(key('desktop-limit-hit-$a'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Desktop tone values use two centered rows and volume has a small sign',
    (tester) async {
      await show(tester);
      final a = Adi2Addr.ph34;
      final sign = key('desktop-volume-sign-$a');
      final number = key('desktop-volume-number-$a');
      expect(tester.widget<Text>(sign).data, '-');
      expect(tester.widget<Text>(number).data, '30,0');
      expect(
        tester.widget<Text>(sign).style!.fontSize,
        lessThan(tester.widget<Text>(number).style!.fontSize!),
      );
      expect(
        tester.getTopLeft(number).dx - tester.getTopRight(sign).dx,
        closeTo(
          3 *
              tester
                  .renderObject<RenderBox>(sign)
                  .getTransformTo(null)
                  .entry(0, 0)
                  .abs(),
          .01,
        ),
      );
      for (final tone in ['Bass', 'Treble']) {
        final value = key('desktop-$tone-$a-value');
        final unit = key('desktop-$tone-$a-unit');
        expect(tester.widget<Text>(value).data, isNot(contains('dB')));
        expect(tester.widget<Text>(unit).data, 'dB');
        expect(
          tester.getRect(unit).top,
          greaterThan(tester.getRect(value).bottom),
        );
        expect(
          tester.getCenter(unit).dx,
          closeTo(tester.getCenter(value).dx, .01),
        );
      }
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final sdLd in [false, true]) {
    testWidgets(
      'Desktop AK filter buttons follow availability (SD LD: $sdLd)',
      (tester) async {
        await tester.runAsync(
          () => AppSettings.instance.setDaFilterSdLd(ctrl.deviceSerial!, sdLd),
        );
        await show(tester);
        final a = Adi2Addr.ph34;
        final filters = key('desktop-filters-$a');
        final def = outputParams(
          ctrl.variant,
          phones: true,
        ).firstWhere((d) => d.index == OutIdx.daFilter);
        expect(
          find.descendant(of: filters, matching: find.byType(OutlinedButton)),
          findsNWidgets(sdLd ? 6 : 5),
        );
        expect(key('desktop-choice-$a-${OutIdx.daFilter}'), findsNothing);
        expect(key('desktop-options-source-status'), findsNothing);
        expect(find.textContaining('${tr('Quelle')}: '), findsNothing);
        for (var value = def.min; value <= def.max; value++) {
          if (ctrl.isParamValueDisabled(a, def.index, value)) continue;
          final button = key('desktop-filter-$a-$value');
          expect(
            find.descendant(
              of: button,
              matching: find.text(def.format(value).replaceAll(' ', '\n')),
            ),
            findsOneWidget,
          );
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(ctrl.writes.last, (a, OutIdx.daFilter, value));
          expect(
            tester
                .widget<OutlinedButton>(button)
                .style!
                .side!
                .resolve({})!
                .color,
            Palette.amber,
          );
        }
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  testWidgets(
    'Desktop autostart exists only with a host bridge and follows external changes',
    (tester) async {
      await show(tester);
      await tester.tap(key('desktop-settings'));
      await tester.pumpAndSettle();
      final toggle = key('desktop-autostart');
      expect(toggle, findsNothing);
      var enabled = false;
      final writes = <bool>[];
      final bridge = DesktopAutostart(
        read: () async => enabled,
        write: (value) async {
          writes.add(value);
          enabled = value;
        },
      );
      addTearDown(() {
        DesktopAutostart.registration.value = null;
        bridge.dispose();
      });
      await bridge.refresh();
      DesktopAutostart.registration.value = bridge;
      await tester.pumpAndSettle();
      expect(tester.widget<DesktopToggle>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(writes, [true]);
      expect(enabled, isTrue);
      expect(tester.widget<DesktopToggle>(toggle).value, isTrue);
      // The tray uses the same operation and listeners.
      await bridge.setEnabled(false);
      await tester.pumpAndSettle();
      expect(tester.widget<DesktopToggle>(toggle).value, isFalse);
      enabled = true;
      await bridge.refresh();
      await tester.pumpAndSettle();
      expect(tester.widget<DesktopToggle>(toggle).value, isTrue);
      DesktopAutostart.registration.value = null;
      await tester.pumpAndSettle();
      expect(toggle, findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Standalone desktop app keeps Compact', (tester) async {
    ctrl.embedded = false;
    await show(tester);
    expect(key('desktop-shell'), findsNothing);
    expect(key('design-smart'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Android has neither desktop UI nor the host-only setting', (
    tester,
  ) async {
    await show(tester);
    expect(key('desktop-shell'), findsNothing);
    expect(key('design-smart'), findsNothing);
    await tester.pumpWidget(
      MaterialApp(
        home: AppSettingsPage(ctrl: ctrl, np: np),
      ),
    );
    await tester.pumpAndSettle();
    expect(key('desktop-design-setting'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
