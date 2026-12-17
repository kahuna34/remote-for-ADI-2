// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:adi2_host/autostart.dart';
import 'package:adi2_host/desktop_device_start_page.dart';
import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/desktop_pairing_card.dart';
import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_device_startup.dart';
import 'package:adi2_host/host_devices.dart';
import 'package:adi2_host/host_preferences.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_host/main.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

import 'analyzer_capture_fake.dart';
import 'hotplug_midi_fake.dart';

class _Autostart extends HostAutostart {
  _Autostart() : super(platform: 'test', executable: '', home: '');
  @override
  Future<bool> refreshEnabledPath() async => false;
  @override
  Future<bool> enabled() async => false;
}

// The legacy APIs now call nativeapi through FFI, not mock method channels.
// Keep the full HostApp/navigation in the test, but never touch native windows.
class _Tray extends Fake implements TrayManager {
  Menu? menu;
  final listeners = <TrayListener>[];
  @override
  void addListener(TrayListener listener) => listeners.add(listener);
  @override
  void removeListener(TrayListener listener) => listeners.remove(listener);
  @override
  Future<void> setIcon(
    String iconPath, {
    bool isTemplate = false,
    TrayIconPosition iconPosition = TrayIconPosition.left,
    int iconSize = 18,
  }) async {}
  @override
  Future<void> setToolTip(String toolTip) async {}
  @override
  Future<void> setContextMenu(Menu value) async => menu = value;

  void click(String key) {
    final item = menu!.items!.singleWhere((item) => item.key == key);
    for (final listener in listeners.toList()) {
      listener.onTrayMenuItemClick(item);
    }
  }
}

class _Window extends Fake implements WindowManager {
  final observers = <WindowListener>[];
  String? title;
  Size? size, minimumSize;
  bool visible = false;
  @override
  void addListener(WindowListener listener) => observers.add(listener);
  @override
  void removeListener(WindowListener listener) => observers.remove(listener);
  @override
  Future<void> setTitle(String value) async => title = value;
  @override
  Future<void> setMinimumSize(Size value) async => minimumSize = value;
  @override
  Future<void> setSize(Size value, {bool animate = false}) async =>
      size = value;
  @override
  Future<void> center({bool animate = false}) async {}
  @override
  Future<void> setSkipTaskbar(bool skip) async {}
  @override
  Future<bool> isMinimized() async => false;
  @override
  Future<void> show({bool inactive = false}) async => visible = true;
  @override
  Future<void> focus() async {}

  void emitClose() {
    for (final listener in observers.toList()) {
      listener.onWindowClose();
    }
  }
}

void main() {
  for (final count in [1, 2]) {
    testWidgets(
      'management before device choice: $count devices',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          '${Platform.operatingSystem}_host.host_update_check': false,
          '${Platform.operatingSystem}_host.autostart_default_applied': true,
        });
        await AppSettings.instance.load();
        final namespace = AppSettings.instance.devicePreferenceNamespace;
        addTearDown(
          () => AppSettings.instance.devicePreferenceNamespace = namespace,
        );
        tester.view.physicalSize = const Size(900, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final messenger = tester.binding.defaultBinaryMessenger;
        const activation = MethodChannel('adi2/host_window');
        messenger.setMockMethodCallHandler(activation, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(activation, null));
        final command = HotplugMidiCommand()
          ..ports = [
            for (var n = 1; n <= count; n++)
              MidiDevice(
                'device$n',
                'ADI-2 DAC (9900000$n)',
                MidiDeviceType.serial,
                false,
              ),
          ];
        final midi = DesktopMidi(
          command: command,
          platform: TargetPlatform.linux,
          enumerateAll: true,
        );
        final capture = FakeAnalyzerCapture();
        final server = HostServer(
          id: 'host',
          name: 'Test host',
          pairing: HostPairing(),
          midi: midi,
          persist: () async {},
          analyzer: HostAnalyzer(capture: capture),
        );
        final prefs = HostPreferences(
          await SharedPreferences.getInstance(),
          platform: Platform.operatingSystem,
        );
        final startup = HostDeviceStartup(prefs);
        final fleet = HostDevices(
          server: server,
          primary: midi,
          local: null,
          startup: startup,
          analyzerFactory: (_) => HostAnalyzer(capture: capture),
        );
        final tray = _Tray();
        final window = _Window();
        // Stop futures created in the widget test while its fake async zone
        // still drains microtasks; addTearDown runs after that zone finishes.
        try {
          await fleet.refresh();
          await tester.pumpWidget(
            HostApp(
              server: server,
              fleet: fleet,
              midi: midi,
              autostart: _Autostart(),
              tray: tray,
              window: window,
              lanAddresses: () async => [InternetAddress('192.168.1.23')],
              broadcast: BonsoirBroadcast(
                service: BonsoirService(
                  name: 'Test host',
                  type: '_adi2._tcp',
                  port: 47321,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (count == 2) {
            tray.click('surface');
            await tester.pumpAndSettle();
            expect(find.byType(DesktopDeviceStartPage), findsOneWidget);
            expect(startup.selectedDevice, isNull);
          }
          for (final menu in ['pair', 'devices']) {
            tray.click(menu);
            await tester.pumpAndSettle();
            final card = tester.widget<DesktopPairingCard>(
              find.byType(DesktopPairingCard),
            );
            expect(card.showCode, menu == 'pair');
            expect(window.visible, isTrue);
            expect(
              window.title,
              tr(menu == 'pair' ? 'Client koppeln…' : 'Gekoppelte Geräte…'),
            );
            expect(find.byType(DesktopDeviceStartPage), findsNothing);
            expect(server.pairing.code, isNotNull);
            if (count == 2) {
              expect(window.minimumSize, const Size(640, 560));
              expect(window.size, const Size(900, 800));
              if (menu == 'pair') {
                await tester.tap(
                  find.byKey(const ValueKey('desktop-pairing-close')),
                );
              } else {
                window.emitClose();
              }
              await tester.pumpAndSettle();
              expect(find.byType(DesktopDeviceStartPage), findsOneWidget);
              expect(window.title, tr('Gerät wählen'));
              expect(startup.selectedDevice, isNull);
              expect(command.openedIds, isEmpty);
              expect(command.sent, isEmpty);
            }
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          fleet.dispose();
          await server.stop();
          await capture.input.close();
          await command.disposeFake();
        }
        expect(tray.listeners, isEmpty);
        expect(window.observers, isEmpty);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      timeout: const Timeout(Duration(seconds: 30)),
    );
  }
}
