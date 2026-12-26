import 'support/desktop_typography.dart';

import 'package:adi2_remote/ui/riaa_section.dart';
import 'package:adi2_remote/ui/desktop/desktop_sync_data.dart';

import 'support/desktop_pump.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:adi2_remote/ui/desktop/desktop_eq_window.dart';

import 'package:adi2_remote/analyzer/header_content.dart';
import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/backup.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_library.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/protocol/usb_record_channels.dart';
import 'package:adi2_remote/ui/backup_page.dart';
import 'package:adi2_remote/ui/eq_page.dart';
import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/param_tile.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/setups_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {}
}

class _Controller extends Adi2Controller {
  _Controller(this.deviceVariant, HostClient host)
    : values = offlineDefaults(deviceVariant),
      super(host: host) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
    status = Adi2Status(List<int>.filled(13, 0)..[9] = 2);
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  bool remote = true, local = true, ess = false, confirmedRoutes = true;
  bool autoMuteLine = false, dualUnknown = false;
  final requestedReadbacks = <List<int>>[];
  @override
  Future<bool> refreshConfirmedValues({List<int>? requiredKeys}) async {
    requestedReadbacks.add(requiredKeys ?? []);
    return false;
  }

  final unconfirmedLoopbacks = <int>{};
  @override
  bool autoMuted(int address) =>
      (autoMuteLine && address == Adi2Addr.line) || super.autoMuted(address);
  String? serial = '12345678';
  final loadedSetups = <int>[];
  final savedSetups = <int>[];
  int factoryLoads = 0;
  @override
  void loadFactory() => factoryLoads++;
  final loadedPresets = <(int, int)>[];
  final writes = <(int, int, int)>[];
  final eqWrites = <(int, int, int)>[];
  (int, int, int, String, bool)? stored;
  (int, String)? renamedSetup;
  (Adi2Backup, bool)? restored;
  @override
  bool get embeddedHost => true;
  @override
  bool get usesLocalHost => local;
  @override
  bool get viaHost => remote;
  @override
  bool get hasEss => ess || deviceVariant.isPro4;
  @override
  String? get deviceSerial => serial;
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int? confirmedValue(int address, int index) =>
      confirmedRoutes &&
          !(dualUnknown && address == Adi2Addr.device && index == 8) &&
          !(index == OutIdx.loopback && unconfirmedLoopbacks.contains(address))
      ? value(address, index)
      : null;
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
  Future<void> refreshCcMode() async {}
  @override
  Future<void> loadSetup(int n) async => loadedSetups.add(n);
  @override
  Future<void> saveSetup(int n) async => savedSetups.add(n);
  @override
  Future<void> renameSetup(int n, String name) async {
    renamedSetup = (n, name);
    names[0x20 + n] = name;
    notifyListeners();
  }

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
        name: names[slot + 1] ?? 'Device ${slot + 1}',
        empty: false,
        dual: false,
        left: {4: -2},
        right: {},
      ),
  ];
  @override
  Future<void> storeEqPreset(
    int left,
    int right,
    int slot,
    String name,
    bool dual,
  ) async {
    stored = (left, right, slot, name, dual);
    names[slot + 1] = name;
    notifyListeners();
  }

  @override
  Future<void> storeEqPresetData(
    int n,
    Map<int, int> left,
    Map<int, int> right,
    bool dual,
    String name,
  ) async {
    names[n + 1] = name;
    notifyListeners();
  }

  @override
  Future<int> restoreBackup(
    Adi2Backup backup, {
    bool withPresets = false,
  }) async {
    restored = (backup, withPresets);
    return 1;
  }
}

class _Analyzer extends AnalyzerController {
  bool fresh = true;
  final pairs = <int, AnalyzerFrame>{};
  @override
  AnalyzerFrame? pairFrame(int pair) => pairs[pair] ?? super.pairFrame(pair);
  @override
  Object? clipRevision(int pair) => pairs[pair] ?? super.clipRevision(pair);
  int revision = 1;
  final owners = <Object>{};
  @override
  bool get hasFreshLevels => fresh;
  @override
  int get levelRevision => revision;
  // Frames and freshness are supplied by this fixture, without host capture.
  @override
  Future<void> setHostSource(
    HostClient? host, {
    Object? deviceIdentity,
    bool available = true,
  }) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
  @override
  Future<void> setActiveFor(Object owner, bool active) async {
    if (active) {
      owners.add(owner);
    } else {
      owners.remove(owner);
    }
  }

  void emit() {
    revision++;
    notifyListeners();
  }
}

