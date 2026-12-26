@TestOn('browser')
library;

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/app_settings_page.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/settings_catalog.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_typography.dart';

class _Host extends HostClient {
  _Host() {
    analyzerVersion = 2;
    analyzerAvailable = true;
  }
  final sent = <String>[];
  int connections = 0, disconnections = 0;
  @override
  bool get connected => true;
  @override
  Future<void> connect(HostCredentials value) async => connections++;
  @override
  void disconnect() => disconnections++;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) =>
      sent.add(type);
}

class _Device extends Adi2Controller {
  _Device(this.deviceVariant, _Host host)
    : values = offlineDefaults(deviceVariant),
      super(host: host) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
    values[Adi2Addr.device << 8 | 8] = 1;
    host.addListener(notifyListeners);
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  @override
  bool get viaHost => true;
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  String get deviceSerial => '56010042';
  @override
  int? value(int a, int i) => values[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) => value(a, i);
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
  void dispose() {
    host.removeListener(notifyListeners);
    super.dispose();
  }
}

void main() {
  Finder key(String value) => find.byKey(ValueKey(value));
  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    AppLang.instance.language = AppLanguage.de;
  });

  Future<(_Device, _Host)> show(
    WidgetTester tester,
    Size size, {
    Adi2Variant model = Adi2Variant.pro,
    bool analyzer = true,
    List<HostDevice> devices = const [],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final host = _Host()
      ..analyzerAvailable = analyzer
      ..devices = devices
      ..selectedDevice = devices.firstOrNull?.id;
    if (devices.isNotEmpty) {
      host.credentials = const HostCredentials(
        HostEndpoint(
          id: 'test-host',
          name: 'Test',
          address: '127.0.0.1',
          port: 47321,
        ),
        'test-client',
        'test-key',
      );
    }
    final c = _Device(model, host);
    final np = NowPlaying(hostOnly: true);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      c.dispose();
      np.dispose();
    });
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: AppLang.instance,
        builder: (context, _) => MaterialApp(
          theme: buildTheme(),
          builder: (context, child) => DesktopCompactScale(child: child!),
          home: HomePage(ctrl: c, np: np, updatesReady: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (c, host);
  }

  for (final size in [
    const Size(640, 560),
    const Size(1100, 700),
    const Size(1440, 900),
  ]) {
    for (final language in AppLanguage.values) {
      testWidgets(
        'Round 59 browser device menu $size/$language selects and persists',
        (tester) async {
          AppLang.instance.language = language;
          await AppSettings.instance.setBrowserInterface(
            BrowserInterface.desktop,
          );
          final (_, host) = await show(
            tester,
            size,
            devices: const [
              HostDevice(id: 'pro', label: 'ADI-2/4 Pro SE ...01'),
              HostDevice(id: 'dac', label: 'ADI-2 DAC ...02'),
            ],
          );
          expect(key('desktop-device-menu-button'), findsOneWidget);
          expect(find.byTooltip(tr('Gerät wechseln')), findsOneWidget);
          expectDesktopTextFits(tester, key('desktop-signal-info'));
          expect(tester.takeException(), isNull);
          await tester.tap(key('desktop-device-menu-button'));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<ListTile>(
                  find.widgetWithText(
                    ListTile,
                    'ADI-2/4 Pro SE ...01 · ${tr('Verbunden')}',
                  ),
                )
                .selected,
            isTrue,
          );
          await tester.tap(find.text('ADI-2 DAC ...02 · ${tr('Verbunden')}'));
          await tester.pumpAndSettle();
          expect(host.selectedDevice, 'dac');
          expect(
            (await SharedPreferences.getInstance()).getString(
              'host_device_choice_v1.test-host',
            ),
            'dac',
          );
          expect(find.text('ADI-2 DAC ...02'), findsOneWidget);
          expect(host.connections, 0);
          expect(host.disconnections, 0);
          expect(tester.takeException(), isNull);
          host.devices = host.devices.where((d) => d.id == 'dac').toList();
          host.notifyListeners();
          await tester.pumpAndSettle();
          expect(key('desktop-device-menu-button'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final size in [const Size(1000, 600), const Size(1440, 900)]) {
    for (final model in [Adi2Variant.pro, Adi2Variant.dac]) {
      for (final language in AppLanguage.values) {
        testWidgets('Round 53 browser $model/$language pages fit $size', (
          tester,
        ) async {
          final (c, host) = await show(tester, size, model: model);
          await AppLang.instance.set(language);
          await tester.pumpAndSettle();
          expect(key('desktop-shell'), findsOneWidget);
          expect(c.embeddedHost, isFalse);
          for (final page in [
            'overview',
            if (model.hasInput) 'inputs',
            'outputs',
            'eq',
            'analyzer',
            'device',
            'setups',
            'status',
          ]) {
            await tester.tap(key('desktop-nav-$page'));
            await tester.pumpAndSettle();
            expect(key('desktop-pair-client'), findsNothing);
            expect(key('desktop-window-eq'), findsNothing);
            expect(key('desktop-window-analyzer'), findsNothing);
            expect(find.text('56010042'), findsNothing);
            expect(tester.takeException(), isNull, reason: page);
            if (page == 'outputs') {
              final dim = c.valueOr(Adi2Addr.line, OutIdx.dim, 0);
              await tester.tap(
                find.descendant(
                  of: key('desktop-channel-${Adi2Addr.line}'),
                  matching: find.text(tr('Dim')),
                ),
              );
              await tester.pumpAndSettle();
              expect(c.writes.last, (
                Adi2Addr.line,
                OutIdx.dim,
                dim == 0 ? 1 : 0,
              ));
            }
          }
          expect(host.sent, contains('analyzer_start'));
          await tester.tap(key('desktop-settings'));
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: key('desktop-settings-popover'),
              matching: find.byWidgetPredicate((w) => w is DropdownButton),
            ),
            findsNothing,
          );
          for (final text in ['Autostart', 'Client koppeln…', 'Updates']) {
            expect(find.text(tr(text)), findsNothing);
          }
          await tester.tap(key('desktop-all-settings'));
          await tester.pumpAndSettle();
          expect(find.byType(DesktopSettingsDialog), findsOneWidget);
          expect(
            settingsForDesign(desktop: true),
            isNot(contains(AppSetting.autostart)),
          );
          expect(
            settingsForDesign(desktop: true),
            isNot(contains(AppSetting.host)),
          );
          expect(tester.takeException(), isNull);
          expect(host.connections, 0);
          expect(host.disconnections, 0);
        });
      }
    }
  }

  testWidgets(
    'Round 53 browser manual selection and resize preserve Home and host session',
    (tester) async {
      final (c, host) = await show(tester, const Size(1000, 600));
      final home = tester.state(find.byType(HomePage));
      final navigator = Navigator.of(tester.element(find.byType(HomePage)));
      Future<void> select(String label) async {
        await tester.tap(key('browser-interface-setting').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await select(tr('Handy'));
      expect(key('desktop-shell'), findsNothing);
      expect(key('host-badge-menu'), findsNothing);
      expect(usesDesktopPopups, isFalse);
      expect(tester.state(find.byType(HomePage)), same(home));
      showAppSettings(tester.element(find.byType(HomePage)), ctrl: c);
      await tester.pumpAndSettle();
      await select(tr('Desktop'));
      navigator.pop();
      await tester.pumpAndSettle();
      expect(key('desktop-shell'), findsOneWidget);
      tester.view.physicalSize = const Size(800, 500);
      await tester.pumpAndSettle();
      expect(key('desktop-shell'), findsOneWidget);
      await select(tr('Automatisch'));
      expect(key('desktop-shell'), findsNothing);
      tester.view.physicalSize = const Size(2000, 1200);
      tester.view.devicePixelRatio = 2;
      await tester.pumpAndSettle();
      expect(key('desktop-shell'), findsOneWidget);
      tester.view.physicalSize = const Size(2000, 1198);
      await tester.pumpAndSettle();
      expect(key('desktop-shell'), findsNothing);
      expect(tester.state(find.byType(HomePage)), same(home));
      expect(tester.widget<HomePage>(find.byType(HomePage)).ctrl, same(c));
      expect(c.isConnected, isTrue);
      expect(host.connections, 0);
      expect(host.disconnections, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Round 53 old host shows analyzer hint and keeps MIDI connected',
    (tester) async {
      final (c, host) = await show(
        tester,
        const Size(1000, 600),
        analyzer: false,
      );
      await tester.tap(key('desktop-nav-analyzer'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          tr(
            'Dieser Host unterstützt den Analyzer noch nicht. Host aktualisieren.',
          ),
        ),
        findsOneWidget,
      );
      expect(host.sent, isNot(contains('analyzer_start')));
      expect(c.isConnected, isTrue);
      final panel = tester.widget<AnalyzerPanel>(find.byType(AnalyzerPanel));
      expect(panel.controller!.status, AnalyzerStatus.usbUnavailable);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Round 53 browser consumes host frames and errors without native capture',
    (tester) async {
      final host = _Host()..analyzerVersion = 1;
      final analyzer = AnalyzerController(host: host);
      await analyzer.setActive(true);
      final frame = AnalyzerFrame(
        sampleRate: 48000,
        spectrum: List.filled(513, .001),
        bandLevels: List.filled(AnalyzerBandResolution.third.count, -30),
        peak: const [-12, -18],
        rms: const [-20, -26],
        clipped: const [false, false],
      );
      host.analyzerEvents.add({
        'type': 'analyzer_frame',
        ...encodeHostAnalyzerFrame(frame),
      });
      await tester.pump();
      expect(analyzer.viaHost, isTrue);
      expect(analyzer.status, AnalyzerStatus.running);
      expect(analyzer.frame!.peak, [-12, -18]);
      expect(analyzer.frame!.rms, [-20, -26]);
      host.analyzerEvents.add({
        'type': 'analyzer_error',
        'code': 'analyzer_no_input',
      });
      await tester.pump();
      expect(analyzer.status, AnalyzerStatus.usbUnavailable);
      expect(host.connected, isTrue);
      await analyzer.setActive(false);
      analyzer.dispose();
      await analyzer.setActive(false);
      host.dispose();
    },
  );
}
