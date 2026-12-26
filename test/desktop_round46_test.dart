import 'dart:io';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/desktop/desktop_windows.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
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
import 'support/desktop_typography.dart';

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
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
    values[Adi2Addr.device << 8 | 8] = 1;
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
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

  final demoStarts = <(Adi2Variant, String?)>[];
  @override
  Future<void> startOffline(Adi2Variant v, {String? label}) async =>
      demoStarts.add((v, label));
}

class _Windows extends DesktopWindows {
  final opened = <AuxiliaryWindow>{};
  @override
  bool isOpen(AuxiliaryWindow kind) => opened.contains(kind);
  @override
  Future<void> open(AuxiliaryWindow kind) async {
    opened.add(kind);
    notifyListeners();
  }

  @override
  Future<void> close(AuxiliaryWindow kind) async {
    opened.remove(kind);
    notifyListeners();
  }
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  Finder key(String name) => find.byKey(ValueKey(name));
  late Directory directory;

  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round_46_');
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

  void expectGrid(WidgetTester tester, _Controller c, Size size) {
    final options = tester.getRect(
      key('desktop-options-panel-${c.selectedOutput}'),
    );
    final player = tester.getRect(key('desktop-outputs-player'));
    final auxiliary = tester.getRect(key('desktop-auxiliary-windows'));
    final eq = tester.getRect(key('desktop-window-eq'));
    final analyzer = tester.getRect(key('desktop-window-analyzer'));
    final row = eq.expandToInclude(analyzer);
    final channels = [
      for (final output in outputsFor(c.variant))
        tester.getRect(key('desktop-channel-${output.address}')),
    ];
    for (final rect in [player, auxiliary, row]) {
      expect(rect.left, closeTo(options.left, .5));
      expect(rect.right, closeTo(options.right, .5));
    }
    expect(eq.top, closeTo(analyzer.top, .5));
    expect(eq.bottom, closeTo(analyzer.bottom, .5));
    expect(options.top, closeTo(channels.first.top, .5));
    expect(player.top, greaterThanOrEqualTo(options.bottom));
    expect(auxiliary.top, greaterThanOrEqualTo(player.bottom));
    for (final channel in channels) {
      expect(row.bottom, closeTo(channel.bottom, .5));
    }
    // Measure in screen pixels: the shell scales the logical 12 px gutter.
    final scale = tester
        .renderObject<RenderBox>(key('desktop-output-strips'))
        .getTransformTo(null)
        .entry(0, 0)
        .abs();
    expect(options.left - channels.last.right, closeTo(12 * scale, .5));
    for (var i = 1; i < channels.length; i++) {
      expect(
        channels[i].left - channels[i - 1].right,
        closeTo(options.left - channels.last.right, .5),
      );
    }
    for (final rect in [options, player, auxiliary, ...channels]) {
      expect(rect.width, greaterThan(0));
      expect(rect.height, greaterThan(0));
      expect(rect.left, greaterThanOrEqualTo(-.5));
      expect(rect.top, greaterThanOrEqualTo(-.5));
      expect(rect.right, lessThanOrEqualTo(size.width + .5));
      expect(rect.bottom, lessThanOrEqualTo(size.height + .5));
    }
    final scrolls = find.descendant(
      of: key('desktop-outputs-page'),
      matching: find.byType(Scrollable),
    );
    expect(scrolls, findsWidgets);
    for (final scroll in scrolls.evaluate()) {
      expect(
        tester
            .state<ScrollableState>(find.byWidget(scroll.widget))
            .position
            .maxScrollExtent,
        closeTo(0, .5),
      );
    }
    expect(tester.takeException(), isNull);
  }

  for (final variant in Adi2Variant.values) {
    for (final size in [
      const Size(640, 560),
      const Size(1100, 700),
      const Size(1440, 900),
      const Size(2560, 1440),
    ]) {
      testWidgets(
        'Round 46 ${variant.name}: Outputs sidebar shares grid edges at $size',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          final c = _Controller(variant);
          final np = NowPlaying(hostOnly: true);
          final windows = _Windows();
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox());
            await tester.pump();
            c.dispose();
            np.dispose();
            windows.dispose();
          });
          await tester.pumpWidget(
            DesktopWindowScope(
              windows: windows,
              child: MaterialApp(
                theme: buildTheme(),
                builder: (context, child) =>
                    DesktopCompactScale(preferDesktop: true, child: child!),
                home: Scaffold(
                  body: HomePage(ctrl: c, np: np, updatesReady: false),
                ),
              ),
            ),
          );
          await pumpDesktopIo(tester);
          await tester.tap(key('desktop-nav-outputs'));
          await pumpDesktopIo(tester);
          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            // Cover the empty player and the extra artist line as well.
            np.info = language == AppLanguage.de
                ? null
                : const NowPlayingInfo(
                    title: 'A long player title that must stay inside the card',
                    artist: 'A long artist name for the desktop player',
                  );
            np.notifyListeners();
            for (final dual in variant.isDac ? [true] : [false, true]) {
              c.values[Adi2Addr.device << 8 | 8] = dual ? 1 : 0;
              c.notifyListeners();
              await tester.pumpAndSettle();
              for (final output in outputsFor(variant)) {
                if (!variant.isDac &&
                    !dual &&
                    output.address == Adi2Addr.ph12) {
                  continue;
                }
                await tester.tap(key('desktop-channel-${output.address}'));
                await tester.pumpAndSettle();
                expectGrid(tester, c, size);
              }
            }
            // The open/close labels must preserve the same bounds and actions.
            for (final kind in [AuxiliaryWindow.eq, AuxiliaryWindow.analyzer]) {
              await tester.tap(key('desktop-window-${kind.name}'));
              await tester.pumpAndSettle();
              expect(windows.isOpen(kind), isTrue);
              expectGrid(tester, c, size);
              await tester.tap(key('desktop-window-${kind.name}'));
              await tester.pumpAndSettle();
              expect(windows.isOpen(kind), isFalse);
              expectGrid(tester, c, size);
            }
          }
        },
        variant: desktop,
      );
    }
  }

  testWidgets('Demo button starts a demo while a device is connected', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 700);
    addTearDown(tester.view.reset);
    final c = _Controller(Adi2Variant.dac);
    final np = NowPlaying(hostOnly: true);
    final windows = _Windows();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      np.dispose();
      windows.dispose();
    });
    await tester.pumpWidget(
      DesktopWindowScope(
        windows: windows,
        child: MaterialApp(
          theme: buildTheme(),
          builder: (context, child) =>
              DesktopCompactScale(preferDesktop: true, child: child!),
          home: Scaffold(
            body: HomePage(ctrl: c, np: np, updatesReady: false),
          ),
        ),
      ),
    );
    await pumpDesktopIo(tester);
    expect(find.text('• HOST'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('desktop-demo-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('desktop-demo-ADI-2/4 Pro SE')));
    await tester.pumpAndSettle();
    expect(c.demoStarts, [(Adi2Variant.pro4se, 'ADI-2/4 Pro SE')]);
    expect(tester.takeException(), isNull);
  }, variant: desktop);
}