/// Echte Datei-I/O (Backups, App-Presets) laufen im Test nur in runAsync.
Future<void> settleIo(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadDesktopFonts);
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  late Directory directory;
  late _Controller ctrl;
  late _Host host;
  late NowPlaying np;
  late AppLanguage language;
  Finder key(String name) => find.byKey(ValueKey(name));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setHeaderContent(HeaderContent.none);
    await AppSettings.instance.setAutoFullscreenEq(false);
    language = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('adi2_desktop_pages_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    host = _Host();
    ctrl = _Controller(Adi2Variant.pro, host);
    np = NowPlaying(hostOnly: true);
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

  Future<void> settle(WidgetTester tester) => pumpDesktopIo(tester);

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    bool fullHost = false,
    List<DesktopHostDevice> midiDevices = const [],
    Future<void> Function(String)? onSelectMidiDevice,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
    await tester.pumpWidget(
      DesktopHostActions(
        clientCount: fullHost ? 4 : 2,
        version: '1.3.1+11',
        devices: midiDevices,
        selectedDevice: midiDevices.firstOrNull?.id,
        onSelectDevice: onSelectMidiDevice,
        clients: [
          const DesktopHostClient(name: 'Wohnzimmer', type: 'Android'),
          const DesktopHostClient(name: 'Mobil', type: 'iPhone'),
          if (fullHost) ...[
            const DesktopHostClient(name: 'Studio', type: 'Windows'),
            const DesktopHostClient(name: 'Tablet', type: 'iPad'),
          ],
        ],
        onPair: () {},
        child: MaterialApp(
          theme: buildTheme(),
          // Match the embedded host's fixed desktop canvas, including resizes.
          builder: (context, child) =>
              DesktopCompactScale(preferDesktop: true, child: child!),
          home: HomePage(ctrl: ctrl, np: np, updatesReady: false),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> nav(WidgetTester tester, String page) async {
    await tester.tap(key('desktop-nav-$page'));
    await settle(tester);
  }

  testWidgets(
    'Header selects devices; connected status shows the model as text locally and remotely',
    (tester) async {
      const devices = [
        DesktopHostDevice(id: 'a', label: 'ADI-2 DAC …01'),
        DesktopHostDevice(id: 'b', label: 'ADI-2/4 Pro SE …02'),
      ];
      String? selected;
      await show(
        tester,
        midiDevices: devices,
        onSelectMidiDevice: (id) async {
          selected = id;
        },
      );
      await tester.tap(key('desktop-header-device-choice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ADI-2/4 Pro SE …02 · ${tr('Verbunden')}'));
      await tester.pumpAndSettle();
      expect(selected, 'b');
      await nav(tester, 'status');
      for (final local in [true, false]) {
        ctrl.local = local;
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        final model = find.ancestor(
          of: find.descendant(
            of: key('desktop-status-page'),
            matching: find.text(tr('Modell')),
          ),
          matching: find.byType(DesktopInfoRow),
        );
        expect(model, findsOneWidget);
        expect(tester.widget<DesktopInfoRow>(model).valueWidget, isNull);
        expect(
          find.descendant(of: model, matching: find.text(ctrl.deviceLabel)),
          findsOneWidget,
        );
        expect(key('desktop-status-device-choice'), findsNothing);
      }
      expect(
        find.descendant(
          of: key('desktop-status-page'),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  Rect trackRect(WidgetTester tester, Finder slider) {
    final box = tester.renderObject<RenderBox>(slider);
    final theme = SliderTheme.of(tester.element(slider));
    final track = theme.trackShape!.getPreferredRect(
      parentBox: box,
      sliderTheme: theme,
    );
    return MatrixUtils.transformRect(box.getTransformTo(null), track);
  }

  void expectEqHeader(WidgetTester tester) {
    final header = tester.getRect(key('desktop-eq-header'));
    final primary = tester.getRect(key('desktop-eq-controls-primary'));
    final secondary = tester.getRect(key('desktop-eq-controls-secondary'));
    final scale = primary.height / 28;
    expect(tester.getSize(key('desktop-eq-header')).height, 60);
    expect(primary.top, closeTo(header.top, .01));
    expect(primary.right, closeTo(secondary.right, .01));
    expect(secondary.top - primary.bottom, closeTo(4 * scale, .01));
    expect(secondary.height, closeTo(primary.height, .01));
    expect(secondary.bottom, closeTo(header.bottom, .01));
    expect(
      tester.getCenter(key('desktop-eq-subtitle')).dy,
      closeTo(secondary.center.dy, .01),
    );
    double baseline(String name) {
      final box = tester.renderObject<RenderBox>(key(name));
      return box
          .localToGlobal(
            // Outside layout/paint, query the baseline with the laid-out
            // constraints through Flutter's dry-layout API.
            Offset(
              0,
              box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!,
            ),
          )
          .dy;
    }

    expect(
      baseline('desktop-eq-title'),
      closeTo(baseline('desktop-eq-output-title'), .01),
    );
    for (final name in [
      'desktop-eq-enable',
      'desktop-eq-clear',
      'desktop-dual-eq-toggle',
      'desktop-bt-toggle',
    ]) {
      expect(tester.getRect(key(name)).height, closeTo(primary.height, .01));
    }
    expect(
      tester.getRect(find.byType(EqPlot)).top,
      closeTo(header.bottom, .01),
    );
  }

  for (final deviceVariant in Adi2Variant.values) {
    testWidgets(
      '${deviceVariant.name}: Limit frame follows active state in overview and outputs',
      (tester) async {
        ctrl.dispose();
        // Disposing the controller also disposes its host client.
        host = _Host();
        ctrl = _Controller(deviceVariant, host);
        await show(tester);
        for (final page in ['overview', 'outputs']) {
          await nav(tester, page);
          for (final output in outputsFor(deviceVariant)) {
            final a = output.address;
            final limit = key('desktop-limit-$a');
            for (final active in [false, true, false]) {
              ctrl.opts.of(a).limitDbu = active ? -12 : null;
              ctrl.notifyListeners();
              await tester.pumpAndSettle();
              final button = tester.widget<OutlinedButton>(limit);
              for (final states in [
                <WidgetState>{},
                {WidgetState.hovered},
                {WidgetState.focused},
              ]) {
                expect(
                  button.style!.side!.resolve(states)!.color,
                  active ? Palette.amber : Palette.line,
                );
                expect(
                  button.style!.backgroundColor!.resolve(states),
                  active
                      ? Palette.amber.withValues(alpha: 0.12)
                      : Colors.transparent,
                );
              }
            }
          }
        }
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );

    testWidgets(
      'Round 14 ${deviceVariant.name}: volume scale labels, ticks and clearance',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(deviceVariant, host);
        for (final locale in AppLanguage.values) {
          AppLang.instance.language = locale;
          await show(tester);
          for (final page in ['overview', 'outputs']) {
            await nav(tester, page);
            for (final output in outputsFor(deviceVariant)) {
              final a = output.address;
              final scale = key('desktop-volume-scale-$a');
              final size = tester.getSize(scale);
              final box = tester.renderObject<RenderBox>(scale);
              final dynamic painter = tester
                  .widget<CustomPaint>(scale)
                  .painter!;
              final labels = (painter.layoutLabels(size) as Iterable).toList();
              expect(labels.map((dynamic label) => label.db), [
                for (var db = 0; db <= 90; db += 10) db,
              ]);
              final slider = key('desktop-volume-slider-$a');
              final theme = SliderTheme.of(tester.element(slider));
              final thumbWidth = theme.thumbShape!
                  .getPreferredSize(true, true)
                  .height; // Rotated vertical slider.
              final thumbLeft = tester.getCenter(slider).dx - thumbWidth / 2;
              final meterLeft = tester.getRect(key('desktop-meter-$a')).left;
              Rect? previous;
              for (final dynamic label in labels) {
                final text = label.painter as TextPainter;
                final offset = label.offset as Offset;
                expect(
                  text.text!.toPlainText(),
                  label.db == 0 ? '0 ${tr('dB')}' : '−${label.db}',
                );
                final rect = offset & text.size;
                expect(rect.top, greaterThanOrEqualTo(0));
                expect(rect.bottom, lessThanOrEqualTo(size.height));
                if (previous != null) {
                  expect(rect.top, greaterThanOrEqualTo(previous.bottom));
                }
                final right = box.localToGlobal(rect.topRight).dx;
                expect(right, lessThan(thumbLeft));
                expect(right, lessThan(meterLeft));
                previous = rect;
                text.dispose();
              }
              // A short track drops alternate labels, including −90, while
              // all 19 ticks (0…−90 in 5-dB steps) stay at their track positions.
              for (final height in [128.0, size.height]) {
                final paintSize = Size(size.width, height);
                final shortLabels =
                    (painter.layoutLabels(paintSize) as Iterable).toList();
                expect(shortLabels.map((dynamic label) => label.db), [
                  for (var db = 0; db <= 90; db += height == 128 ? 20 : 10) db,
                ]);
                for (final dynamic label in shortLabels) {
                  (label.painter as TextPainter).dispose();
                }
                final pattern = paints;
                final edge = page == 'overview' ? 6.0 : 0.0;
                for (var db = 0; db <= 90; db += 5) {
                  final y =
                      desktopFaderInset +
                      (height - 2 * desktopFaderInset) * (db + 6) / 96;
                  pattern.line(
                    p1: Offset(size.width - edge - (db % 10 == 0 ? 5 : 3), y),
                    p2: Offset(size.width - edge - 1, y),
                    color: Palette.muted,
                    strokeWidth: 1,
                  );
                }
                expect(
                  (Canvas canvas) => painter.paint(canvas, paintSize),
                  pattern,
                );
              }
            }
            expect(tester.takeException(), isNull);
          }
        }
      },
      variant: macOS,
    );

    testWidgets(
      'Round 12 ${deviceVariant.name}: Limit below volume, equal switches and longer tracks',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(deviceVariant, host);
        for (final locale in AppLanguage.values) {
          AppLang.instance.language = locale;
          await show(tester);
          for (final page in ['overview', 'outputs']) {
            await nav(tester, page);
            final spacious = page == 'outputs';
            for (final output in outputsFor(deviceVariant)) {
              final a = output.address;
              final strip = key('desktop-channel-$a');
              final box = tester.renderObject<RenderBox>(strip);
              final scale = box.getTransformTo(null).entry(0, 0).abs();
              final volume = key('desktop-volume-$a');
              final track = trackRect(tester, key('desktop-volume-slider-$a'));
              final limit = key('desktop-limit-$a');
              final limitRect = tester.getRect(limit);
              final volumeRect = tester.getRect(volume);
              expect(
                find.descendant(of: volume, matching: limit),
                findsOneWidget,
              );
              expect(limitRect.top, greaterThan(track.bottom));
              expect(limitRect.left, closeTo(volumeRect.left, .01));
              expect(limitRect.right, closeTo(volumeRect.right, .01));
              expect(limitRect.bottom, lessThanOrEqualTo(volumeRect.bottom));
              expect(
                tester.getRect(key('desktop-channel-header-$a')).top -
                    tester.getRect(strip).top,
                lessThanOrEqualTo(6 * scale),
              );

              final muteField = find.descendant(
                of: strip,
                matching: key('desktop-option-${tr('Mute')}'),
              );
              final mute = find.descendant(
                of: muteField,
                matching: find.byType(DesktopToggle),
              );
              final bt = key('desktop-strip-bt-$a');
              // Seite Ausgänge: größere Schalter (Nutzerwunsch 30.11.).
              if (spacious) {
                // Bis 80 px breit, schmaler wenn über B/T weniger Platz ist.
                expect(tester.getSize(bt), const Size(80, 40));
              } else {
                expect(tester.getSize(bt), const Size(56, 28));
              }
              if (!spacious) {
                expect(
                  tester.getRect(bt).width,
                  closeTo(tester.getRect(mute).width, 1),
                );
              }
              expect(
                tester.getRect(bt).height,
                closeTo(tester.getRect(mute).height, 1),
              );
              final btIndicator = find.descendant(
                of: bt,
                matching: find.byType(AnimatedContainer),
              );
              final muteIndicator = find.descendant(
                of: mute,
                matching: find.byType(AnimatedContainer),
              );
              expect(
                tester.getSize(btIndicator),
                tester.getSize(muteIndicator),
              );

              // Compare Round 11's layout with the same readout requirements:
              // Use Round 43's inline dBu header and balance bottom inset,
              // plus Round 41's 4 px meter footer increase. The old combined
              // 32 px title/Limit header is no
              // longer a valid budget. Keep the 20 px layout gain and the
              // absolute track minimum, using the current readout allocation
              // in both layouts, as for the source/reference fields below.
              // Round 50 reserves the complete source row even without a
              // selector/readback; use the same allocation in both budgets.
              final source = key('desktop-channel-source-row-$a');
              final oldNonTrackHeight =
                  2 + // Panel border.
                  20 + // Previous vertical padding.
                  tester.getSize(key('desktop-channel-header-$a')).height +
                  2 +
                  tester.getSize(source).height +
                  2 +
                  (spacious ? 68 : 48) + // Previous volume/dBu/B/T row.
                  20 +
                  48 + // Round 11 footer plus Round 41's 4 px increase.
                  28 + // Label, footer and track endpoint insets.
                  3 * (spacious ? 3 : 1) + // Bottom row gaps.
                  28 + // Mute/Dim row.
                  tester.getSize(key('desktop-ref-row-$a')).height +
                  (spacious ? 44 : 36) + // Balance row.
                  6; // Round 43 bottom inset, reserved in both layouts.
              final oldTrackHeight =
                  (box.size.height - oldNonTrackHeight) * scale;
              expect(track.height - oldTrackHeight, greaterThanOrEqualTo(20));
              if (!spacious) expect(track.height, greaterThanOrEqualTo(150));
              final meter = tester.getRect(key('desktop-meter-$a'));
              expect(meter.top, closeTo(track.top, 1));
              expect(meter.height, closeTo(track.height, 1));
              expect(meter.height - oldTrackHeight, greaterThanOrEqualTo(20));
              for (final tone in ['Bass', 'Treble']) {
                final toneTrack = trackRect(
                  tester,
                  key('desktop-$tone-$a-slider'),
                );
                expect(toneTrack.top, closeTo(track.top, 1));
                expect(toneTrack.height, closeTo(track.height, 1));
                expect(
                  toneTrack.height - oldTrackHeight,
                  greaterThanOrEqualTo(20),
                );
              }
              if (spacious && a == Adi2Addr.line) {
                // The wider row remains clickable around its fixed-size toggle,
                // and an inner button tap must still produce just one write.
                final before = ctrl.valueOr(a, OutIdx.mute, 0);
                var writes = ctrl.writes.length;
                // The transparent field itself is absent from the hit-test
                // path outside the toggle; its wrapping detector owns the tap.
                final rowTapTarget = find
                    .ancestor(
                      of: muteField,
                      matching: find.byType(GestureDetector),
                    )
                    .first;
                await tester.tap(rowTapTarget);
                await settle(tester);
                expect(ctrl.writes.sublist(writes), [
                  (a, OutIdx.mute, before == 0 ? 1 : 0),
                ]);
                writes = ctrl.writes.length;
                await tester.tap(mute);
                await settle(tester);
                expect(ctrl.writes.sublist(writes), [(a, OutIdx.mute, before)]);
              }
            }
            expect(tester.takeException(), isNull);
          }
        }
      },
      variant: macOS,
    );
    for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
      testWidgets(
        'Round 11 ${deviceVariant.name}/$size: compact strips and aligned EQ header',
        (tester) async {
          ctrl.dispose();
          host = _Host();
          ctrl = _Controller(deviceVariant, host);
          for (final locale in AppLanguage.values) {
            AppLang.instance.language = locale;
            await show(tester, size: size);
            for (final page in ['overview', 'outputs']) {
              await nav(tester, page);
              for (final output in outputsFor(deviceVariant)) {
                final a = output.address;
                final volume = key('desktop-volume-$a');
                final fader = tester.getRect(volume);
                final meter = tester.getRect(key('desktop-meter-$a'));
                expect(meter.left - fader.right, inInclusiveRange(0, 6));
                expect(
                  find.descendant(of: volume, matching: find.text('dB')),
                  findsNothing,
                );
                final dynamic scalePainter = tester
                    .widget<CustomPaint>(key('desktop-volume-scale-$a'))
                    .painter;
                expect(scalePainter.zeroLabel, '0 ${tr('dB')}');
                final strip = key('desktop-channel-$a');
                for (final label in ['Mute', 'Dim']) {
                  final field = find.descendant(
                    of: strip,
                    matching: key('desktop-option-${tr(label)}'),
                  );
                  expect(tester.widget<Container>(field).decoration, isNull);
                  final toggle = tester.widget<DesktopToggle>(
                    find.descendant(
                      of: field,
                      matching: find.byType(DesktopToggle),
                    ),
                  );
                  expect(toggle.tile, isFalse);
                  expect(
                    tester.getSize(field).height,
                    page == 'outputs' ? 40 : 28,
                  );
                }
                final values = key('desktop-meter-values-$a');
                for (var channel = 0; channel < 2; channel++) {
                  final rms = key('desktop-meter-rms-$a-$channel');
                  expect(
                    find.descendant(of: values, matching: rms),
                    findsOneWidget,
                  );
                  expect(
                    tester.widget<Text>(rms).style!.color,
                    const Color(0xff4cc3b8),
                  );
                }
              }
              if (page == 'overview') {
                expect(
                  tester.getRect(key('desktop-eq-panel')).width,
                  greaterThan(
                    tester.getRect(key('desktop-output-strips')).width,
                  ),
                );
                expectEqHeader(tester);
                for (final output in outputsFor(deviceVariant)) {
                  final mute = find.descendant(
                    of: key('desktop-channel-${output.address}'),
                    matching: key('desktop-option-${tr('Mute')}'),
                  );
                  final standard = tester.widget<AnimatedContainer>(
                    find.descendant(
                      of: mute,
                      matching: find.byType(AnimatedContainer),
                    ),
                  );
                  final bt = tester.widget<AnimatedContainer>(
                    find.descendant(
                      of: key('desktop-strip-bt-${output.address}'),
                      matching: find.byType(AnimatedContainer),
                    ),
                  );
                  expect(bt.constraints, standard.constraints);
                }
              }
              expect(tester.takeException(), isNull);
            }
            await nav(tester, 'eq');
            expectEqHeader(tester);
            expect(tester.getSize(key('desktop-eq-target')).height, 28);
            expect(
              tester
                  .widget<DesktopPageFrame>(key('desktop-eq-page'))
                  .compactHeader,
              isTrue,
            );
            expect(tester.takeException(), isNull);
          }
        },
        variant: macOS,
      );
    }
  }

  for (final variant in Adi2Variant.values) {
    for (final locale in AppLanguage.values) {
      for (final outputsOnly in [false, true]) {
        testWidgets(
          '${variant.name}/${locale.name}: loopback guidance fits every '
          '${outputsOnly ? 'output' : 'overview'} meter',
          (tester) async {
            AppLang.instance.language = locale;
            ctrl.dispose();
            // The controller owns and disposes its HostClient.
            host = _Host();
            ctrl = _Controller(variant, host);
            ctrl.values[Adi2Addr.device << 8 | 8] = 1; // Dual Phones active.
            final outputs = outputsFor(variant);
            for (final output in outputs) {
              ctrl.values[output.address << 8 | OutIdx.loopback] = 0;
              ctrl.values[output.address << 8 | OutIdx.source] = variant.isDac
                  ? 3
                  : 1;
            }
            final analyzer = _Analyzer();
            addTearDown(analyzer.dispose);
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(1440, 900);
            addTearDown(tester.view.reset);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(
                  body: OutputsPage(
                    ctrl: ctrl,
                    desktopAnalyzer: analyzer,
                    desktopOutputsOnly: outputsOnly,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            Rect screenRect(Finder finder) {
              final box = tester.renderObject<RenderBox>(finder);
              return MatrixUtils.transformRect(
                box.getTransformTo(null),
                Offset.zero & box.size,
              );
            }

            for (final output in outputs) {
              final address = output.address;
              final hint = key('desktop-meter-hint-$address');
              final info = key('desktop-meter-loopback-info-$address');
              expect(hint, findsOneWidget);
              expect(
                tester.widget<Text>(hint).data,
                locale == AppLanguage.en
                    ? 'Level requires loopback'
                    : 'Pegel nur mit Loopback',
              );
              expect(
                tester.widget<Tooltip>(info).message,
                !variant.isDac && address == Adi2Addr.ph12
                    ? tr(
                        'Dual Phones: Line Out hat keinen messbaren oder ableitbaren Pegel. Im Source-Menü von Line Out einen Loopback wählen.',
                      )
                    : tr(
                        'Im Source-Menü einen Loopback für diesen Ausgang wählen',
                      ),
              );
              final meter = screenRect(key('desktop-meter-$address'));
              for (final content in [hint, info]) {
                final bounds = screenRect(content);
                expect(meter.inflate(.1).contains(bounds.topLeft), isTrue);
                expect(meter.inflate(.1).contains(bounds.bottomRight), isTrue);
              }
              // The hint replaces the empty bars, without disturbing routing.
              final bars = find
                  .ancestor(
                    of: key('desktop-meter-$address'),
                    matching: find.byType(Opacity),
                  )
                  .first;
              expect(tester.widget<Opacity>(bars).opacity, 0);
            }
            final info = key(
              'desktop-meter-loopback-info-${outputs.first.address}',
            );
            tester.state<TooltipState>(info).ensureTooltipVisible();
            await tester.pump(const Duration(milliseconds: 200));
            expect(
              find.text(tester.widget<Tooltip>(info).message!),
              findsOneWidget,
            );
            Tooltip.dismissAllToolTips();
            await tester.pumpAndSettle();
            expect(ctrl.writes, isEmpty);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
          },
          variant: macOS,
        );
      }
    }
  }

  testWidgets('specific meter hint replaces loopback guidance', (tester) async {
    final analyzer = _Analyzer();
    addTearDown(analyzer.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    const address = Adi2Addr.line;
    ctrl.values[address << 8 | OutIdx.loopback] = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: OutputsPage(ctrl: ctrl, desktopAnalyzer: analyzer),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(key('desktop-meter-loopback-info-$address'), findsOneWidget);
    ctrl.status = Adi2Status(
      List.filled(13, 0)
        ..[1] = 1 << 6
        ..[9] = 2,
    );
    ctrl.notifyListeners();
    await tester.pump();
    expect(key('desktop-meter-loopback-info-$address'), findsNothing);
    expect(
      tester.widget<Text>(key('desktop-meter-hint-$address')).data,
      tr('USB stumm: Clock nicht intern'),
    );
    ctrl.status = Adi2Status(List.filled(13, 0)..[9] = 2);
    ctrl.values[address << 8 | OutIdx.loopback] = 8;
    ctrl.notifyListeners();
    await tester.pump();
    expect(key('desktop-meter-loopback-info-$address'), findsNothing);
    expect(
      tester.widget<Text>(key('desktop-meter-hint-$address')).data,
      tr('USB-Paar fehlt'),
    );
    expect(ctrl.writes, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }, variant: macOS);

  for (final mode in [0, 1, 2, 3, 4, 5]) {
    testWidgets('Basic Mode $mode: six-channel Line and Phones 3/4 meters', (
      tester,
    ) async {
      ctrl.status = Adi2Status(List.filled(13, 0)..[9] = mode);
      final analyzer = _Analyzer()..captureChannels = 6;
      addTearDown(analyzer.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      for (final entry in {Adi2Addr.line: 2, Adi2Addr.ph34: 6}.entries) {
        ctrl.values[entry.key << 8 | OutIdx.loopback] = entry.value;
        ctrl.values[entry.key << 8 | OutIdx.volume] = -300;
        ctrl.values[entry.key << 8 | OutIdx.mute] = 0;
        ctrl.values[entry.key << 8 | OutIdx.dim] = 0;
      }
      AnalyzerFrame levels(double db) => AnalyzerFrame(
        sampleRate: 48000,
        spectrum: const [],
        peak: [db, db - 1],
        rms: [db - 3, db - 4],
        clipped: const [false, false],
      );
      analyzer.frame = levels(-10);
      analyzer.pairs[1] = levels(-20);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: OutputsPage(ctrl: ctrl, desktopAnalyzer: analyzer),
          ),
        ),
      );
      await tester.pumpAndSettle();
      analyzer.emit();
      await tester.pump();
      dynamic painter(int address) =>
          tester.widget<CustomPaint>(key('desktop-meter-$address')).painter;
      expect(painter(Adi2Addr.line).outputLevels, [-40.0, -41.0]);
      expect(painter(Adi2Addr.ph34).outputLevels, [
        -44.0,
        -45.0,
      ]); // -6 dB undone, Volume applied.
      expect(painter(Adi2Addr.line).outputRms, [-43.0, -44.0]);
      expect(painter(Adi2Addr.ph34).outputRms, [-47.0, -48.0]);
      for (final address in [Adi2Addr.line, Adi2Addr.ph34]) {
        expect(key('desktop-meter-hint-$address'), findsNothing);
        expect(key('desktop-meter-loopback-info-$address'), findsNothing);
      }
      ctrl.status = Adi2Status(List.filled(13, 0)..[9] = 7);
      ctrl.notifyListeners();
      await tester.pump();
      expect(painter(Adi2Addr.line).outputLevels, isNull);
      expect(painter(Adi2Addr.ph34).outputLevels, isNull);
      expect(
        tester.widget<Text>(key('desktop-meter-hint-${Adi2Addr.line}')).data,
        tr('Kein USB-Pegel'),
      );
      ctrl.status = Adi2Status(List.filled(13, 0)..[9] = mode);
      ctrl.notifyListeners();
      await tester.pump();
      expect(
        painter(Adi2Addr.line).outputLevels,
        isNull,
      ); // New mode needs fresh PCM.
      analyzer.emit();
      await tester.pump();
      expect(painter(Adi2Addr.line).outputLevels, [-40.0, -41.0]);
      expect(painter(Adi2Addr.ph34).outputLevels, [-44.0, -45.0]);
      expect(ctrl.writes, isEmpty);
      await tester.pumpWidget(const SizedBox());
      expect(analyzer.owners, isEmpty);
      expect(tester.takeException(), isNull);
    }, variant: macOS);
  }

  for (final locale in AppLanguage.values) {
    testWidgets(
      'Analog meters derive peak/RMS with Volume, dim, mute and marking (${locale.name})',
      (tester) async {
        AppLang.instance.language = locale;
        ctrl.status = Adi2Status(List.filled(13, 0)..[9] = 3);
        final analyzer = _Analyzer();
        addTearDown(analyzer.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1440, 900);
        addTearDown(tester.view.reset);
        const outputs = [Adi2Addr.line, Adi2Addr.ph34];
        for (final address in outputs) {
          ctrl.values[address << 8 | OutIdx.loopback] = 0;
          ctrl.values[address << 8 | OutIdx.source] = address == Adi2Addr.line
              ? 0
              : 3;
          ctrl.values[address << 8 | OutIdx.volume] = -100;
          ctrl.values[address << 8 | OutIdx.mute] = 0;
          ctrl.values[address << 8 | OutIdx.dim] = 0;
        }
        final input = AnalyzerFrame(
          sampleRate: 48000,
          spectrum: const [],
          peak: const [-12, -18],
          rms: const [-15, -21],
          clipped: const [false, false],
        );
        analyzer.frame = input;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: OutputsPage(ctrl: ctrl, desktopAnalyzer: analyzer),
            ),
          ),
        );
        await tester.pumpAndSettle();
        dynamic painter(int address) =>
            tester.widget<CustomPaint>(key('desktop-meter-$address')).painter;
        expect(
          painter(Adi2Addr.line).outputLevels,
          isNull,
        ); // Fresh routing barrier.
        analyzer.emit();
        await tester.pump();
        for (final address in outputs) {
          expect(painter(address).derived, isTrue);
          expect(painter(address).outputLevels, [-22.0, -28.0]);
          expect(painter(address).outputRms, [-25.0, -31.0]);
          expect(key('desktop-meter-hint-$address'), findsNothing);
          expect(key('desktop-meter-loopback-info-$address'), findsNothing);
          // Round 49: derived meters retain their info label at full opacity.
          expect(
            tester
                .widget<Opacity>(key('desktop-meter-opacity-$address'))
                .opacity,
            1.0,
          );
          expect(
            tester
                .widget<Tooltip>(key('desktop-meter-derived-$address'))
                .message,
            tr(
              'Aus dem Analog-Eingang berechnet (Volume eingerechnet, EQ nicht)',
            ),
          );
          expect(
            tester.widget<Text>(key('desktop-loopback-source-$address')).data,
            tr('abgeleitet'),
          );
          ctrl.values[address << 8 | OutIdx.mute] = 1;
        }
        ctrl.notifyListeners();
        await tester.pump();
        for (final address in outputs) {
          expect(painter(address).outputLevels, isNull);
          expect(painter(address).outputRms, isNull);
          ctrl.values[address << 8 | OutIdx.mute] = 0;
          ctrl.values[address << 8 | OutIdx.volume] = -200;
          ctrl.values[address << 8 | OutIdx.dim] = 1;
        }
        ctrl.notifyListeners();
        await tester.pump();
        for (final address in outputs) {
          expect(painter(address).outputLevels, [-52.0, -58.0]);
        }
        ctrl.autoMuteLine = true;
        ctrl.notifyListeners();
        await tester.pump();
        expect(painter(Adi2Addr.line).outputLevels, isNull);
        ctrl.autoMuteLine = false;
        ctrl.confirmedRoutes = false;
        ctrl.notifyListeners();
        await tester.pump();
        for (final address in outputs) {
          expect(painter(address).outputLevels, isNull);
          expect(key('desktop-meter-derived-$address'), findsNothing);
        }
        ctrl.confirmedRoutes = true;
        // Phones loopback replaces Analog In; Line may no longer use pair 1/2.
        ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 2;
        ctrl.notifyListeners();
        await tester.pump();
        analyzer.emit();
        await tester.pump();
        expect(painter(Adi2Addr.line).outputLevels, isNull);
        expect(key('desktop-meter-derived-${Adi2Addr.line}'), findsNothing);
        expect(key('desktop-meter-hint-${Adi2Addr.line}'), findsOneWidget);
        // A route back to Analog waits for fresh recording data.
        ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
        ctrl.notifyListeners();
        await tester.pump();
        analyzer.frame = null;
        analyzer.emit();
        await tester.pump();
        for (final address in outputs) {
          expect(painter(address).outputLevels, isNull);
          expect(key('desktop-meter-derived-$address'), findsNothing);
          expect(key('desktop-meter-hint-$address'), findsOneWidget);
        }
        expect(ctrl.writes, isEmpty);
        await tester.pumpWidget(const SizedBox());
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  for (final variant in [
    Adi2Variant.pro,
    Adi2Variant.pro4se,
    Adi2Variant.pro4ex,
  ]) {
    for (final locale in AppLanguage.values) {
      testWidgets(
        '${variant.name}/${locale.name}: Dual Phones derives Line levels and ignores stale loopback',
        (tester) async {
          ctrl.dispose();
          host = _Host();
          ctrl = _Controller(variant, host);
          AppLang.instance.language = locale;
          final analyzer = _Analyzer()..captureChannels = 6;
          addTearDown(analyzer.dispose);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1440, 900);
          addTearDown(tester.view.reset);
          const line = Adi2Addr.line, phones = Adi2Addr.ph12;
          ctrl.values[Adi2Addr.device << 8 | 8] = 1;
          for (final address in [line, phones, Adi2Addr.ph34]) {
            ctrl.values[address << 8 | OutIdx.loopback] = 0;
            ctrl.values[address << 8 | OutIdx.source] = 1;
            ctrl.values[address << 8 | OutIdx.volume] = address == line
                ? -100
                : -200;
            ctrl.values[address << 8 | OutIdx.mute] = 0;
            ctrl.values[address << 8 | OutIdx.dim] = 0;
          }
          // A separate USB pair catches accidental use of the Analog pair.
          ctrl.values[line << 8 | OutIdx.loopback] = 6;
          AnalyzerFrame levels(double peak) => AnalyzerFrame(
            sampleRate: 48000,
            spectrum: const [],
            peak: [peak, peak - 2],
            rms: [peak - 4, peak - 6],
            clipped: const [false, false],
          );
          analyzer.frame = levels(-60);
          analyzer.pairs[1] = levels(-18);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: OutputsPage(ctrl: ctrl, desktopAnalyzer: analyzer),
              ),
            ),
          );
          await tester.pumpAndSettle();
          dynamic painter(int address) =>
              tester.widget<CustomPaint>(key('desktop-meter-$address')).painter;
          expect(painter(phones).outputLevels, isNull); // Fresh route barrier.
          analyzer.emit();
          await tester.pump();
          expect(painter(line).outputLevels, [-22.0, -24.0]);
          expect(painter(phones).outputLevels, [-32.0, -34.0]); // X - 10 dB.
          expect(painter(phones).outputRms, [-36.0, -38.0]);
          expect(painter(phones).derived, isTrue);
          // Round 49: Phones 1/2 uses the same opacity as Line Out.
          expect(
            tester
                .widget<Opacity>(key('desktop-meter-opacity-$phones'))
                .opacity,
            1.0,
          );
          expect(
            tester
                .widget<Tooltip>(key('desktop-meter-derived-$phones'))
                .message,
            locale == AppLanguage.en
                ? 'Calculated from Line Out (Volume included, EQ excluded)'
                : 'Aus Line Out berechnet (Volume eingerechnet, EQ nicht)',
          );
          expect(key('desktop-meter-hint-$phones'), findsNothing);
          expect(key('desktop-meter-loopback-info-$phones'), findsNothing);
          ctrl.values[phones << 8 | OutIdx.mute] = 1;
          ctrl.notifyListeners();
          await tester.pump();
          expect(painter(phones).outputLevels, isNull);
          expect(painter(phones).outputRms, isNull);
          ctrl.values[phones << 8 | OutIdx.mute] = 0;
          ctrl.values[line << 8 | OutIdx.dim] = 1;
          ctrl.notifyListeners();
          await tester.pump();
          expect(painter(line).outputLevels, [-42.0, -44.0]);
          expect(painter(phones).outputLevels, [-32.0, -34.0]);
          ctrl.values[phones << 8 | OutIdx.dim] = 1;
          ctrl.notifyListeners();
          await tester.pump();
          expect(painter(phones).outputLevels, [-52.0, -54.0]);
          ctrl.values[phones << 8 | OutIdx.dim] = 0;
          ctrl.values[line << 8 | OutIdx.dim] = 0;
          ctrl.values[line << 8 | OutIdx.mute] = 1;
          ctrl.notifyListeners();
          await tester.pump();
          // Round 44: Line Mute is downstream; Phones applies its own Mute.
          expect(painter(phones).outputLevels, [-32.0, -34.0]);
          ctrl.values[line << 8 | OutIdx.mute] = 0;
          analyzer.fresh = false;
          analyzer.emit();
          await tester.pump();
          expect(painter(phones).outputLevels, isNull);
          analyzer.fresh = true;
          analyzer.emit();
          await tester.pump();
          expect(painter(phones).outputLevels, [-32.0, -34.0]);
          // Round 44: stale Phones routes/PCM never override the Line measurement.
          if (variant.isPro4) {
            ctrl.values[phones << 8 | OutIdx.loopback] = 8;
            ctrl.notifyListeners();
            await tester.pump();
            analyzer.emit();
            await tester.pump();
            expect(painter(phones).outputLevels, [-32.0, -34.0]);
            analyzer.pairs[2] = levels(-7);
            analyzer.emit();
            await tester.pump();
            expect(painter(phones).outputLevels, [-32.0, -34.0]);
            expect(painter(phones).outputRms, [-36.0, -38.0]);
            expect(painter(phones).derived, isTrue);
            expect(key('desktop-meter-derived-$phones'), findsOneWidget);
            expect(
              tester
                  .widget<Opacity>(key('desktop-meter-opacity-$phones'))
                  .opacity,
              1.0,
            );
            analyzer.pairs.remove(2);
            analyzer.emit();
            await tester.pump();
            expect(painter(phones).outputLevels, [-32.0, -34.0]);
            expect(painter(phones).derived, isTrue);
            ctrl.values[phones << 8 | OutIdx.loopback] = 0;
          }
          // Line itself can be derived from the Analog input.
          ctrl.status = Adi2Status(List.filled(13, 0)..[9] = 3);
          ctrl.values[line << 8 | OutIdx.loopback] = 0;
          ctrl.values[line << 8 | OutIdx.source] = 3;
          analyzer.frame = levels(-12);
          ctrl.notifyListeners();
          await tester.pump();
          expect(painter(phones).outputLevels, isNull);
          analyzer.emit();
          await tester.pump();
          expect(painter(line).outputLevels, [-22.0, -24.0]);
          expect(painter(phones).outputLevels, [-32.0, -34.0]);
          expect(painter(phones).outputRms, [-36.0, -38.0]);
          // No confirmed Line source: use the existing loopback guidance.
          ctrl.values[line << 8 | OutIdx.source] = 1;
          ctrl.notifyListeners();
          await tester.pump();
          analyzer.emit();
          await tester.pump();
          expect(painter(phones).outputLevels, isNull);
          expect(key('desktop-meter-loopback-info-$phones'), findsOneWidget);
          expect(key('desktop-meter-derived-$phones'), findsNothing);
          // A configured route without PCM must also stay blank.
          ctrl.values[line << 8 | OutIdx.loopback] = 6;
          analyzer.pairs.clear();
          ctrl.notifyListeners();
          await tester.pump();
          analyzer.emit();
          await tester.pump();
          expect(painter(phones).outputLevels, isNull);
          expect(key('desktop-meter-hint-$phones'), findsOneWidget);
          analyzer.pairs[1] = levels(-18);
          analyzer.emit();
          await tester.pump();
          expect(painter(phones).outputLevels, [-32.0, -34.0]);
          ctrl.values[Adi2Addr.device << 8 | 8] = 0;
          ctrl.notifyListeners();
          await tester.pump();
          analyzer.emit();
          await tester.pump();
          expect(painter(phones).outputLevels, isNull);
          expect(painter(phones).derived, isFalse);
          expect(key('desktop-meter-derived-$phones'), findsNothing);
          expect(ctrl.writes, isEmpty);
          await tester.pumpWidget(const SizedBox());
          expect(tester.takeException(), isNull);
        },
        variant: macOS,
      );
    }
  }

  for (final outputsOnly in [false, true]) {
    testWidgets('Output readouts remain fixed outputsOnly=$outputsOnly', (
      tester,
    ) async {
      final analyzer = _Analyzer();
      addTearDown(analyzer.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      final a = Adi2Addr.line;
      ctrl.values[a << 8 | OutIdx.volume] = 0;
      ctrl.values[a << 8 | OutIdx.mute] = 0;
      ctrl.values[a << 8 | OutIdx.dim] = 0;
      ctrl.values[a << 8 | OutIdx.loopback] = 2;
      ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: OutputsPage(
              ctrl: ctrl,
              desktopAnalyzer: analyzer,
              desktopOutputsOnly: outputsOnly,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final names = [
        'desktop-channel-$a',
        'desktop-meter-$a',
        'desktop-dbu-$a',
        'desktop-volume-readout-$a',
        for (var ch = 0; ch < 2; ch++) ...[
          'desktop-meter-value-$a-$ch',
          'desktop-meter-rms-$a-$ch',
        ],
      ];
      final baseline = {
        for (final name in names) name: tester.getRect(key(name)),
      };
      for (final state in [
        (-100.0, false),
        (-6.5, false),
        (0.0, false),
        (0.0, true),
      ]) {
        analyzer.frame = AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [state.$1, state.$1],
          rms: [state.$1, state.$1],
          clipped: [state.$2, state.$2],
        );
        analyzer.emit();
        // Step each timer tick; a single large pump does not run intervening ticks.
        for (var tick = 0; tick < 3; tick++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(
          tester.widget<Text>(key('desktop-meter-value-$a-0')).data,
          state.$1 == -100
              ? '-100'
              : state.$1.toStringAsFixed(1).replaceAll('.', ','),
        );
        for (final name in names) {
          expect(
            tester.getRect(key(name)),
            baseline[name],
            reason: '$name at $state',
          );
        }
      }
      for (final raw in [-1145, -1000, -65, 0, 60]) {
        ctrl.values[a << 8 | OutIdx.volume] = raw;
        ctrl.notifyListeners();
        await tester.pump();
        for (final name in names) {
          expect(
            tester.getRect(key(name)),
            baseline[name],
            reason: '$name at volume $raw',
          );
        }
        final field = tester.getRect(key('desktop-volume-readout-$a'));
        final group = tester.getRect(key('desktop-volume-group-$a'));
        final number = tester.getRect(key('desktop-volume-number-$a'));
        final unit = tester.getRect(key('desktop-volume-unit-$a'));
        final scale = tester
            .renderObject<RenderBox>(key('desktop-volume-number-$a'))
            .getTransformTo(null)
            .entry(0, 0)
            .abs();
        expect(group.center.dx, closeTo(field.center.dx, .01));
        expect(group.left, greaterThanOrEqualTo(field.left - .01));
        expect(group.right, lessThanOrEqualTo(field.right + .01));
        expect(unit.left - number.right, closeTo(4 * scale, .01));
        final numberWidget = tester.widget<Text>(
          key('desktop-volume-number-$a'),
        );
        expect(
          numberWidget.style!.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );
        expect(
          numberWidget.data,
          (raw.abs() / 10).toStringAsFixed(1).replaceAll('.', ','),
        );
        if (raw != 0) {
          final sign = key('desktop-volume-sign-$a');
          expect(tester.widget<Text>(sign).data, raw < 0 ? '-' : '+');
          expect(
            number.left - tester.getRect(sign).right,
            closeTo(3 * scale, .01),
          );
        } else {
          expect(key('desktop-volume-sign-$a'), findsNothing);
        }
      }
      expect(ctrl.writes, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, variant: macOS);
  }

  for (final size in [
    const Size(640, 560),
    const Size(1000, 650),
    const Size(1440, 900),
  ]) {
    testWidgets('Round 38 header keeps SRC and both clock warnings at $size', (
      tester,
    ) async {
      ctrl.values[Adi2Addr.line << 8 | OutIdx.source] = 1;
      ctrl.values[Adi2Addr.device << 8 | DevIdx.srcMode] = 0;
      ctrl.status = Adi2Status(
        List.filled(13, 0)
          ..[1] = 65
          ..[9] = 4,
      );
      await show(tester, size: size);
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        final signal = key('desktop-signal-info');
        final src = key('desktop-src-status');
        final lock = key('desktop-digital-lock-warning');
        final usb = key('desktop-usb-clock-warning');
        final header = key('desktop-header');
        final headerRect = tester.getRect(header);
        final scale = headerRect.height / tester.getSize(header).height;
        final bounds = headerRect.deflate(8 * scale).inflate(.01);
        Rect? previous;
        for (final field in [signal, src, lock, usb]) {
          expect(field, findsOneWidget);
          final rect = tester.getRect(field);
          expect(bounds.contains(rect.topLeft), isTrue);
          expect(bounds.contains(rect.bottomRight), isTrue);
          if (previous != null) {
            expect(rect.top, greaterThanOrEqualTo(previous.bottom - .01));
          }
          previous = rect;
        }
        expect(
          tester.getRect(src).top,
          greaterThanOrEqualTo(tester.getRect(signal).bottom - .01),
        );
        expect(tester.takeException(), isNull);
      }
    }, variant: macOS);
  }

  for (final outputsOnly in [false, true]) {
    testWidgets(
      'Round 38 quiet outputs show input overload without output clip ($outputsOnly)',
      (tester) async {
        final analyzer = _Analyzer()..captureChannels = 6;
        addTearDown(analyzer.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1440, 900);
        addTearDown(tester.view.reset);
        ctrl.values[Adi2Addr.device << 8 | 8] = 1;
        for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          ctrl.values[a << 8 | OutIdx.source] = 1;
          ctrl.values[a << 8 | OutIdx.volume] = -400;
          ctrl.values[a << 8 | OutIdx.mute] = 0;
          ctrl.values[a << 8 | OutIdx.dim] = 0;
          ctrl.values[a << 8 | OutIdx.loopback] = 0;
        }
        ctrl.values[Adi2Addr.line << 8 | OutIdx.loopback] = 6;
        ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 9;
        const frame = AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [0, -12],
          rms: [-20, -25],
          clipped: [true, false],
        );
        analyzer.frame = frame;
        analyzer.pairs[1] = frame;
        analyzer.pairs[2] = frame;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: OutputsPage(
                ctrl: ctrl,
                desktopAnalyzer: analyzer,
                desktopOutputsOnly: outputsOnly,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        analyzer.emit();
        await tester.pumpAndSettle();
        for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          for (var ch = 0; ch < 2; ch++) {
            expect(
              tester.widget<Container>(key('desktop-output-clip-$a-$ch')).color,
              Palette.surf2,
            );
          }
          expect(
            tester.widget<Text>(key('desktop-input-overload-$a')).data,
            tr('Eingang übersteuert'),
          );
        }
        expect(analyzer.clips.held(('capture', 1), 0), isTrue);
        // Same capture frame, different gain: output L now reaches full scale.
        ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.volume] = -60;
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Container>(key('desktop-output-clip-${Adi2Addr.ph34}-0'))
              .color,
          Palette.red,
        );
        expect(
          tester
              .widget<Container>(key('desktop-output-clip-${Adi2Addr.line}-0'))
              .color,
          Palette.surf2,
        );
        await tester.pumpWidget(const SizedBox());
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  for (final outputsOnly in [false, true]) {
    testWidgets(
      'Round 34 output clips latch and reset independently outputsOnly=$outputsOnly',
      (tester) async {
        final analyzer = _Analyzer()..captureChannels = 6;
        addTearDown(analyzer.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1440, 900);
        addTearDown(tester.view.reset);
        ctrl.values[Adi2Addr.device << 8 | 8] = 1;
        for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          ctrl.values[a << 8 | OutIdx.source] = 1;
          ctrl.values[a << 8 | OutIdx.volume] = 0;
          ctrl.values[a << 8 | OutIdx.mute] = 0;
          ctrl.values[a << 8 | OutIdx.dim] = 0;
          ctrl.values[a << 8 | OutIdx.loopback] = 0;
        }
        ctrl.values[Adi2Addr.line << 8 | OutIdx.loopback] = 6;
        ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 9;
        AnalyzerFrame frame(bool clip) => AnalyzerFrame(
          sampleRate: 48000,
          spectrum: const [],
          // These taps undo 6 dB of capture attenuation. Keep R below
          // full scale after compensation so only L overloads.
          peak: clip ? const [0, -12] : const [-20, -20],
          rms: const [-25, -25],
          clipped: [clip, false],
        );
        analyzer.frame = frame(false);
        analyzer.pairs[1] = frame(false);
        analyzer.pairs[2] = frame(false);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: OutputsPage(
                ctrl: ctrl,
                desktopAnalyzer: analyzer,
                desktopOutputsOnly: outputsOnly,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final geometryKeys = [
          for (final output in outputsFor(ctrl.variant)) ...[
            'desktop-meter-${output.address}',
            'desktop-output-clip-row-${output.address}',
            for (var ch = 0; ch < 2; ch++)
              'desktop-output-clip-${output.address}-$ch',
          ],
        ];
        final baseline = {
          for (final name in geometryKeys) name: tester.getRect(key(name)),
        };
        for (final output in outputsFor(ctrl.variant)) {
          final a = output.address;
          final meter = tester.getRect(key('desktop-meter-$a'));
          final reset = tester.getRect(key('desktop-output-clip-reset-$a'));
          final left = tester.getRect(key('desktop-output-clip-$a-0'));
          final right = tester.getRect(key('desktop-output-clip-$a-1'));
          expect(reset.left, greaterThan(left.right));
          expect(reset.right, lessThan(right.left));
          expect(reset.center.dx, closeTo(meter.center.dx, .01));
          for (var ch = 0; ch < 2; ch++) {
            final clip = tester.getRect(key('desktop-output-clip-$a-$ch'));
            expect(clip.bottom, lessThan(meter.top));
            expect(
              clip.center.dx,
              closeTo(meter.left + meter.width * (ch + .5) / 2, .01),
            );
          }
        }
        for (final seconds in [2, 5, 10, 0]) {
          await AppSettings.instance.setAnalyzerClipHoldSeconds(seconds);
          await tester.pumpAndSettle();
          for (final output in outputsFor(ctrl.variant)) {
            expect(
              key('desktop-output-clip-reset-${output.address}'),
              seconds == 0 ? findsOneWidget : findsNothing,
            );
          }
          for (final name in geometryKeys) {
            expect(
              tester.getRect(key(name)),
              baseline[name],
              reason: '$name at $seconds s',
            );
          }
          expect(tester.takeException(), isNull);
        }
        analyzer.pairs[1] = frame(true);
        analyzer.pairs[2] = frame(true);
        analyzer.emit();
        await tester.pumpAndSettle();
        Color? color(int a, int ch) =>
            tester.widget<Container>(key('desktop-output-clip-$a-$ch')).color;
        for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          expect(color(a, 0), Palette.red, reason: 'output $a');
          expect(color(a, 1), Palette.surf2);
        }
        analyzer.pairs[1] = frame(false);
        analyzer.pairs[2] = frame(false);
        analyzer.emit();
        await tester.pump(const Duration(seconds: 12));
        expect(color(Adi2Addr.line, 0), Palette.red);
        // Click must work even when its output is not selected.
        await tester.tap(key('desktop-output-clip-${Adi2Addr.ph34}-0'));
        await tester.pump();
        expect(color(Adi2Addr.ph34, 0), Palette.surf2);
        expect(color(Adi2Addr.line, 0), Palette.red);
        expect(color(Adi2Addr.ph12, 0), Palette.red);
        // A strip reset clears both channels without touching other outputs.
        analyzer.clips.sample(
          ('output', Adi2Addr.ph34),
          [true, true],
          revision: Object(),
        );
        await tester.pumpAndSettle();
        expect(color(Adi2Addr.ph34, 0), Palette.red);
        expect(color(Adi2Addr.ph34, 1), Palette.red);
        await tester.tap(key('desktop-output-clip-reset-${Adi2Addr.ph34}'));
        await tester.pumpAndSettle();
        expect(color(Adi2Addr.ph34, 0), Palette.surf2);
        expect(color(Adi2Addr.ph34, 1), Palette.surf2);
        expect(color(Adi2Addr.line, 0), Palette.red);
        analyzer.clips.reset();
        // ClipHold defers its notification to a microtask, then schedules a frame.
        await tester.pumpAndSettle();
        for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34]) {
          expect(color(a, 0), Palette.surf2, reason: 'output $a');
        }
        expect(ctrl.writes, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
      variant: macOS,
    );
  }

  testWidgets(
    'Output meter applies output volume, Dim and mute with fresh routing',
    (tester) async {
      final analyzer = _Analyzer();
      addTearDown(analyzer.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      });
      final a = Adi2Addr.line;
      ctrl.values[a << 8 | OutIdx.volume] = -300;
      ctrl.values[a << 8 | OutIdx.mute] = 0;
      ctrl.values[a << 8 | OutIdx.dim] = 0;
      ctrl.values[a << 8 | OutIdx.loopback] = 2;
      ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-12, -18],
        rms: [-20, -24],
        clipped: [false, false],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: OutputsPage(ctrl: ctrl, desktopAnalyzer: analyzer),
          ),
        ),
      );
      await tester.pumpAndSettle();
      dynamic painter(int address) =>
          tester.widget<CustomPaint>(key('desktop-meter-$address')).painter;
      String? meterValue(int address, int channel) => tester
          .widget<Text>(key('desktop-meter-value-$address-$channel'))
          .data;
      String? rmsValue(int address, int channel) =>
          tester.widget<Text>(key('desktop-meter-rms-$address-$channel')).data;
      expect(meterValue(a, 0), '—');
      expect(rmsValue(a, 0), '—');
      expect(
        painter(a).outputLevels,
        isNull,
      ); // Wait for data after route confirmation.
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-12, -18],
        rms: [-20, -24],
        clipped: [false, false],
      );
      analyzer.emit();
      await tester.pump();
      expect(painter(a).routed, isTrue);
      expect(painter(a).muted, isFalse);
      expect(analyzer.levelRevision, greaterThan(painter(a).barrier as int));
      expect(analyzer.frame, isNotNull);
      expect(painter(a).outputLevels, [-42.0, -48.0]);
      expect(painter(a).outputRms, [-50.0, -54.0]);
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        painter(a).paint(Canvas(recorder), const Size(64, 120));
        final picture = recorder.endRecording();
        final image = await picture.toImage(64, 120);
        final bytes = (await image.toByteData())!;
        for (final x in [28, 34]) {
          final offset = (100 * 64 + x) * 4;
          expect(
            [for (var i = 0; i < 4; i++) bytes.getUint8(offset + i)],
            [0x4c, 0xc3, 0xb8, 0xff],
          );
        }
        image.dispose();
        picture.dispose();
      });
      expect(painter(Adi2Addr.ph34).outputLevels, isNull);
      final strip = tester.widget(key('desktop-channel-$a'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(meterValue(a, 0), '-42,0');
      expect(meterValue(a, 1), '-48,0');
      expect(rmsValue(a, 0), '-50,0');
      expect(rmsValue(a, 1), '-54,0');
      expect(rmsValue(Adi2Addr.ph34, 0), '—');
      for (var i = 0; i < 2; i++) {
        final rms = key('desktop-meter-rms-$a-$i');
        expect(tester.widget<Text>(rms).style!.color, const Color(0xff4cc3b8));
        expect(
          tester.getTopLeft(rms).dy,
          greaterThan(
            tester.getBottomLeft(key('desktop-meter-value-$a-$i')).dy,
          ),
        );
      }
      expect(meterValue(Adi2Addr.ph34, 0), '—');
      final values = key('desktop-meter-values-$a');
      expect(
        find.descendant(of: values, matching: find.text('dBFS')),
        findsOneWidget,
      );
      final unit = find
          .descendant(of: values, matching: find.text('dBFS'))
          .first;
      expect(
        tester.getTopLeft(unit).dy,
        greaterThan(tester.getBottomLeft(key('desktop-meter-value-$a-0')).dy),
      );
      // A brief high frame survives the 200 ms display cadence, then expires.
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-32, -38],
        rms: [-40, -44],
        clipped: [false, false],
      );
      analyzer.emit();
      await tester.pump(const Duration(milliseconds: 100));
      expect(meterValue(a, 0), '-42,0');
      await tester.pump(const Duration(milliseconds: 100));
      expect(meterValue(a, 0), '-42,0');
      expect(rmsValue(a, 0), '-70,0'); // RMS does not hold the older peak.
      await tester.pump(const Duration(milliseconds: 400));
      expect(meterValue(a, 0), '-62,0');
      expect(tester.widget(key('desktop-channel-$a')), same(strip));
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-12, -18],
        rms: [-20, -24],
        clipped: [false, false],
      );
      analyzer.emit();
      ctrl.set(a, OutIdx.volume, -100);
      await tester.pumpAndSettle();
      expect(painter(a).outputLevels, [-22.0, -28.0]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(meterValue(a, 0), '-22,0');
      expect(rmsValue(a, 0), '-30,0');
      ctrl.set(a, OutIdx.volume, -110);
      await tester.pump(const Duration(milliseconds: 20));
      expect(meterValue(a, 0), '-22,0');
      ctrl.set(a, OutIdx.volume, -120);
      await tester.pump(const Duration(milliseconds: 20));
      expect(meterValue(a, 0), '-22,0');
      await tester.pump(const Duration(milliseconds: 200));
      expect(meterValue(a, 0), '-24,0');
      ctrl.set(a, OutIdx.volume, -100);
      await tester.pump(const Duration(milliseconds: 200));
      ctrl.set(a, OutIdx.dim, 1);
      await tester.pumpAndSettle();
      expect(painter(a).outputLevels, [-42.0, -48.0]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(meterValue(a, 1), '-48,0');
      expect(rmsValue(a, 1), '-54,0');
      ctrl.set(a, OutIdx.mute, 1);
      await tester.pumpAndSettle();
      expect(painter(a).outputLevels, isNull);
      expect(meterValue(a, 0), '—');
      expect(rmsValue(a, 0), '—');
      ctrl.set(a, OutIdx.mute, 0);
      ctrl.autoMuteLine = true;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      expect(painter(a).outputLevels, isNull);
      ctrl.autoMuteLine = false;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      analyzer.fresh = false;
      analyzer.emit();
      await tester.pump(const Duration(milliseconds: 200));
      expect(painter(a).outputLevels, isNull);
      expect(meterValue(a, 0), '—');
      expect(rmsValue(a, 1), '—');
      analyzer.fresh = true;
      ctrl.set(a, OutIdx.loopback, 0);
      await tester.pumpAndSettle();
      analyzer.emit();
      await tester.pump();
      expect(painter(a).outputLevels, isNull);
      expect(meterValue(a, 1), '—');
      expect(rmsValue(a, 0), '—');
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final variant in Adi2Variant.values) {
    testWidgets(
      '${variant.label}: every desktop page at 1440×900 without overflow',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(variant, host);
        await show(tester);
        expect(
          key('desktop-nav-inputs'),
          variant.hasInput ? findsOneWidget : findsNothing,
        );
        for (final page in [
          if (variant.hasInput) 'inputs',
          'eq',
          'setups',
          'device',
          'status',
        ]) {
          await nav(tester, page);
          expect(key('desktop-$page-page'), findsOneWidget);
          expect(
            tester.takeException(),
            isNull,
            reason: '${variant.name}: $page',
          );
        }
      },
      variant: macOS,
    );

    testWidgets(
      '${variant.label}: device cards contain only model-valid parameters',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(variant, host);
        // Stray values must never expose parameters absent from deviceParams.
        for (final index in [1, 5, 6, 8, 11, 40, 41, 43]) {
          ctrl.values.putIfAbsent(Adi2Addr.device << 8 | index, () => 0);
        }
        await show(tester);
        await nav(tester, 'device');
        expect(key('desktop-device-row-0'), findsOneWidget);
        expect(key('desktop-device-row-1'), findsOneWidget);
        expect(key('desktop-loopback-card'), findsOneWidget);
        final defs = deviceParams(variant, ess: ctrl.hasEss);
        final valid = defs.map((d) => d.index).toSet();
        final tiles = tester
            .widgetList<ParamTile>(find.byType(ParamTile))
            .where((t) => t.address == Adi2Addr.device)
            .toList();
        expect(tiles, isNotEmpty);
        expect(tiles.every((t) => valid.contains(t.def.index)), isTrue);
        for (final index in [
          1,
          5,
          6,
          8,
          11,
          40,
          41,
          43,
        ].where((i) => !valid.contains(i))) {
          expect(key('desktop-param-${Adi2Addr.device}-$index'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  testWidgets('Input EQ targets the input and Dual EQ writes input index 8', (
    tester,
  ) async {
    await show(tester);
    await nav(tester, 'inputs');
    final inputs = tester
        .widgetList<ParamTile>(find.byType(ParamTile))
        .where((t) => t.address == Adi2Addr.input);
    expect(
      inputs.map((t) => t.def.index).toSet(),
      inputParams(ctrl.variant).map((d) => d.index).toSet(),
    );
    expect(find.text('RIAA-Modus'), findsNothing);
    // No USB levels supplied: a short hint, no meters or values.
    expect(key('desktop-input-levels-unavailable'), findsOneWidget);
    expect(key('desktop-input-eq'), findsOneWidget);
    expect(key('desktop-inputs-page'), findsOneWidget);
    expect(find.text('Eingangs-EQ öffnen'), findsNothing);
    final editor = tester.widget<EqPage>(find.byType(EqPage));
    expect(editor.channelAddr, Adi2Addr.input);
    expect(editor.desktop, isTrue);
    final dual = find.byWidgetPredicate(
      (widget) => widget is DesktopToggle && widget.label == 'Dual EQ',
    );
    await tester.tap(dual);
    await tester.pumpAndSettle();
    expect(ctrl.writes.last, (Adi2Addr.input, 8, 1));
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final deviceVariant in Adi2Variant.values.where((v) => v.hasInput)) {
    for (final language in AppLanguage.values) {
      for (final size in [const Size(1200, 800), const Size(640, 560)]) {
        testWidgets('Input settings beside full-height meters at $size/'
            '${deviceVariant.name}/${language.name}', (tester) async {
          ctrl.dispose();
          // The controller owns and disposes its HostClient.
          host = _Host();
          ctrl = _Controller(deviceVariant, host);
          AppLang.instance.language = language;
          // Host default and minimum sizes from host/lib/main.dart.
          await show(tester, size: size);
          await nav(tester, 'inputs');

          void expectInputLayout(String meterKey) {
            final settings = tester.getRect(
              key('desktop-input-settings-scroll'),
            );
            // Round 51 separates RIAA from the analog settings. Together they
            // still span the full height beside the meters and input EQ.
            final riaa = deviceVariant.isPro4
                ? tester.getRect(key('riaa-section'))
                : null;
            final settingsColumn = riaa == null
                ? settings
                : settings.expandToInclude(riaa);
            final meters = tester.getRect(key(meterKey));
            final eq = tester.getRect(key('desktop-input-eq'));
            expect(settingsColumn.right, lessThan(meters.left));
            expect(meters.right, lessThan(eq.left));
            expect(meters.top, closeTo(settingsColumn.top, .01));
            expect(meters.bottom, closeTo(settingsColumn.bottom, .01));
            if (riaa != null) {
              expect(riaa.top, greaterThan(settings.bottom));
              expect(riaa.left, closeTo(settings.left, .01));
              expect(riaa.right, closeTo(settings.right, .01));
              expect(riaa.bottom, closeTo(eq.bottom, .01));
              expect(
                find.descendant(
                  of: key('desktop-input-settings'),
                  matching: key('riaa-section'),
                ),
                findsNothing,
              );
            }
            final scroll = tester.state<ScrollableState>(
              find.descendant(
                of: key('desktop-input-settings-scroll'),
                matching: find.byType(Scrollable),
              ),
            );
            if (size == const Size(1200, 800)) {
              expect(scroll.position.maxScrollExtent, 0);
              for (final def in inputParams(deviceVariant)) {
                final tile = find.byWidgetPredicate(
                  (w) => w is ParamTile && w.def.index == def.index,
                );
                expect(tile, findsOneWidget);
                final bounds = tester.getRect(tile);
                final panel =
                    riaa != null && (def.index == 11 || def.index == 12)
                    ? riaa
                    : settings;
                expect(bounds.top, greaterThanOrEqualTo(panel.top));
                expect(bounds.bottom, lessThanOrEqualTo(panel.bottom));
              }
            }
            expect(tester.takeException(), isNull);
          }

          expectInputLayout('desktop-input-levels-unavailable');
          // Reuse the real shell's page constraints with fresh test frames.
          final pageSize = tester.getSize(find.byType(InputPage));
          final analyzer = _Analyzer()
            ..hasCaptureLayout = true
            ..frame = const AnalyzerFrame(
              sampleRate: 48000,
              spectrum: [],
              peak: [-12.4, -13.1],
              rms: [-20, -21],
              clipped: [false, false],
            );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox());
            await tester.pump();
            analyzer.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              builder: (context, child) =>
                  DesktopCompactScale(preferDesktop: true, child: child!),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topRight,
                  child: SizedBox.fromSize(
                    size: pageSize,
                    child: InputPage(
                      ctrl: ctrl,
                      desktop: true,
                      desktopAnalyzer: analyzer,
                    ),
                  ),
                ),
              ),
            ),
          );
          await settle(tester);
          analyzer.emit();
          await tester.pumpAndSettle();
          expectInputLayout('desktop-input-levels');
          final meter = tester.getRect(key('desktop-input-meter'));
          final card = tester.getRect(key('desktop-input-levels'));
          final cardWidget = tester.widget<SizedBox>(
            find
                .ancestor(
                  of: key('desktop-input-levels'),
                  matching: find.byWidgetPredicate(
                    (w) => w is SizedBox && w.width == 220,
                  ),
                )
                .first,
          );
          expect(cardWidget.width, 220);
          // Previously 44% of the left pane; fixed width stays below that.
          final settings = tester.getRect(key('desktop-input-settings-scroll'));
          expect(card.width, lessThan((card.right - settings.left) * .44));
          expect(meter.height, greaterThan(card.height * .6));
          final rmsLabel = tester.getRect(key('desktop-input-rms-label'));
          expect(rmsLabel.center.dx, closeTo(meter.center.dx, .01));
          expect(rmsLabel.bottom, lessThan(meter.top));
          for (var ch = 0; ch < 2; ch++) {
            final label = tester.getRect(key('desktop-input-channel-$ch'));
            final clip = tester.getRect(key('desktop-input-clip-$ch'));
            final peak = tester.getRect(key('desktop-input-peak-value-$ch'));
            final rms = tester.getRect(key('desktop-input-rms-value-$ch'));
            final center = meter.left + meter.width * (ch + .5) / 2;
            expect(label.center.dx, closeTo(center, .01));
            expect(label.bottom, lessThan(meter.top));
            expect(clip.center.dx, closeTo(center, .01));
            expect(clip.top, greaterThan(label.bottom));
            expect(clip.bottom, lessThan(meter.top));
            expect(clip.bottom, lessThan(peak.top));
            expect(peak.top, greaterThan(meter.bottom));
            expect(rms.bottom, lessThan(card.bottom));
            expect(peak.left, greaterThanOrEqualTo(meter.left));
            expect(peak.right, lessThanOrEqualTo(meter.right + .01));
          }
          final geometryKeys = [
            'desktop-input-levels',
            'desktop-input-meter',
            'desktop-input-clip-row',
            'desktop-input-rms-label',
            'desktop-input-settings-scroll',
            'desktop-input-eq',
            for (var ch = 0; ch < 2; ch++) ...[
              'desktop-input-channel-$ch',
              'desktop-input-clip-$ch',
              'desktop-input-peak-value-$ch',
              'desktop-input-rms-value-$ch',
            ],
          ];
          final baseline = {
            for (final name in geometryKeys) name: tester.getRect(key(name)),
          };
          // Changing hold time rebuilds without a new capture frame. The
          // reserved row keeps every meter and value in the same position.
          final resetKey = key('desktop-input-clip-reset');
          final resetRect = tester.getRect(resetKey);
          final leftClip = tester.getRect(key('desktop-input-clip-0'));
          final rightClip = tester.getRect(key('desktop-input-clip-1'));
          expect(
            resetRect.center.dx,
            closeTo((leftClip.center.dx + rightClip.center.dx) / 2, .01),
          );
          expect(resetRect.center.dy, closeTo(leftClip.center.dy, .01));
          expect(resetRect.left, greaterThan(leftClip.right));
          expect(resetRect.right, lessThan(rightClip.left));
          expect(resetRect.bottom, lessThan(meter.top));
          expect(
            tester.widget<IconButton>(resetKey).tooltip,
            tr('Clip zurücksetzen'),
          );
          for (final seconds in [2, 5, 10, 0]) {
            await AppSettings.instance.setAnalyzerClipHoldSeconds(seconds);
            await tester.pump();
            expect(resetKey, seconds == 0 ? findsOneWidget : findsNothing);
            if (seconds == 0) {
              expect(tester.getRect(resetKey), resetRect);
            }
            for (final name in geometryKeys) {
              expect(
                tester.getRect(key(name)),
                baseline[name],
                reason: '$name with clip hold $seconds',
              );
            }
            expect(tester.takeException(), isNull);
          }
          for (final state in [
            (-100.0, false),
            (-6.5, false),
            (0.0, false),
            (0.0, true),
          ]) {
            analyzer.frame = AnalyzerFrame(
              sampleRate: 48000,
              spectrum: [],
              peak: [state.$1, state.$1],
              rms: [state.$1, state.$1],
              clipped: [state.$2, state.$2],
            );
            analyzer.emit();
            await tester.pump();
            for (final name in geometryKeys) {
              expect(
                tester.getRect(key(name)),
                baseline[name],
                reason: '$name at $state',
              );
            }
            for (var ch = 0; ch < 2; ch++) {
              expect(
                tester
                    .widget<Text>(key('desktop-input-peak-value-$ch'))
                    .style!
                    .color,
                state.$2 ? Palette.red : Palette.text,
              );
              expect(
                tester.widget<Container>(key('desktop-input-clip-$ch')).color,
                state.$2 ? Palette.red : Palette.surf2,
              );
            }
          }
          // Reset both latched channels even while the last frame clips.
          await tester.tap(resetKey);
          await tester.pump();
          await tester.pump();
          for (var ch = 0; ch < 2; ch++) {
            expect(analyzer.clips.held('analog-input', ch), isFalse);
            expect(
              tester.widget<Container>(key('desktop-input-clip-$ch')).color,
              Palette.surf2,
            );
            expect(
              tester
                  .widget<Text>(key('desktop-input-peak-value-$ch'))
                  .style!
                  .color,
              Palette.text,
            );
          }
          for (final name in geometryKeys) {
            expect(tester.getRect(key(name)), baseline[name]);
          }
          expect(ctrl.writes, isEmpty);
          expect(tester.takeException(), isNull);
        }, variant: macOS);
      }
    }
  }

  for (final mode in [0, 1, 2, 3, 4, 5]) {
    testWidgets(
      'Basic Mode $mode: fresh input meters and loopback replacement without writes',
      (tester) async {
        final analyzer = _Analyzer()..hasCaptureLayout = true;
        addTearDown(analyzer.dispose);
        analyzer.frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [-12.4, -13.1],
          rms: [-20, -21],
          clipped: [false, false],
        );
        final raw = List<int>.filled(13, 0);
        raw[9] = mode;
        ctrl.status = Adi2Status(raw);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1440, 900);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: InputPage(
                ctrl: ctrl,
                desktop: true,
                desktopAnalyzer: analyzer,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          key('desktop-input-levels'),
          findsNothing,
        ); // old frame predates route
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-levels'), findsOneWidget);
        expect(find.text('-12,4 dBFS'), findsOneWidget);
        expect(key('desktop-input-meter'), findsOneWidget);
        final dynamic painter = tester
            .widget<CustomPaint>(key('desktop-input-meter'))
            .painter;
        expect(painter.outputLevels, analyzer.frame!.displayPeak);
        expect(painter.outputRms, analyzer.frame!.displayRms);
        expect(painter.held, analyzer.frame!.displayPeak);
        if (mode == 0) {
          // Rasterize the actual painter: both RMS strips must be wider and
          // their combined center must match the RMS caption. Allow rounding.
          await tester.runAsync(() async {
            final recorder = ui.PictureRecorder();
            painter.paint(Canvas(recorder), const Size(160, 120));
            final picture = recorder.endRecording();
            final image = await picture.toImage(160, 120);
            final bytes = (await image.toByteData())!;
            final teal = <int>[];
            for (var x = 0; x < 160; x++) {
              final offset = (100 * 160 + x) * 4;
              final rgb = [0x4c, 0xc3, 0xb8];
              if (List.generate(3, (i) => i).every(
                (i) => (bytes.getUint8(offset + i) - rgb[i]).abs() <= 1,
              )) {
                teal.add(x);
              }
            }
            expect(teal.where((x) => x < 80).length, closeTo(7, 1));
            expect(teal.where((x) => x >= 80).length, closeTo(7, 1));
            expect((teal.first + teal.last + 1) / 2, closeTo(80, 1));
            image.dispose();
            picture.dispose();
          });
        }
        for (var i = 0; i < 2; i++) {
          expect(key('desktop-input-clip-$i'), findsOneWidget);
        }
        expect(
          tester.widget<Text>(key('desktop-input-rms-value-0')).data,
          '-20,0 dBFS',
        );
        expect(
          tester.widget<Text>(key('desktop-input-rms-value-1')).data,
          '-21,0 dBFS',
        );
        expect(
          tester.widget<Text>(key('desktop-input-rms-value-0')).style!.color,
          const Color(0xff4cc3b8),
        );
        analyzer.frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [0, -12],
          rms: [-6, -20],
          clipped: [true, false],
          seconds: .1,
        );
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(
          tester.widget<Container>(key('desktop-input-clip-0')).color,
          Palette.red,
        );
        analyzer.frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [-30, -30],
          rms: [-40, -40],
          clipped: [false, false],
          seconds: .1,
        );
        analyzer.emit();
        await tester.pumpAndSettle();
        final dynamic held = tester
            .widget<CustomPaint>(key('desktop-input-meter'))
            .painter;
        expect(held.outputLevels, [-30, -30]);
        expect(held.held, [0, -12]);
        expect(
          tester.widget<Container>(key('desktop-input-clip-0')).color,
          Palette.red,
        );
        // Round 34: indefinite hold and individual reset without new data.
        await tester.pump(const Duration(seconds: 12));
        expect(
          tester.widget<Container>(key('desktop-input-clip-0')).color,
          Palette.red,
        );
        await tester.tap(key('desktop-input-clip-0'));
        await tester.pump();
        expect(
          tester.widget<Container>(key('desktop-input-clip-0')).color,
          Palette.surf2,
        );
        expect(
          tester.widget<Text>(key('desktop-input-peak-value-0')).style!.color,
          Palette.text,
        );
        analyzer.fresh = false;
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-levels'), findsNothing);
        analyzer.fresh = true;
        ctrl.values[Adi2Addr.line << 8 | OutIdx.loopback] = 1;
        ctrl.notifyListeners();
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-levels-unavailable'), findsOneWidget);
        expect(key('desktop-input-meter'), findsNothing);
        expect(key('desktop-analog-loopback-active'), findsOneWidget);
        expect(
          find.text('Aufnahme 1/2 durch Loopback von Line Out belegt'),
          findsOneWidget,
        );
        expect(
          key('desktop-input-peak-value-0'),
          findsNothing,
        ); // Replaced by loopback.
        ctrl.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
        ctrl.confirmedRoutes = false;
        ctrl.notifyListeners();
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-levels'), findsNothing);
        expect(key('desktop-input-levels-hint'), findsOneWidget);
        expect(key('desktop-input-meter'), findsNothing);
        expect(
          tester.widget<Text>(key('desktop-input-levels-hint')).data,
          tr('Aufnahme 1/2 nicht als Analog-Eingang bestätigt'),
        );
        // Even fresh levels cannot identify an unknown capture layout.
        ctrl.confirmedRoutes = true;
        analyzer.hasCaptureLayout = false;
        ctrl.notifyListeners();
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-meter'), findsNothing);
        expect(
          tester.widget<Text>(key('desktop-input-levels-hint')).data,
          tr('Aufnahme 1/2 nicht als Analog-Eingang bestätigt'),
        );
        analyzer.hasCaptureLayout = true;
        analyzer.notifyListeners();
        await tester.pumpAndSettle();
        expect(key('desktop-input-meter'), findsNothing); // Wait for new frame.
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-meter'), findsOneWidget);
        // Losing layout metadata clears an already visible meter immediately.
        analyzer.hasCaptureLayout = false;
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-meter'), findsNothing);
        expect(key('desktop-input-levels-hint'), findsOneWidget);
        expect(ctrl.writes, isEmpty);
        expect(ctrl.eqWrites, isEmpty);
        await tester.pumpWidget(const SizedBox());
        expect(analyzer.owners, isEmpty);
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    testWidgets('${variant.name}: each loopback needs a readback before input '
        'levels can appear', (tester) async {
      ctrl.dispose();
      host = _Host();
      ctrl = _Controller(variant, host);
      // Round 44: only the two physical Pro/2-4 loopbacks need readback.
      final outputs = [Adi2Addr.line, Adi2Addr.ph34];
      ctrl.unconfirmedLoopbacks.addAll(outputs);
      final analyzer = _Analyzer()
        ..hasCaptureLayout = true
        ..frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [-12, -13],
          rms: [-20, -21],
          clipped: [false, false],
        );
      addTearDown(analyzer.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: InputPage(
              ctrl: ctrl,
              desktop: true,
              desktopAnalyzer: analyzer,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final output in outputs) {
        analyzer.emit();
        await tester.pumpAndSettle();
        expect(key('desktop-input-meter'), findsNothing);
        expect(
          tester.widget<Text>(key('desktop-input-levels-hint')).data,
          tr('Aufnahme 1/2 nicht als Analog-Eingang bestätigt'),
        );
        ctrl.unconfirmedLoopbacks.remove(output);
        ctrl.notifyListeners();
        await tester.pumpAndSettle();
        expect(key('desktop-input-meter'), findsNothing);
      }
      analyzer.emit();
      await tester.pumpAndSettle();
      expect(key('desktop-input-meter'), findsOneWidget);
      expect(ctrl.writes, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, variant: macOS);
  }

  testWidgets(
    'Status retains record pairs; Input tab displays only Analog L/R',
    (tester) async {
      final analyzer = _Analyzer()
        ..hasCaptureLayout = true
        ..captureChannels = 6;
      addTearDown(analyzer.dispose);
      const frame = AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-12, -13],
        rms: [-20, -21],
        clipped: [false, false],
      );
      analyzer.frame = frame;
      analyzer.pairs[1] = frame;
      analyzer.pairs[2] = frame;
      await show(tester);
      await nav(tester, 'status');
      for (final id in ['analog', 'aes', 'coax', 'optical']) {
        final input = id == 'coax' || id == 'optical'
            ? UsbRecordInput.spdif
            : UsbRecordInput.values.singleWhere((input) => input.id == id);
        final row = find.descendant(
          of: key('desktop-status-input-$id'),
          matching: find.byWidgetPredicate(
            (w) => w is DesktopInfoRow && w.label == tr('USB-Aufnahmepaar'),
          ),
        );
        expect(
          tester.widget<DesktopInfoRow>(row).value,
          usbRecordPair(usbRecordPairFor(input)),
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: InputPage(
              ctrl: ctrl,
              desktop: true,
              desktopAnalyzer: analyzer,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      analyzer.emit();
      await tester.pumpAndSettle();
      expect(key('desktop-input-meter'), findsOneWidget);
      for (var ch = 0; ch < 2; ch++) {
        expect(key('desktop-input-peak-value-$ch'), findsOneWidget);
      }
      for (final pair in [1, 2]) {
        expect(key('desktop-input-peak-value-$pair-0'), findsNothing);
      }
      expect(find.text('AES In'), findsNothing);
      expect(find.text('SPDIF In'), findsNothing);
      expect(find.text(tr('Digitaleingänge')), findsNothing);
      expect(
        tester
            .widgetList<ParamTile>(find.byType(ParamTile))
            .every((tile) => tile.address == Adi2Addr.input),
        isTrue,
      );
      expect(ctrl.writes, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: macOS,
  );

  testWidgets('Input trim wheel steps in device units through the drag timer', (
    tester,
  ) async {
    final def = inputParams(ctrl.variant).singleWhere((d) => d.index == 3);
    expect(def.scale, .5);
    ctrl.values[Adi2Addr.input << 8 | def.index] = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: ctrl,
            builder: (_, _) => ParamTile(
              ctrl: ctrl,
              address: Adi2Addr.input,
              def: def,
              desktop: true,
            ),
          ),
        ),
      ),
    );
    Future<void> wheel(double dy) => tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(Slider)),
        scrollDelta: Offset(0, dy),
      ),
    );
    await wheel(-120);
    await tester.pump(const Duration(milliseconds: 39));
    expect(ctrl.writes, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(ctrl.writes, [(Adi2Addr.input, def.index, 1)]);
    await tester.pump();
    await wheel(120);
    await tester.pump(const Duration(milliseconds: 40));
    expect(ctrl.writes.last, (Adi2Addr.input, def.index, 0));
    await tester.pump();
    await wheel(120);
    await tester.pump(const Duration(milliseconds: 300));
    expect(ctrl.writes, hasLength(2));
    ctrl.values[Adi2Addr.input << 8 | def.index] = def.max;
    ctrl.notifyListeners();
    await tester.pump();
    await wheel(-120);
    await wheel(-3);
    await tester.pump(const Duration(milliseconds: 300));
    expect(ctrl.writes, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }, variant: macOS);

  testWidgets('Pro 4 EX input reference uses its full device range', (
    tester,
  ) async {
    ctrl.dispose();
    host = _Host();
    ctrl = _Controller(Adi2Variant.pro4ex, host);
    await show(tester);
    await nav(tester, 'inputs');
    final tile = tester.widget<ParamTile>(
      find.byWidgetPredicate(
        (w) =>
            w is ParamTile && w.address == Adi2Addr.input && w.def.index == 1,
      ),
    );
    expect(tile.formatOverride!(-6), '-35 dBu');
    expect(tile.formatOverride!(4), '+24 dBu');
    expect(find.text('RIAA-Modus'), findsOneWidget);
    expect(find.text('Bal. Impedanz'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('ESS and unreported device parameters remain hidden', (
    tester,
  ) async {
    ctrl.ess = true;
    ctrl.values.remove(Adi2Addr.device << 8 | DevIdx.meterColor);
    await show(tester);
    await nav(tester, 'device');
    expect(find.text('DSD Direct (Line)'), findsNothing);
    expect(find.text('Meter-Farbe'), findsNothing);
    final sampleRate = key(
      'desktop-param-${Adi2Addr.device}-${DevIdx.sampleRate}',
    );
    expect(sampleRate, findsOneWidget);
    expect(
      find.descendant(
        of: sampleRate,
        matching: find.byType(DesktopDropdown<int>),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: sampleRate, matching: find.byType(Switch)),
      findsNothing,
    );
    expect(
      find.descendant(of: sampleRate, matching: find.byType(DesktopToggle)),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  for (final variant in Adi2Variant.values) {
    for (final language in AppLanguage.values) {
      testWidgets(
        'Round 8 ${variant.name}/${language.name}: compact Device overview and header writes',
        (tester) async {
          ctrl.dispose();
          host = _Host();
          ctrl = _Controller(variant, host);
          AppLang.instance.language = language;
          await show(tester);
          await nav(tester, 'device');
          final page = key('desktop-device-page');
          final heading = find.descendant(
            of: page,
            matching: find.text(tr('Geräteeinstellungen')),
          );
          final header = key('desktop-device-header-controls');
          final headerRect = tester.getRect(header);
          expect(
            tester.getCenter(heading).dy,
            closeTo(headerRect.center.dy, 1),
          );
          expect(
            tester.getRect(heading).right,
            lessThanOrEqualTo(headerRect.left),
          );
          final cards = tester
              .widgetList<DesktopCard>(
                find.descendant(of: page, matching: find.byType(DesktopCard)),
              )
              .toList();
          expect(
            cards.where((card) => card.title == tr('Betrieb')),
            hasLength(1),
          );
          expect(
            cards.where(
              (card) =>
                  card.title == tr('Bedienung') && card.title != tr('Betrieb'),
            ),
            isEmpty,
          );
          final pageRect = tester.getRect(page);
          final scrollable = find.descendant(
            of: key('desktop-device-scroll'),
            matching: find.byType(Scrollable),
          );
          expect(
            tester
                .state<ScrollableState>(scrollable.first)
                .position
                .maxScrollExtent,
            0,
            reason: 'device page must fit at 1440×900',
          );
          // Every card in a row has the same height (row height).
          for (var row = 0; ; row++) {
            final rowFinder = key('desktop-device-row-$row');
            if (rowFinder.evaluate().isEmpty) {
              expect(row, greaterThan(0));
              break;
            }
            final rowRect = tester.getRect(rowFinder);
            final rowCards = find.descendant(
              of: rowFinder,
              matching: find.byType(DesktopCard),
            );
            expect(rowCards, findsWidgets);
            for (final card in rowCards.evaluate()) {
              final rect = tester.getRect(find.byWidget(card.widget));
              expect(rect.height, closeTo(rowRect.height, 0.5));
              expect(rect.top, greaterThanOrEqualTo(pageRect.top));
              expect(rect.bottom, lessThanOrEqualTo(pageRect.bottom));
            }
          }
          final defs = deviceParams(variant, ess: ctrl.hasEss);
          for (final index in [6, DevIdx.clockSource]) {
            final valid =
                defs.any((d) => d.index == index) &&
                ctrl.value(Adi2Addr.device, index) != null;
            final row = key('desktop-param-${Adi2Addr.device}-$index');
            if (!valid) {
              expect(row, findsNothing);
              continue;
            }
            expect(find.descendant(of: header, matching: row), findsOneWidget);
            final dropdown = find.descendant(
              of: row,
              matching: find.byType(DesktopDropdown<int>),
            );
            expect(dropdown.hitTestable(), findsOneWidget);
            final def = defs.firstWhere((d) => d.index == index);
            final target = index == 6 ? 2 : 1;
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(
              find.descendant(
                of: key('desktop-popup'),
                matching: find.text(def.format(target)),
              ),
            );
            await tester.pumpAndSettle();
            expect(ctrl.writes.last, (Adi2Addr.device, index, target));
          }
          expect(tester.takeException(), isNull);
        },
        variant: macOS,
      );
    }
  }

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    for (final language in AppLanguage.values) {
      testWidgets(
        'Round 8 Inputs has no page heading at $size/${language.name}',
        (tester) async {
          AppLang.instance.language = language;
          await show(tester, size: size);
          await nav(tester, 'inputs');
          final page = key('desktop-inputs-page');
          expect(tester.widget<DesktopPageFrame>(page).title, isNull);
          expect(
            find.descendant(of: page, matching: find.text(tr('Eingänge'))),
            findsNothing,
          );
          final eq = tester.getRect(key('desktop-input-eq'));
          expect(eq.top - tester.getRect(page).top, lessThanOrEqualTo(20));
          final primary = tester.getRect(key('desktop-eq-controls-primary'));
          final secondary = tester.getRect(
            key('desktop-eq-controls-secondary'),
          );
          final scale = primary.height / 28;
          expect(secondary.top - primary.bottom, closeTo(4 * scale, .01));
          expect(tester.takeException(), isNull);
        },
        variant: macOS,
      );
    }
  }

  for (final outputsOnly in [false, true]) {
    for (final variant in Adi2Variant.values) {
      for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
        testWidgets(
          'Round 37 ${variant.name}: crossfeed direct choices at $size outputsOnly=$outputsOnly',
          (tester) async {
            ctrl.dispose();
            host = _Host();
            ctrl = _Controller(variant, host);
            await show(tester, size: size);
            if (outputsOnly) await nav(tester, 'outputs');
            final address = ctrl.selectedOutput!;
            final output = outputsFor(variant)
                .firstWhere((o) => o.address == address);
            final def = outputParams(
              variant,
              phones: output.phones,
              ess: ctrl.hasEss,
              ph34: address == Adi2Addr.ph34,
            ).firstWhere((d) => d.index == OutIdx.crossfeed);
            final segments = key('desktop-crossfeed-$address');
            expect(segments, findsOneWidget);
            final rects = [
              for (var level = def.min; level <= def.max; level++)
                tester.getRect(key('desktop-crossfeed-$address-$level')),
            ];
            for (final rect in rects.skip(1)) {
              expect(rect.top, rects.first.top);
            }
            expect(
              find.descendant(
                of: segments,
                matching: find.byType(DesktopDropdown<int>),
              ),
              findsNothing,
            );
            expect(
              find.descendant(
                of: segments,
                matching: find.byType(OutlinedButton),
              ),
              findsNWidgets(def.max - def.min + 1),
            );
            for (var level = def.min; level <= def.max; level++) {
              final button = key('desktop-crossfeed-$address-$level');
              await tester.ensureVisible(button);
              await tester.pumpAndSettle();
              expect(
                find.descendant(
                  of: button,
                  matching: find.text(def.format(level)),
                ),
                findsOneWidget,
              );
              expect(button.hitTestable(), findsOneWidget);
              await tester.tap(button);
              await tester.pumpAndSettle();
              expect(ctrl.writes.last, (address, OutIdx.crossfeed, level));
              expect(ctrl.value(address, OutIdx.crossfeed), level);
              for (var option = def.min; option <= def.max; option++) {
                final semantics = find
                    .ancestor(
                      of: key('desktop-crossfeed-$address-$option'),
                      matching: find.byType(Semantics),
                    )
                    .first;
                expect(
                  tester.widget<Semantics>(semantics).properties.selected,
                  option == level,
                );
              }
              expect(key('desktop-popup'), findsNothing);
              expect(tester.takeException(), isNull);
            }
            expect(ctrl.writes, [
              for (var level = def.min; level <= def.max; level++)
                (address, OutIdx.crossfeed, level),
            ]);
            ctrl.state = ConnState.reconnecting;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            for (var level = def.min; level <= def.max; level++) {
              expect(
                tester
                    .widget<OutlinedButton>(
                      key('desktop-crossfeed-$address-$level'),
                    )
                    .onPressed,
                isNull,
              );
            }
            ctrl.state = ConnState.connected;
            ctrl.values.remove(address << 8 | OutIdx.crossfeed);
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(segments, findsNothing);
            expect(tester.takeException(), isNull);
          },
          variant: macOS,
        );
      }
    }
  }

  testWidgets('Digital Out selection keeps the existing Basic Mode lock', (
    tester,
  ) async {
    ctrl.values[Adi2Addr.device << 8 | 6] = 3;
    await show(tester);
    await nav(tester, 'device');
    final row = key('desktop-param-${Adi2Addr.device}-7');
    final dropdown = tester.widget<DesktopDropdown<int>>(
      find.descendant(of: row, matching: find.byType(DesktopDropdown<int>)),
    );
    expect(dropdown.onChanged, isNull);
    expect(ctrl.writes, isEmpty);
  }, variant: macOS);

  testWidgets('EQ has only three tabs and exposes a larger shared live EQ', (
    tester,
  ) async {
    await show(tester);
    await nav(tester, 'eq');
    expect(key('desktop-eq-tab-device'), findsOneWidget);
    expect(key('desktop-eq-tab-personal'), findsOneWidget);
    expect(key('desktop-eq-tab-favorites'), findsOneWidget);
    expect(key('desktop-eq-tab-library'), findsNothing);
    expect(find.text('Bibliothek'), findsNothing);
    expect(key('desktop-eq-save-favorite'), findsOneWidget);
    expect(
      tester.widget<SetupsPage>(find.byType(SetupsPage)).desktopEq,
      isTrue,
    );
    final eq = tester.widget<EqPage>(find.byType(EqPage));
    expect(eq.desktop, isTrue);
    expect(eq.desktopPresets, isFalse);
    expect(tester.widget<EqPlot>(find.byType(EqPlot)).bandCurves, isTrue);
    expect(key('desktop-preset-1'), findsNothing);
    await tester.tap(key('desktop-device-preset-4'));
    await tester.pumpAndSettle();
    await tester.tap(key('desktop-device-preset-load'));
    await tester.pumpAndSettle();
    expect(ctrl.loadedPresets, [(Adi2Addr.line + 1, 6)]);
    await tester.tap(key('desktop-device-preset-save'));
    await settleIo(tester);
    expect(ctrl.stored, isNull);
    expect(find.text('Preset 5 überschreiben?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
    await settle(tester);
    expect(ctrl.stored?.$1, Adi2Addr.line + 1);
    expect(ctrl.stored?.$3, 4);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Personal presets search, load via existing EQ writes and persist favorites',
    (tester) async {
      await tester.runAsync(
        () => EqLibrary.save([
          AppEqPreset(
            name: 'Studio Test',
            dual: false,
            left: {eqBands[0].gainIdx: -4},
            right: {},
          ),
          AppEqPreset(
            name: 'Other',
            dual: false,
            left: {eqBands[0].gainIdx: -2},
            right: {},
          ),
        ]),
      );
      await show(tester);
      await nav(tester, 'eq');
      await tester.tap(key('desktop-eq-tab-personal'));
      await settle(tester);
      await tester.enterText(key('desktop-eq-search-personal'), 'studio');
      await tester.pumpAndSettle();
      expect(find.text('Studio Test'), findsOneWidget);
      expect(find.text('Other'), findsNothing);
      await tester.tap(find.text('Studio Test'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites, isEmpty);
      await tester.tap(key('desktop-personal-preset-load'));
      await tester.pumpAndSettle();
      expect(
        ctrl.eqWrites,
        contains((Adi2Addr.line + 1, eqBands[0].gainIdx, -4)),
      );
      await tester.tap(find.byTooltip('Zu Favoriten hinzufügen'));
      await tester.pumpAndSettle();
      final favorite = AppSettings.instance.eqFavorites.singleWhere(
        (key) => key.startsWith('app|Studio Test|'),
      );
      expect(favorite, isNotEmpty);
      expect(
        (await SharedPreferences.getInstance()).getStringList('eq_favorites'),
        contains(favorite),
      );
      await tester.tap(key('desktop-eq-tab-favorites'));
      await settle(tester);
      expect(find.text('Studio Test'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    testWidgets(
      'Round 6 all device presets fit a fixed two-column grid at $size',
      (tester) async {
        await show(tester, size: size);
        await nav(tester, 'eq');
        final grid = key('desktop-device-preset-grid');
        expect(
          find.descendant(of: grid, matching: find.byType(Scrollable)),
          findsNothing,
        );
        final bounds = tester.getRect(grid);
        for (var row = 0; row < 10; row++) {
          final left = tester.getRect(key('desktop-device-preset-$row'));
          final right = tester.getRect(
            key('desktop-device-preset-${row + 10}'),
          );
          expect(left.top, closeTo(right.top, 1));
          expect(left.right, lessThan(right.left));
          for (final rect in [left, right]) {
            expect(rect.top, greaterThanOrEqualTo(bounds.top));
            expect(rect.bottom, lessThanOrEqualTo(bounds.bottom));
          }
        }
        final actions = tester.getRect(key('desktop-preset-actions'));
        expect(actions.top, greaterThanOrEqualTo(bounds.bottom));
        expect(actions.bottom, lessThanOrEqualTo(size.height));
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  testWidgets(
    'Round 6 device favorite saves its sound data and supports removal',
    (tester) async {
      await show(tester);
      await nav(tester, 'eq');
      await tester.tap(key('desktop-device-preset-14'));
      await tester.tap(key('desktop-eq-save-favorite'));
      await settle(tester);
      final items = await tester.runAsync(EqLibrary.load);
      final saved = items!.singleWhere((preset) => preset.name == 'Device 15');
      expect(saved.left, {4: -2});
      expect(
        AppSettings.instance.eqFavorites.any(
          (value) => value.startsWith('app|Device 15|'),
        ),
        isTrue,
      );
      expect(
        find.descendant(
          of: key('desktop-eq-save-favorite'),
          matching: find.text('Aus Favoriten entfernen'),
        ),
        findsOneWidget,
      );
      await tester.tap(key('desktop-eq-save-favorite'));
      await settle(tester);
      expect(
        AppSettings.instance.eqFavorites.any(
          (value) => value.startsWith('app|Device 15|'),
        ),
        isFalse,
      );
      expect(ctrl.loadedPresets, isEmpty);
      expect(ctrl.writes, isEmpty);
      expect(ctrl.eqWrites, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Round 6 status names each active DSP function', (tester) async {
    ctrl.values[Adi2Addr.line << 8 | OutIdx.loudness] = 1;
    ctrl.values[Adi2Addr.line << 8 | OutIdx.crossfeed] = 2;
    ctrl.values[(Adi2Addr.line + 1) << 8 | EqIdx2.enable] = 1;
    await show(tester);
    await nav(tester, 'status');
    for (final name in ['EQ', 'Loudness', 'Crossfeed 2']) {
      expect(key('desktop-dsp-${Adi2Addr.line}-$name'), findsOneWidget);
      expect(
        find.descendant(
          of: key('desktop-dsp-${Adi2Addr.line}-$name'),
          matching: find.text(name),
        ),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Setup loading reuses confirmation, cancel is inert, host remains blocked',
    (tester) async {
      ctrl.remote = false;
      ctrl.values[Adi2Addr.device << 8 | DevIdx.loadVolumeWithSetup] = 1;
      await show(tester);
      await nav(tester, 'setups');
      await tester.tap(key('desktop-setup-row-3'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-setup-load'));
      await tester.pumpAndSettle();
      expect(find.text('Setup laden?'), findsOneWidget);
      expect(
        find.text(
          'Die Lautstärke wird mit dem Setup geladen und kann lauter werden.',
        ),
        findsOneWidget,
      );
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(key('desktop-setup-load'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Laden'));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, [3]);
      ctrl.remote = true;
      ctrl.local = false;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      expect(
        tester.widget<OutlinedButton>(key('desktop-setup-load')).onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('Setup save and rename reuse their dialogs', (tester) async {
    await show(tester);
    await nav(tester, 'setups');
    await tester.tap(key('desktop-setup-row-2'));
    await tester.pumpAndSettle();
    await tester.tap(key('desktop-setup-save'));
    await tester.pumpAndSettle();
    expect(ctrl.savedSetups, isEmpty);
    expect(find.text('Setup 2 überschreiben?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
    await tester.pumpAndSettle();
    expect(ctrl.savedSetups, [2]);
    await tester.tap(key('desktop-setup-rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Monitore');
    await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
    await tester.pumpAndSettle();
    expect(ctrl.renamedSetup, (2, 'Monitore'));
    expect(find.text('Monitore'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Backup list restores only after the existing confirmation with the EQ option',
    (tester) async {
      final backup = Adi2Backup(
        variant: 'pro',
        label: 'ADI-2 Pro',
        created: DateTime(2026, 11, 26),
        values: {Adi2Addr.device << 8 | 2: 0},
        presets: [],
        setupNames: {},
      );
      await tester.runAsync(() => BackupStore.save(backup));
      await show(tester);
      // Die Liste lädt beim Öffnen per Datei-I/O: Seite in runAsync öffnen.
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('desktop-nav-setups')));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('26.11.2026'), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Wiederherstellen'));
      await tester.pumpAndSettle();
      expect(find.text('Backup wiederherstellen?'), findsOneWidget);
      expect(ctrl.restored, isNull);
      final option = tester.widget<CheckboxListTile>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(CheckboxListTile),
        ),
      );
      expect(option.value, isTrue);
      await tester.tap(find.widgetWithText(FilledButton, 'Wiederherstellen'));
      await tester.pumpAndSettle();
      expect(ctrl.restored?.$2, isTrue);
      expect(ctrl.restored?.$1.variant, 'pro');
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Desktop channel status includes automatic mute and manual mute',
    (tester) async {
      ctrl.dispose();
      host = _Host();
      ctrl = _Controller(Adi2Variant.dac, host);
      ctrl.status = Adi2Status([1, ...List<int>.filled(12, 0)]);
      ctrl.values[Adi2Addr.device << 8 | 1] = 1;
      ctrl.values[Adi2Addr.ph12 << 8 | OutIdx.mute] = 1;
      await show(tester);
      expect(key('desktop-mute-badge-${Adi2Addr.line}'), findsNothing);
      await nav(tester, 'status');
      final channels = key('desktop-channel-status');
      expect(channels, findsOneWidget);
      expect(
        find.descendant(of: channels, matching: find.text('Auto-Mute')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: channels, matching: find.text('Stumm')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: channels, matching: find.text('Output State')),
        findsNWidgets(3),
      );
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Status shows known device serial, warnings, and only client display metadata',
    (tester) async {
      host.credentials = const HostCredentials(
        HostEndpoint(
          id: 'private-host-id',
          name: 'Local Host',
          address: '127.0.0.1',
          port: 47321,
        ),
        'CLIENT-SERIAL-MUST-STAY-HIDDEN',
        'PRIVATE-PAIRING-KEY',
      );
      // Status IO2 bit 18 = DC error on Phones 1.
      final raw = List<int>.filled(13, 0);
      raw[7] = 16;
      ctrl.status = Adi2Status(raw);
      await show(tester);
      await nav(tester, 'status');
      expect(find.text('12345678'), findsOneWidget);
      expect(find.text(tr('Verbunden über Host')), findsNothing);
      expect(
        find.descendant(
          of: key('desktop-status-usb-input'),
          matching: find.text(tr('Verbindung')),
        ),
        findsNothing,
      );
      expect(find.text('Seriennummer'), findsOneWidget);
      expect(key('desktop-channel-status'), findsOneWidget);
      expect(
        find.text('Output State'),
        findsNWidgets(outputsFor(ctrl.variant).length),
      );
      expect(find.textContaining('DC-Schutz'), findsOneWidget);
      expect(
        find.descendant(
          of: key('desktop-status-page'),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );
      expect(find.text('Wohnzimmer').hitTestable(), findsOneWidget);
      expect(find.text('Wohnzimmer'), findsOneWidget);
      expect(find.text('Android'), findsOneWidget);
      expect(find.text('Mobil'), findsOneWidget);
      expect(find.text('iPhone'), findsOneWidget);
      expect(find.text('1.3.1+11'), findsOneWidget);
      expect(find.text('Warnung'), findsOneWidget);
      expect(find.text('Client-Seriennummer'), findsNothing);
      expect(
        find.textContaining('CLIENT-SERIAL-MUST-STAY-HIDDEN'),
        findsNothing,
      );
      expect(find.textContaining('PRIVATE-PAIRING-KEY'), findsNothing);
      expect(find.textContaining('private-host-id'), findsNothing);
      expect(
        find.text('Firmware'),
        findsNothing,
      ); // no firmware data in this controller
      expect(find.text('Seriennummer').hitTestable(), findsOneWidget);
      ctrl.serial = null;
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Seriennummer'), findsNothing);
      expect(find.text('12345678'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets('All desktop workspaces also fit the 1100×700 boundary', (
    tester,
  ) async {
    await show(tester, size: const Size(1100, 700));
    for (final page in ['inputs', 'eq', 'setups', 'device', 'status']) {
      await nav(tester, page);
      expect(key('desktop-$page-page'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: page);
    }
  }, variant: macOS);
  testWidgets(
    'Round 9: local embedded setup actions retain confirmations and slot',
    (tester) async {
      ctrl.values[Adi2Addr.device << 8 | DevIdx.loadVolumeWithSetup] = 1;
      await show(tester);
      expect(ctrl.viaHost, isTrue);
      expect(ctrl.embeddedHost && ctrl.usesLocalHost, isTrue);
      await tester.tap(key('desktop-setup-5'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-setup-load'));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(find.widgetWithText(TextButton, tr('Abbrechen')));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, isEmpty);
      await tester.tap(key('desktop-setup-load'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, tr('Laden')));
      await tester.pumpAndSettle();
      expect(ctrl.loadedSetups, [5]);
      expect(key('desktop-setup-loaded-5'), findsOneWidget);
      await tester.tap(key('desktop-setup-factory'));
      await tester.pumpAndSettle();
      expect(ctrl.factoryLoads, 0);
      await tester.tap(find.widgetWithText(TextButton, tr('Abbrechen')));
      await tester.pumpAndSettle();
      expect(ctrl.factoryLoads, 0);
      await tester.tap(key('desktop-setup-factory'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, tr('Werkseinstellung')),
      );
      await tester.pumpAndSettle();
      expect(ctrl.factoryLoads, 1);
      expect(key('desktop-setup-loaded-5'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final size in [const Size(1440, 900), const Size(800, 500)]) {
    testWidgets(
      'Round 26 status groups and filters fit $size without scrolling',
      (tester) async {
        ctrl.dispose();
        host = _Host();
        ctrl = _Controller(Adi2Variant.pro4ex, host);
        ctrl.status = Adi2Status(List.filled(13, 127)..[9] = 2);
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          await show(tester, fullHost: true, size: size);
          await nav(tester, 'status');
          final page = key('desktop-status-page');
          for (final title in ['Gerät', 'Clock / Sync', 'USB / Host', 'USB']) {
            expect(
              find.descendant(
                of: page,
                matching: find.byWidgetPredicate(
                  (w) => w is DesktopCard && w.title == tr(title),
                ),
              ),
              findsOneWidget,
            );
          }
          expect(
            find.descendant(of: page, matching: find.text(tr('Eingänge'))),
            findsOneWidget,
          );
          expect(
            find.descendant(of: page, matching: find.text(tr('Ausgänge'))),
            findsOneWidget,
          );
          expect(
            find.descendant(of: page, matching: find.byType(Scrollable)),
            findsNothing,
          );
          final warnings = tester.widget<Tooltip>(
            key('desktop-status-warnings'),
          );
          for (final warning in [
            'DC erkannt Line',
            'DC erkannt Phones',
            'DC-Fehler Phones 1',
            'DC-Fehler Phones 2',
            'Überstrom Phones 1',
            'Überstrom Phones 2',
          ]) {
            expect(warnings.message, contains(tr(warning)));
          }
          expect(
            find.descendant(
              of: key('desktop-status-inputs'),
              matching: key('desktop-status-input-usb'),
            ),
            findsNothing,
          );
          for (final output in outputsFor(ctrl.variant)) {
            final card = find.descendant(
              of: page,
              matching: find.byWidgetPredicate(
                (w) => w is DesktopCard && w.title == output.name,
              ),
            );
            expect(
              find.descendant(of: card, matching: find.text(tr('DA-Filter'))),
              findsOneWidget,
            );
          }
          final bounds = tester.getRect(page);
          for (final element
              in find
                  .descendant(of: page, matching: find.byType(DesktopCard))
                  .evaluate()) {
            final rect = tester.getRect(find.byWidget(element.widget));
            expect(rect.left, greaterThanOrEqualTo(bounds.left - .1));
            expect(rect.right, lessThanOrEqualTo(bounds.right + .1));
            expect(rect.bottom, lessThanOrEqualTo(bounds.bottom + .1));
          }
          expect(tester.takeException(), isNull);
        }
      },
      variant: macOS,
    );
  }

  for (final variant in Adi2Variant.values) {
    for (final language in AppLanguage.values) {
      for (final size in [
        const Size(1100, 700),
        const Size(1440, 900),
        const Size(1920, 1080),
      ]) {
        testWidgets(
          'Round 9 ${variant.name}/${language.name}/$size: navigation and Status fit',
          (tester) async {
            ctrl.dispose();
            host = _Host();
            ctrl = _Controller(variant, host);
            AppLang.instance.language = language;
            for (final output in outputsFor(variant)) {
              for (final index in [
                OutIdx.loudness,
                OutIdx.mono,
                OutIdx.msProc,
                OutIdx.polarity,
                OutIdx.crossfeed,
                OutIdx.lockVolume,
                OutIdx.dim,
              ]) {
                ctrl.values[output.address << 8 | index] = 1;
              }
              ctrl.values[(output.address + 1) << 8 | EqIdx2.enable] = 1;
            }
            ctrl.status = Adi2Status(List.filled(13, 127)..[9] = 2);
            await show(tester, fullHost: true, size: size);
            final order = [
              'overview',
              if (variant.hasInput) 'inputs',
              'outputs',
              'eq',
              'setups',
              'device',
              'status',
            ];
            for (var i = 1; i < order.length; i++) {
              expect(
                tester.getCenter(key('desktop-nav-${order[i]}')).dy,
                greaterThan(
                  tester.getCenter(key('desktop-nav-${order[i - 1]}')).dy,
                ),
              );
            }
            await nav(tester, 'status');
            final page = key('desktop-status-page');
            expect(
              find.descendant(of: page, matching: find.byType(Scrollable)),
              findsNothing,
            );
            expect(key('desktop-status-inputs'), findsOneWidget);
            final inputs = tester.getRect(key('desktop-status-inputs'));
            for (final output in outputsFor(variant)) {
              final card = find.descendant(
                of: key('desktop-channel-status'),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is DesktopCard && widget.title == output.name,
                ),
              );
              expect(inputs.bottom, lessThan(tester.getRect(card).top));
            }
            final bounds = tester.getRect(page);
            for (final card
                in find
                    .descendant(of: page, matching: find.byType(DesktopCard))
                    .evaluate()) {
              final rect = tester.getRect(find.byWidget(card.widget));
              expect(rect.top, greaterThanOrEqualTo(bounds.top));
              expect(rect.bottom, lessThanOrEqualTo(bounds.bottom));
            }
            for (final row
                in find
                    .descendant(of: page, matching: find.byType(DesktopInfoRow))
                    .evaluate()) {
              // DSP-Chips stehen als Wrap rechtsbündig, nicht als Text.
              if ((row.widget as DesktopInfoRow).valueWidget != null) continue;
              final value = find
                  .descendant(
                    of: find.byWidget(row.widget),
                    matching: find.byType(Text),
                  )
                  .last;
              expect(tester.widget<Text>(value).textAlign, TextAlign.right);
              expect(
                tester.getRect(value).right,
                closeTo(tester.getRect(find.byWidget(row.widget)).right, .01),
              );
            }
            expect(tester.takeException(), isNull);
            await nav(tester, 'setups');
            for (var n = 1; n <= 9; n++) {
              expect(key('desktop-setup-row-$n'), findsOneWidget);
            }
            expect(
              find.descendant(
                of: key('desktop-setups-list'),
                matching: find.byType(Scrollable),
              ),
              findsNothing,
            );
            expect(find.byType(BottomSheet), findsNothing);
            expect(tester.takeException(), isNull);
          },
          variant: macOS,
        );
      }
    }
  }

  testWidgets(
    'Round 9: overview and input EQ expose fine steps and pointer repeat',
    (tester) async {
      await show(tester);
      for (final page in ['overview', 'inputs']) {
        if (page != 'overview') await nav(tester, page);
        final left = page == 'overview'
            ? ctrl.selectedOutput! + 1
            : Adi2Addr.input + 1;
        for (final param in [
          ('Freq', eqBands[0].freqIdx),
          ('Gain', eqBands[0].gainIdx),
          ('Q', eqBands[0].qIdx),
        ]) {
          final cell = key('desktop-eq-0-${param.$1}');
          final before = ctrl.eqValue(left, param.$2)!;
          final plus = find.descendant(
            of: cell,
            matching: find.byIcon(Icons.add),
          );
          final minus = find.descendant(
            of: cell,
            matching: find.byIcon(Icons.remove),
          );
          await tester.tap(plus);
          await tester.pumpAndSettle();
          expect(ctrl.eqWrites.last, (left, param.$2, before + 1));
          await tester.tap(minus);
          await tester.pumpAndSettle();
          expect(ctrl.eqWrites.last, (left, param.$2, before));
          final count = ctrl.eqWrites.length;
          final gesture = await tester.startGesture(tester.getCenter(plus));
          await tester.pump(const Duration(milliseconds: 600));
          await gesture.up();
          await tester.pumpAndSettle();
          expect(ctrl.eqWrites.length - count, greaterThanOrEqualTo(3));
          expect(ctrl.eqWrites.last.$3, greaterThan(before + 1));
          final after = ctrl.eqWrites.length;
          await tester.pump(const Duration(seconds: 1));
          expect(ctrl.eqWrites.length, after);
        }
      }
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Round 9: B/T labels and strip switch use existing enable write',
    (tester) async {
      await show(tester);
      for (final output in outputsFor(ctrl.variant)) {
        final a = output.address;
        if (a == Adi2Addr.ph12) continue; // Dual Phones is off in this fixture.
        await tester.tap(key('desktop-channel-header-$a'));
        await tester.pumpAndSettle();
        for (final pair in [('Bass', 'B'), ('Treble', 'T')]) {
          expect(
            find.descendant(
              of: key('desktop-${pair.$1}-$a-settings'),
              matching: find.text(pair.$2),
            ),
            findsOneWidget,
          );
        }
        final before = ctrl.eqValue(a + 1, EqIdx2.btEnable) ?? 1;
        final toggle = tester.widget<DesktopToggle>(key('desktop-strip-bt-$a'));
        expect(toggle.label, 'B/T');
        expect(toggle.large, isFalse);
        expect(toggle.compact, isTrue);
        expect(toggle.color, Palette.amber);
        expect(toggle.value, before == 1);
        final indicator = tester.widget<AnimatedContainer>(
          find.descendant(
            of: key('desktop-strip-bt-$a'),
            matching: find.byType(AnimatedContainer),
          ),
        );
        expect(indicator.constraints!.maxWidth, 26);
        expect(indicator.constraints!.maxHeight, 18);
        final mute = find.descendant(
          of: key('desktop-channel-$a'),
          matching: key('desktop-option-${tr('Mute')}'),
        );
        final muteToggle = find.descendant(
          of: mute,
          matching: find.byType(DesktopToggle),
        );
        final standard = tester.widget<AnimatedContainer>(
          find.descendant(of: mute, matching: find.byType(AnimatedContainer)),
        );
        expect(indicator.constraints, standard.constraints);
        Color thumbColor() =>
            (tester
                        .widget<Container>(
                          find
                              .descendant(
                                of: key('desktop-strip-bt-$a'),
                                matching: find.byType(Container),
                              )
                              .last,
                        )
                        .decoration!
                    as BoxDecoration)
                .color!;
        expect(thumbColor(), before == 1 ? Palette.amber : Palette.muted);

        expect(
          tester.getSize(key('desktop-strip-bt-$a')).height,
          tester.getSize(muteToggle).height,
        );
        expect(
          tester.getSize(key('desktop-strip-bt-$a')).width,
          tester.getSize(muteToggle).width,
        );
        await tester.tap(key('desktop-strip-bt-$a'));
        await tester.pumpAndSettle();
        expect(ctrl.writes.last, (a + 1, EqIdx2.btEnable, before == 1 ? 0 : 1));
        expect(
          tester.widget<DesktopToggle>(key('desktop-strip-bt-$a')).value,
          before != 1,
        );
        expect(thumbColor(), before == 1 ? Palette.muted : Palette.amber);
      }
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );
  testWidgets(
    'Output meters share post-volume peak/RMS and reject stale routes',
    (tester) async {
      final analyzer = _Analyzer();
      ctrl.selectedOutput = Adi2Addr.ph34;
      final a = Adi2Addr.line;
      ctrl.values[a << 8 | OutIdx.volume] = -300;
      ctrl.values[a << 8 | OutIdx.dim] = 0;
      ctrl.values[a << 8 | OutIdx.mute] = 0;
      ctrl.values[a << 8 | OutIdx.loopback] = 2;
      ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-12, -18],
        rms: [-20, -24],
        clipped: [false, false],
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: ctrl,
              builder: (_, _) => OutputsPage(
                ctrl: ctrl,
                desktopAnalyzer: analyzer,
                desktopOutputsOnly: true,
              ),
            ),
          ),
        ),
      );
      dynamic painter(int address) =>
          tester.widget<CustomPaint>(key('desktop-meter-$address')).painter;
      expect(painter(a).outputRms, isNull);
      analyzer.emit();
      await tester.pump();
      expect(painter(a).outputLevels, [-42.0, -48.0]);
      expect(painter(a).outputRms, [-50.0, -54.0]);
      expect(painter(Adi2Addr.ph34).outputLevels, isNull);
      String? number(String kind, int channel) =>
          tester.widget<Text>(key('desktop-meter-$kind-$a-$channel')).data;
      await tester.pump(const Duration(milliseconds: 200));
      expect(number('rms', 0), '-50,0');
      expect(number('rms', 1), '-54,0');
      for (final rms in <List<double>>[
        [],
        [double.nan, -24],
        [-20],
        [double.infinity, -24],
      ]) {
        analyzer.frame = AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [],
          peak: [-12, -18],
          rms: rms,
          clipped: [false, false],
        );
        analyzer.emit();
        await tester.pump(const Duration(milliseconds: 200));
        expect(number('rms', 0), '—');
        expect(number('rms', 1), '—');
        expect(number('value', 0), '-42,0');
      }
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-70, -71],
        rms: [-70.4, -71.6],
        clipped: [false, false],
      );
      analyzer.emit();
      await tester.pump(const Duration(milliseconds: 600));
      expect(number('value', 0), '-100');
      expect(number('value', 1), '-101');
      expect(number('rms', 0), '-100');
      expect(number('rms', 1), '-102');
      analyzer.frame = const AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [-12, -18],
        rms: [-20, -24],
        clipped: [false, false],
      );
      analyzer.emit();
      await tester.pump(const Duration(milliseconds: 200));
      ctrl.set(a, OutIdx.loopback, 3);
      await tester.pump();
      expect(painter(a).outputLevels, isNull);
      expect(painter(a).outputRms, isNull);
      expect(number('rms', 0), '—');
      analyzer.emit();
      await tester.pump();
      expect(painter(a).outputLevels, [-36.0, -42.0]);
      expect(painter(a).outputRms, [-44.0, -48.0]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(number('rms', 0), '-44,0');
      ctrl.set(a, OutIdx.dim, 1);
      await tester.pump();
      expect(painter(a).outputRms, [-64.0, -68.0]);
      ctrl.set(a, OutIdx.mute, 1);
      await tester.pump();
      expect(painter(a).outputRms, isNull);
      ctrl.set(a, OutIdx.mute, 0);
      analyzer.fresh = false;
      analyzer.emit();
      await tester.pump();
      expect(painter(a).outputRms, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      analyzer.dispose();
    },
    variant: macOS,
  );

  void expectEqRows(WidgetTester tester) {
    expectEqHeader(tester);
    final panel = key('desktop-eq-panel');
    for (final label in [
      '${tr('Filter')}\n${tr('type')}',
      '${tr('Freq')}\n${tr('Hz')}',
      '${tr('Gain')}\n${tr('dB')}',
    ]) {
      expect(
        find.descendant(of: panel, matching: find.text(label)),
        findsOneWidget,
      );
    }
    for (var band = 0; band < eqBands.length; band++) {
      for (final parameter in ['Freq', 'Gain', 'Q']) {
        final cell = key('desktop-eq-$band-$parameter');
        final minus = find.descendant(
          of: cell,
          matching: find.byIcon(Icons.remove),
        );
        final plus = find.descendant(
          of: cell,
          matching: find.byIcon(Icons.add),
        );
        final value = find.descendant(of: cell, matching: find.byType(Text));
        final minusRect = tester.getRect(minus);
        final plusRect = tester.getRect(plus);
        final valueRect = tester.getRect(value);
        expect(minusRect.center.dy, closeTo(valueRect.center.dy, .5));
        expect(plusRect.center.dy, closeTo(valueRect.center.dy, .5));
        expect(minusRect.right, lessThanOrEqualTo(valueRect.left + .5));
        expect(valueRect.right, lessThanOrEqualTo(plusRect.left + .5));
        final bounds = tester.getRect(cell);
        expect(minusRect.left, greaterThanOrEqualTo(bounds.left));
        expect(plusRect.right, lessThanOrEqualTo(bounds.right));
      }
    }
    expect(tester.takeException(), isNull);
  }

  for (final variant in [
    Adi2Variant.pro,
    Adi2Variant.pro4se,
    Adi2Variant.pro4ex,
  ]) {
    for (final channels in [2, 6, 8]) {
      testWidgets(
        'Round 31 ${variant.name}/$channels: real Dual Phones fallback and empty reason',
        (tester) async {
          ctrl.dispose();
          ctrl = _Controller(variant, _Host());
          ctrl.dualUnknown = true;
          const line = Adi2Addr.line, phones = Adi2Addr.ph12;
          ctrl.values[Adi2Addr.device << 8 | 8] = 1;
          ctrl.values[line << 8 | OutIdx.loopback] = channels == 2 ? 2 : 5;
          ctrl.values[phones << 8 | OutIdx.loopback] = 0;
          ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
          ctrl.values[line << 8 | OutIdx.volume] = -100;
          ctrl.values[phones << 8 | OutIdx.volume] = -200;
          ctrl.values.remove(line << 8 | OutIdx.dim);
          final analyzer = _Analyzer()..captureChannels = channels;
          addTearDown(analyzer.dispose);
          final frame = AnalyzerFrame(
            sampleRate: 48000,
            spectrum: const [],
            peak: const [-18, -20],
            rms: const [-22, -24],
            clipped: const [false, false],
          );
          if (channels == 2) {
            analyzer.frame = frame;
          } else {
            analyzer.pairs[1] = frame;
          }
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1440, 900);
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: OutputsPage(ctrl: ctrl, desktopAnalyzer: analyzer),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            ctrl.requestedReadbacks.expand((v) => v),
            contains(Adi2Addr.device << 8 | 8),
          );
          expect(
            tester.widget<Tooltip>(key('desktop-meter-reason-$phones')).message,
            tr('Dual Phones noch nicht bestaetigt'),
          );
          dynamic painter() =>
              tester.widget<CustomPaint>(key('desktop-meter-$phones')).painter;
          expect(painter().outputLevels, isNull);
          ctrl.dualUnknown = false;
          ctrl.notifyListeners();
          await tester.pump();
          analyzer.emit();
          await tester.pump();
          expect(painter().derived, isTrue);
          expect(painter().outputLevels, [-38.0, -40.0]);
          expect(painter().outputRms, [-42.0, -44.0]);
          // Missing Line Dim does not hide a valid pre-volume loopback.
          ctrl.values[phones << 8 | OutIdx.dim] = 1;
          ctrl.notifyListeners();
          await tester.pump();
          expect(painter().outputLevels, [-58.0, -60.0]);
          ctrl.values.remove(phones << 8 | OutIdx.dim);
          ctrl.notifyListeners();
          await tester.pump();
          expect(painter().outputLevels, isNull);
          expect(
            tester.widget<Tooltip>(key('desktop-meter-reason-$phones')).message,
            tr('Dim unbekannt'),
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
        variant: macOS,
      );
    }
  }

  for (final variant in Adi2Variant.values) {
    for (final size in [const Size(1440, 900), const Size(800, 500)]) {
      testWidgets(
        'Round 31 ${variant.name}/$size: all status rows have equal card heights',
        (tester) async {
          ctrl.dispose();
          ctrl = _Controller(variant, _Host());
          // Uneven content: one receiver has a bit-depth row, one output has DSP/Dim.
          ctrl.status = Adi2Status(List.filled(13, 127)..[9] = 2);
          ctrl.values[Adi2Addr.line << 8 | OutIdx.dim] = 1;
          ctrl.values[(Adi2Addr.line + 1) << 8 | EqIdx2.enable] = 1;
          await show(tester, size: size, fullHost: true);
          await nav(tester, 'status');
          final cards = find.descendant(
            of: key('desktop-status-page'),
            matching: find.byType(DesktopCard),
          );
          final rows = <double, List<Rect>>{};
          for (final element in cards.evaluate()) {
            final rect = tester.getRect(find.byWidget(element.widget));
            final top =
                rows.keys.where((v) => (v - rect.top).abs() < .5).firstOrNull ??
                rect.top;
            rows.putIfAbsent(top, () => []).add(rect);
          }
          expect(rows.values.where((r) => r.length > 1), hasLength(3));
          for (final row in rows.values) {
            for (final card in row) {
              expect(card.height, closeTo(row.first.height, .5));
              expect(card.bottom, closeTo(row.first.bottom, .5));
            }
          }
          expect(tester.takeException(), isNull);
        },
        variant: macOS,
      );
    }
  }

  for (final variant in [
    Adi2Variant.pro,
    Adi2Variant.pro4se,
    Adi2Variant.pro4ex,
  ]) {
    testWidgets(
      'Round 31 ${variant.name}: Outputs needs no scroll at standard size',
      (tester) async {
        ctrl.dispose();
        ctrl = _Controller(variant, _Host());
        await show(tester);
        await nav(tester, 'outputs');
        final scrolls = find.descendant(
          of: key('desktop-outputs-page'),
          matching: find.byType(Scrollable),
        );
        expect(scrolls, findsWidgets);
        for (final scroll in scrolls.evaluate()) {
          final state = tester.state<ScrollableState>(
            find.byWidget(scroll.widget),
          );
          expect(state.position.maxScrollExtent, closeTo(0, .5));
        }
        final player = tester.getRect(key('desktop-outputs-player'));
        final buttons = tester.getRect(key('desktop-auxiliary-windows'));
        expect(player.bottom, lessThanOrEqualTo(buttons.top));
        expect(tester.takeException(), isNull);
      },
      variant: macOS,
    );
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    for (final desktop in [false, true]) {
      testWidgets(
        'Round 31 ${variant.name}: RIAA block in ${desktop ? 'desktop' : 'compact'}',
        (tester) async {
          ctrl.dispose();
          ctrl = _Controller(variant, _Host());
          tester.view.physicalSize = desktop
              ? const Size(1440, 900)
              : const Size(600, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: ctrl,
                  builder: (_, _) => InputPage(ctrl: ctrl, desktop: desktop),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final section = key('riaa-section');
          if (!variant.isPro4) {
            expect(section, findsNothing);
            expect(key('desktop-riaa-record'), findsNothing);
          } else {
            expect(find.byType(RiaaSection), findsOneWidget);
            final record = key('desktop-riaa-record');
            if (desktop) {
              expect(record, findsOneWidget);
              expect(tester.getSize(record), const Size.square(36));
              final painter =
                  tester.widget<CustomPaint>(record).painter!
                      as RiaaRecordPainter;
              expect(painter.active, isFalse);
              expect(
                (Canvas canvas) => painter.paint(canvas, const Size.square(36)),
                paints
                  ..circle(radius: 17, color: Palette.bg)
                  ..circle(radius: 17, color: Palette.muted)
                  ..circle(radius: 17 * .83, color: Palette.muted)
                  ..circle(radius: 17 * .67, color: Palette.muted)
                  ..circle(radius: 17 * .51, color: Palette.muted)
                  ..circle(radius: 17 * .32, color: Palette.muted)
                  ..circle(radius: 1.8, color: Palette.bg),
              );
              final container = tester.widget<Container>(section);
              expect(container.margin, EdgeInsets.zero);
              expect(container.padding, const EdgeInsets.all(10));
              final tiles = find.descendant(
                of: key('desktop-input-settings'),
                matching: find.byType(ParamTile),
              );
              final previous = tiles
                  .evaluate()
                  .map((e) => e.widget)
                  .cast<ParamTile>()
                  .where((t) => t.def.index < 11)
                  .last;
              final previousRect = tester.getRect(find.byWidget(previous));
              final panel = find
                  .descendant(of: section, matching: find.byType(DecoratedBox))
                  .first;
              expect(
                tester.getRect(panel).top - previousRect.bottom,
                greaterThanOrEqualTo(12),
              );
            } else {
              expect(record, findsNothing);
              expect(
                find.descendant(
                  of: section,
                  matching: find.byIcon(Icons.album),
                ),
                findsOneWidget,
              );
            }
            BoxDecoration decoration() =>
                tester.widget<Container>(section).decoration! as BoxDecoration;
            expect((decoration().border! as Border).top.color, Palette.line);
            ctrl.values[Adi2Addr.input << 8 | 11] = 1;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect((decoration().border! as Border).top.color, Palette.amber);
            expect(decoration().color, Palette.amber.withValues(alpha: .10));
            if (desktop) {
              final painter =
                  tester
                          .widget<CustomPaint>(key('desktop-riaa-record'))
                          .painter!
                      as RiaaRecordPainter;
              expect(painter.active, isTrue);
              expect(
                painter.shouldRepaint(const RiaaRecordPainter(active: false)),
                isTrue,
              );
              expect((decoration().border! as Border).top.width, 2);
            }
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
        variant: macOS,
      );
    }
  }

  for (final deviceVariant in Adi2Variant.values) {
    for (final size in [
      const Size(640, 560),
      const Size(1100, 700),
      const Size(1440, 900),
      const Size(1920, 1200),
    ]) {
      testWidgets(
        'Round 50 ${deviceVariant.name}: all strip rows align at $size',
        (tester) async {
          ctrl.dispose();
          ctrl = _Controller(deviceVariant, _Host());
          final outputs = outputsFor(deviceVariant);
          final usb = deviceVariant.isDac ? 3 : 4;
          ctrl.status = Adi2Status(
            List.filled(13, 0)
              ..[1] = deviceVariant.isDac ? 10 : 5
              ..[9] = 4,
          );
          // Different value lengths, including the inactive Phones dash,
          // must not change the readout's fitting size or vertical position.
          for (var i = 0; i < outputs.length; i++) {
            ctrl.values[outputs[i].address << 8 | OutIdx.volume] = [
              -1145,
              0,
              60,
            ][i];
          }
          await show(tester, size: size);
          for (final page in ['overview', 'outputs']) {
            await nav(tester, page);
            for (final locale in AppLanguage.values) {
              AppLang.instance.language = locale;
              for (final dual in deviceVariant.isDac ? [true] : [false, true]) {
                ctrl.values[Adi2Addr.device << 8 | 8] = dual ? 1 : 0;
                for (final state in <(int?, int?, int)>[
                  (1, 1, 0), // Digital status on all active strips.
                  (1, usb, 1), // SRC plus a strip without digital status.
                  (usb, 1, 0), // Only Phones 3/4 has digital status.
                  (null, 1, 0), // Missing Line source readback.
                  (null, null, 0), // Source placeholders in all strips.
                ]) {
                  for (final output in outputs) {
                    final sourceKey = output.address << 8 | OutIdx.source;
                    final source = output.address == Adi2Addr.ph34
                        ? state.$2
                        : state.$1;
                    if (source == null) {
                      ctrl.values.remove(sourceKey);
                    } else {
                      ctrl.values[sourceKey] = source;
                    }
                  }
                  ctrl.values[Adi2Addr.device << 8 | DevIdx.srcMode] = state.$3;
                  ctrl.notifyListeners();
                  await tester.pumpAndSettle();
                  final tops = <String, double>{};
                  for (final output in outputs) {
                    final a = output.address;
                    final reason =
                        '$deviceVariant/$size/$page/$locale/dual=$dual/$state/$a';
                    final sourceRow = key('desktop-channel-source-row-$a');
                    expect(tester.getSize(sourceRow).height, 40);
                    final rects = <String, Rect>{
                      'source': tester.getRect(sourceRow),
                      'volume': tester.getRect(
                        key('desktop-volume-readout-$a'),
                      ),
                      'bt': tester.getRect(key('desktop-strip-bt-$a')),
                      'meter': tester.getRect(key('desktop-meter-$a')),
                      'fader': tester.getRect(key('desktop-volume-$a')),
                      'volume track': trackRect(
                        tester,
                        key('desktop-volume-slider-$a'),
                      ),
                      for (final tone in ['Bass', 'Treble'])
                        '$tone track': trackRect(
                          tester,
                          key('desktop-$tone-$a-slider'),
                        ),
                    };
                    for (final entry in rects.entries) {
                      tops.putIfAbsent(entry.key, () => entry.value.top);
                      expect(
                        entry.value.top,
                        closeTo(tops[entry.key]!, .5),
                        reason: '${entry.key}: $reason',
                      );
                    }
                  }
                  expect(tester.takeException(), isNull);
                }
              }
            }
          }
          expect(ctrl.writes, isEmpty);
        },
        variant: macOS,
      );

      testWidgets(
        'Round 47 ${deviceVariant.name}: status centered over meter at $size',
        (tester) async {
          ctrl.dispose();
          ctrl = _Controller(deviceVariant, _Host());
          ctrl.values[Adi2Addr.device << 8 | 8] = 1;
          for (final output in outputsFor(deviceVariant)) {
            ctrl.values[output.address << 8 | OutIdx.source] = 1;
          }
          void receiver(bool synced) {
            ctrl.status = Adi2Status(
              List.filled(13, 0)
                ..[1] = deviceVariant.isDac
                    ? (synced ? 10 : 2)
                    : (synced ? 5 : 1)
                ..[9] = 4,
            );
          }

          ctrl.values[Adi2Addr.device << 8 | DevIdx.srcMode] = 0;
          receiver(false);
          await show(tester, size: size);
          for (final page in ['overview', 'outputs']) {
            await nav(tester, page);
            for (final locale in AppLanguage.values) {
              AppLang.instance.language = locale;
              for (final state in [
                (false, 0, -1145, false),
                (true, 0, 0, false),
                (false, 1, 60, false),
                (true, 1, -1145, true),
              ]) {
                receiver(state.$1);
                ctrl.values[Adi2Addr.device << 8 | DevIdx.srcMode] = state.$2;
                for (final output in outputsFor(deviceVariant)) {
                  final a = output.address;
                  ctrl.values[a << 8 | OutIdx.volume] = state.$3;
                  ctrl.values[a << 8 | OutIdx.lockVolume] = state.$4 ? 1 : 0;
                }
                ctrl.notifyListeners();
                await tester.pumpAndSettle();
                expect(
                  tester
                      .widget<Text>(key('desktop-output-sync-${Adi2Addr.line}'))
                      .data,
                  state.$1 ? 'Sync' : 'Lock',
                );
                expect(
                  key('desktop-output-src-${Adi2Addr.line}'),
                  state.$2 == 1 && !deviceVariant.isDac
                      ? findsOneWidget
                      : findsNothing,
                );
                for (final output in outputsFor(deviceVariant)) {
                  final a = output.address;
                  final status = key('desktop-output-status-$a');
                  expect(status, findsOneWidget);
                  final box = tester.renderObject<RenderBox>(
                    key('desktop-channel-$a'),
                  );
                  final scale = box.getTransformTo(null).entry(0, 0).abs();
                  final bt = tester.getRect(key('desktop-strip-bt-$a'));
                  final statusRect = tester.getRect(status);
                  final meter = tester.getRect(key('desktop-meter-$a'));
                  final volume = tester.getRect(
                    key('desktop-volume-readout-$a'),
                  );
                  final bass = tester.getRect(
                    find.byKey(ValueKey(('desktop-tone', a, 5))),
                  );
                  final treble = tester.getRect(
                    find.byKey(ValueKey(('desktop-tone', a, 6))),
                  );
                  final reason =
                      '${deviceVariant.name}/$a/$page/$locale/$state';
                  expect(
                    statusRect.center.dx,
                    closeTo(meter.center.dx, .5),
                    reason: reason,
                  );
                  expect(statusRect.bottom, lessThanOrEqualTo(meter.top));
                  expect(
                    volume.right,
                    lessThanOrEqualTo(statusRect.left + .01),
                    reason: reason,
                  );
                  expect(
                    bt.center.dx,
                    closeTo((bass.center.dx + treble.center.dx) / 2, .5),
                    reason: reason,
                  );
                  expect(
                    bt.left - statusRect.right,
                    greaterThanOrEqualTo(8 * scale - .01),
                    reason: reason,
                  );
                  final strip = tester.getRect(key('desktop-channel-$a'));
                  expect(statusRect.left, greaterThanOrEqualTo(strip.left));
                  expect(bt.right, lessThanOrEqualTo(strip.right + .01));
                }
                expect(tester.takeException(), isNull);
              }
            }
          }
          expect(ctrl.writes, isEmpty);
        },
        variant: macOS,
      );
    }
  }

  testWidgets(
    'Round 31 digital Sync/Lock badges and header use receiver bits',
    (tester) async {
      ctrl.values[Adi2Addr.device << 8 | DevIdx.srcMode] = 0;
      // Dig Thru with one unambiguous locked receiver; Auto resolves to SPDIF.
      ctrl.values[Adi2Addr.line << 8 | OutIdx.source] = 0;
      ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.source] = 0;
      ctrl.status = Adi2Status(
        List.filled(13, 0)
          ..[1] = 2
          ..[9] = 4,
      );
      await show(tester);
      expect(
        tester.widget<Text>(key('desktop-output-sync-${Adi2Addr.line}')).data,
        'Lock',
      );
      expect(
        tester
            .widget<Text>(key('desktop-output-sync-${Adi2Addr.line}'))
            .style!
            .color,
        desktopLockColor,
      );
      expect(key('desktop-digital-lock-warning'), findsOneWidget);
      expect(
        tester.widget<Text>(key('desktop-signal-info')).style!.fontSize,
        greaterThan(desktopFontSize(11)),
      );
      ctrl.status = Adi2Status(
        List.filled(13, 0)
          ..[1] = 10
          ..[9] = 4,
      );
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(key('desktop-output-sync-${Adi2Addr.line}')).data,
        'Sync',
      );
      expect(
        tester
            .widget<Text>(key('desktop-output-sync-${Adi2Addr.line}'))
            .style!
            .color,
        Palette.green,
      );
      expect(key('desktop-digital-lock-warning'), findsNothing);
      ctrl.values[Adi2Addr.line << 8 | OutIdx.source] = 3; // Analog.
      ctrl.notifyListeners();
      await tester.pumpAndSettle();
      expect(key('desktop-output-sync-${Adi2Addr.line}'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  for (final deviceVariant in Adi2Variant.values) {
    for (final locale in AppLanguage.values) {
      testWidgets(
        'Round 36 ${deviceVariant.name}/${locale.name}: SRC badges and clock hints follow readbacks',
        (tester) async {
          // The controller owns and disposes its host, so replace both.
          ctrl.dispose();
          host = _Host();
          ctrl = _Controller(deviceVariant, host);
          AppLang.instance.language = locale;
          const srcKey = Adi2Addr.device << 8 | DevIdx.srcMode;
          const a = Adi2Addr.line;
          final sync = key('desktop-output-sync-$a');
          final src = key('desktop-output-src-$a');
          final headerSrc = key('desktop-src-status');
          final warning = key('desktop-digital-lock-warning');
          void receiver(int io) {
            ctrl.status = Adi2Status(
              List.filled(13, 0)
                ..[1] = io
                ..[9] = 4,
            );
          }

          void source(int raw) {
            ctrl.values[a << 8 | OutIdx.source] = raw;
            ctrl.values[Adi2Addr.ph34 << 8 | OutIdx.source] = raw;
          }

          ctrl.values[srcKey] = 1;
          source(1); // AES on Pro; coax on DAC.
          receiver(deviceVariant.isDac ? 2 : 1);
          await show(
            tester,
            size: deviceVariant.isPro4
                ? const Size(1000, 650)
                : const Size(1440, 900),
          );

          if (deviceVariant.isDac) {
            expect(headerSrc, findsNothing);
            expect(src, findsNothing);
            expect(tester.widget<Text>(sync).style!.color, desktopLockColor);
            expect(warning, findsOneWidget);
            ctrl.values[srcKey] = 2;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(headerSrc, findsNothing);
            expect(src, findsNothing);
            expect(warning, findsOneWidget);
          } else {
            expect(tester.widget<Text>(headerSrc).data, 'SRC: AES');
            final signal = key('desktop-signal-info');
            expect(tester.widget<Text>(signal).maxLines, 1);
            expect(
              tester.getRect(headerSrc).top,
              greaterThanOrEqualTo(tester.getRect(signal).bottom - .01),
            );
            expect(
              tester.getRect(headerSrc).left,
              closeTo(tester.getRect(signal).left, .01),
            );

            expect(tester.widget<Text>(sync).data, 'Lock');
            expect(tester.widget<Text>(sync).style!.color, Palette.green);
            expect(tester.widget<Text>(src).data, 'SRC');
            expect(warning, findsNothing);

            // Actual Sync still comes from receiver bits with SRC enabled.
            receiver(5);
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(tester.widget<Text>(sync).data, 'Sync');
            expect(src, findsOneWidget);
            expect(warning, findsNothing);

            source(2);
            receiver(2); // SPDIF only locked, SRC off.
            ctrl.values[srcKey] = 0;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(
              tester.widget<Text>(headerSrc).data,
              locale == AppLanguage.de ? 'SRC: aus' : 'SRC: off',
            );
            expect(tester.widget<Text>(sync).data, 'Lock');
            expect(tester.widget<Text>(sync).style!.color, desktopLockColor);
            expect(src, findsNothing);
            expect(warning, findsOneWidget);

            ctrl.values[srcKey] = 2;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(tester.widget<Text>(headerSrc).data, 'SRC: SPDIF');
            expect(tester.widget<Text>(sync).style!.color, Palette.green);
            expect(src, findsOneWidget);
            expect(warning, findsNothing);

            // SRC on the other receiver cannot fix this output's Lock.
            ctrl.values[srcKey] = 1;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(tester.widget<Text>(headerSrc).data, 'SRC: AES');
            expect(tester.widget<Text>(sync).style!.color, desktopLockColor);
            expect(src, findsNothing);
            expect(warning, findsOneWidget);

            // Missing and unconfirmed SRC values must not imply a mode.
            for (final raw in [null, 3, 2]) {
              if (raw == null) {
                ctrl.values.remove(srcKey);
              } else {
                ctrl.values[srcKey] = raw;
              }
              ctrl.confirmedRoutes = raw != 2;
              ctrl.notifyListeners();
              await tester.pumpAndSettle();
              expect(headerSrc, findsNothing);
              expect(src, findsNothing);
              expect(tester.widget<Text>(sync).style!.color, desktopLockColor);
              expect(warning, findsOneWidget);
            }

            // Header SRC does not depend on the selected source or Lock bits.
            ctrl.confirmedRoutes = true;
            ctrl.values[srcKey] = 1;
            ctrl.status = null;
            ctrl.notifyListeners();
            await tester.pumpAndSettle();
            expect(tester.widget<Text>(headerSrc).data, 'SRC: AES');
            expect(sync, findsNothing);
            expect(src, findsNothing);
            expect(warning, findsNothing);
          }
          expect(tester.takeException(), isNull);
          expect(ctrl.writes, isEmpty);
        },
        variant: macOS,
      );
    }
  }

  void expectSaveAligned(WidgetTester tester) {
    final save = key('desktop-preset-save');
    final saveRect = tester.getRect(save);
    final banks = tester.getRect(key('desktop-preset-banks'));
    final bar = tester.getRect(key('desktop-preset-bar'));
    expect(saveRect.center.dy, closeTo(banks.center.dy, .5));
    expect(saveRect.height, closeTo(banks.height, .5));
    final bt = tester.getRect(key('desktop-load-bt'));
    expect(bt.right, closeTo(bar.right, .5));
    expect(saveRect.right, lessThan(bt.left));
    for (var bank = 0; bank < 2; bank++) {
      final button = tester.getRect(key('desktop-preset-bank-$bank'));
      final preset = tester.getRect(
        key(
          'desktop-preset-${(key('desktop-preset-1').evaluate().isNotEmpty ? 0 : 10) + bank + 3}',
        ),
      );
      expect(button.center.dx, closeTo(preset.center.dx, .5));
      expect(button.width, closeTo(preset.width, .5));
    }
    final shape = tester.widget<OutlinedButton>(save).style!.shape!.resolve({});
    expect(
      (shape as RoundedRectangleBorder).borderRadius,
      BorderRadius.circular(6),
    );
  }

  for (final deviceVariant in Adi2Variant.values) {
    for (final locale in AppLanguage.values) {
      testWidgets(
        'Round 10 ${deviceVariant.name}/${locale.name}: EQ values stay between minus/plus in every desktop view',
        (tester) async {
          ctrl.dispose();
          host = _Host();
          ctrl = _Controller(deviceVariant, host);
          AppLang.instance.language = locale;
          // Exercise the widest values too, including 20.000 Hz and negatives.
          for (final address in [
            for (final output in outputsFor(deviceVariant)) output.address + 1,
            if (deviceVariant.hasInput) Adi2Addr.input + 1,
          ]) {
            for (final band in eqBands) {
              ctrl.values[address << 8 | band.freqIdx] = band.maxF;
              ctrl.values[address << 8 | band.gainIdx] = -24;
              ctrl.values[address << 8 | band.qIdx] = (band.maxQ * 10).round();
            }
          }
          await show(tester);
          expectEqRows(tester);
          expectSaveAligned(tester);
          await tester.tap(
            find.descendant(
              of: key('desktop-eq-panel'),
              matching: find.byIcon(Icons.fullscreen),
            ),
          );
          await tester.pumpAndSettle();
          expectEqRows(tester);
          expectSaveAligned(tester);
          await tester.tap(key('desktop-eq-close'));
          await tester.pumpAndSettle();
          if (deviceVariant.hasInput) {
            await nav(tester, 'inputs');
            expectEqRows(tester);
            expectSaveAligned(tester);
          }
          await nav(tester, 'eq');
          expectEqRows(tester);
          final target = key('desktop-eq-target');
          final heading = find.text(tr('EQ & Presets'));
          expect(
            tester.getCenter(target).dy,
            closeTo(tester.getCenter(heading).dy, 1),
          );
          expect(
            tester.getRect(target).left,
            greaterThan(tester.getRect(heading).right),
          );
          expect(tester.widget<SegmentedButton<int>>(target).selected, {
            ctrl.selectedOutput!,
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(body: DesktopEqWindow(controller: ctrl)),
            ),
          );
          await tester.pumpAndSettle();
          expectEqRows(tester);
        },
        variant: macOS,
      );
    }
  }

  testWidgets(
    'Round 10: device preset preview uses the shared listen gate and target',
    (tester) async {
      await show(tester);
      await nav(tester, 'eq');
      final outputName = outputsFor(ctrl.variant).first.name;
      expect(find.text('Auf $outputName anhören'), findsOneWidget);
      await tester.tap(key('desktop-device-preset-3'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites, isEmpty);
      expect(ctrl.loadedPresets, isEmpty);
      await tester.tap(key('eq-listen'));
      await tester.pumpAndSettle();
      expect(find.text('Anhören auf $outputName'), findsOneWidget);
      expect(ctrl.eqWrites, contains((Adi2Addr.line + 1, 4, -2)));
      expect(ctrl.loadedPresets, isEmpty);
      final count = ctrl.eqWrites.length;
      await tester.tap(key('desktop-device-preset-5'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.length, greaterThan(count));
      final selection = tester.widget<SegmentedButton<int>>(
        key('desktop-eq-target'),
      );
      final next = Adi2Addr.ph34;
      selection.onSelectionChanged!({next});
      await tester.pumpAndSettle();
      expect(ctrl.selectedOutput, next);
      expect(ctrl.eqWrites, contains((next + 1, 4, -2)));
      final nextName = outputsFor(ctrl.variant)
          .firstWhere((o) => o.address == next)
          .name;
      expect(find.text('Anhören auf $nextName'), findsOneWidget);
      await tester.tap(key('eq-listen'));
      await tester.pumpAndSettle();
      final stopped = ctrl.eqWrites.length;
      await tester.tap(key('desktop-device-preset-6'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites.length, stopped);
      expect(find.text('Auf $nextName anhören'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );

  testWidgets(
    'Round 10: personal preview transfers dual EQ and B/T only while listening',
    (tester) async {
      await tester.runAsync(
        () => EqLibrary.save([
          AppEqPreset(
            name: 'Dual Preview',
            dual: true,
            left: {4: -7, 20: 1, 21: 6, 22: 90},
            right: {4: -3},
          ),
          AppEqPreset(
            name: 'Stereo Preview',
            dual: false,
            left: {4: -8},
            right: {4: 9},
          ),
        ]),
      );
      await show(tester);
      await nav(tester, 'eq');
      await tester.tap(key('desktop-eq-tab-personal'));
      await settle(tester);
      await tester.tap(find.text('Dual Preview'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites, isEmpty);
      await tester.tap(key('eq-listen'));
      await tester.pumpAndSettle();
      final a = ctrl.selectedOutput!;
      expect(ctrl.writes, contains((a, OutIdx.dualEq, 1)));
      expect(ctrl.eqWrites, contains((a + 1, 4, -7)));
      expect(ctrl.eqWrites, contains((a + 2, 4, -3)));
      expect(ctrl.eqWrites, contains((a + 1, 20, 1)));
      expect(ctrl.eqWrites, contains((a + 1, 21, 6)));
      expect(ctrl.eqWrites, contains((a + 1, 22, 90)));
      ctrl.eqWrites.clear();
      await tester.tap(find.text('Stereo Preview'));
      await tester.pumpAndSettle();
      expect(ctrl.writes, contains((a, OutIdx.dualEq, 0)));
      expect(ctrl.eqWrites, contains((a + 1, 4, -8)));
      expect(ctrl.eqWrites.where((w) => w.$1 == a + 2), isEmpty);
      await tester.tap(key('eq-listen'));
      await tester.pumpAndSettle();
      ctrl.eqWrites.clear();
      await tester.tap(find.text('Dual Preview'));
      await tester.pumpAndSettle();
      expect(ctrl.eqWrites, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: macOS,
  );
}
