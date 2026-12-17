import 'dart:io';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/home_page.dart';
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
    status = Adi2Status(
      List.filled(13, 0)
        ..[1] = 65
        ..[9] = 4,
    );
    values[Adi2Addr.device << 8 | 8] = 1;
    values[Adi2Addr.device << 8 | DevIdx.srcMode] = 0;
    values[Adi2Addr.line << 8 | OutIdx.source] = 1;
  }
  final values = offlineDefaults(Adi2Variant.pro4se);
  @override
  bool get viaHost => true;
  @override
  bool get embeddedHost => true;
  @override
  bool get usesLocalHost => true;
  @override
  Adi2Variant get variant => Adi2Variant.pro4se;
  @override
  int? value(int a, int i) => values[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) => value(a, i);
  @override
  int valueOr(int a, int i, int fallback) => value(a, i) ?? fallback;
  @override
  int? eqValue(int a, int i) => value(a, i);
}

void main() {
  const devices = [
    DesktopHostDevice(id: 'pro', label: 'ADI-2/4 Pro SE ...01'),
    DesktopHostDevice(id: 'dac', label: 'ADI-2 DAC ...02'),
  ];
  Finder key(String value) => find.byKey(ValueKey(value));
  Rect bounds(WidgetTester tester, Finder finder) {
    final box = tester.renderObject<RenderBox>(finder);
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  late Directory directory;
  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(true);
    await AppSettings.instance.setAutoFullscreenEq(false);
    directory = await Directory.systemTemp.createTemp('desktop_round59_');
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
    AppLang.instance.language = AppLanguage.de;
  });

  for (final size in [
    const Size(640, 560),
    const Size(1100, 700),
    const Size(1440, 900),
  ]) {
    for (final language in AppLanguage.values) {
      for (final count in [1, 2]) {
        testWidgets(
          'Round 59 host header $size/$language with $count devices',
          (tester) async {
            AppLang.instance.language = language;
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = size;
            addTearDown(tester.view.reset);
            final c = _Device();
            final np = NowPlaying(hostOnly: true);
            addTearDown(() async {
              await tester.pumpWidget(const SizedBox());
              await tester.pump(const Duration(seconds: 1));
              c.dispose();
              np.dispose();
            });
            final opened = <String>[];
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                builder: (context, child) =>
                    DesktopCompactScale(preferDesktop: true, child: child!),
                home: DesktopHostActions(
                  clientCount: 2,
                  onPair: () {},
                  devices: devices.take(count).toList(),
                  selectedDevice: 'pro',
                  onSelectDevice: (id) async {
                    opened.add(id);
                  },
                  child: HomePage(ctrl: c, np: np, updatesReady: false),
                ),
              ),
            );
            await pumpDesktopIo(tester);
            expect(key('desktop-shell'), findsOneWidget);
            final button = key('desktop-device-menu-button');
            expect(button, count == 1 ? findsNothing : findsOneWidget);
            final signal = key('desktop-signal-info');
            expect(signal, findsOneWidget);
            expectDesktopTextFits(tester, signal);
            final headerRect = bounds(tester, key('desktop-header'));
            Rect? previous;
            for (final field in [
              signal,
              key('desktop-src-status'),
              key('desktop-digital-lock-warning'),
              key('desktop-usb-clock-warning'),
            ]) {
              expect(field, findsOneWidget);
              expectDesktopTextFits(tester, field);
              final rect = bounds(tester, field);
              expect(headerRect.inflate(.01).contains(rect.topLeft), isTrue);
              expect(
                headerRect.inflate(.01).contains(rect.bottomRight),
                isTrue,
              );
              if (previous != null) {
                expect(rect.top, greaterThanOrEqualTo(previous.bottom - .01));
              }
              previous = rect;
            }
            // Round 62 removes the connected-host row and its reserved height.
            expect(key('desktop-connection-status'), findsNothing);
            expect(key('desktop-connection-status-dot'), findsNothing);
            expect(find.text(tr('Verbunden über Host')), findsNothing);
            expect(tester.takeException(), isNull);
            if (count == 1) return;
            final buttonRect = bounds(tester, button);
            final signalRect = bounds(tester, signal);
            expect(buttonRect.right, lessThan(signalRect.left));
            expect(buttonRect.left, greaterThanOrEqualTo(0));
            expect(signalRect.right, lessThanOrEqualTo(size.width));
            expectDesktopTextFits(
              tester,
              find.descendant(
                of: button,
                matching: find.text(devices.first.label),
              ),
            );
            await tester.tap(button);
            await tester.pumpAndSettle();
            expect(
              bounds(tester, key('desktop-popup')).top,
              greaterThan(buttonRect.bottom),
            );
            expect(
              tester
                  .widget<ListTile>(
                    find.widgetWithText(
                      ListTile,
                      '${devices.first.label} · ${tr('Verbunden')}',
                    ),
                  )
                  .selected,
              isTrue,
            );
            await tester.tap(
              find.text('${devices.last.label} · ${tr('Verbunden')}'),
            );
            await tester.pumpAndSettle();
            expect(opened, ['dac']);
            // This harness records the switch callback; the route owner is tested separately.
            expect(
              find.descendant(
                of: button,
                matching: find.text(devices.first.label),
              ),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
          },
          variant: TargetPlatformVariant.only(TargetPlatform.macOS),
        );
      }
    }
  }
}
