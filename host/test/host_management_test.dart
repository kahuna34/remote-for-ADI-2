// ignore_for_file: deprecated_member_use
import 'dart:io';
import 'dart:async';

import 'package:adi2_host/autostart.dart';
import 'package:adi2_host/desktop_device_start_page.dart';
import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/desktop_pairing_card.dart';
import 'package:adi2_host/auxiliary_windows.dart';
import 'package:adi2_host/host_log.dart';
import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_device_startup.dart';
import 'package:adi2_host/host_devices.dart';
import 'package:adi2_host/host_preferences.dart';
import 'package:adi2_host/host_server.dart';
import 'package:adi2_host/main.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_windows.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/main.dart' show Adi2RemoteApp;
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
  bool stalled = false;
  final pendingMenu = Completer<void>();
  int icons = 0;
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
  }) async {
    icons++;
  }

  @override
  Future<void> setToolTip(String toolTip) async {}
  @override
  Future<void> setContextMenu(Menu value) async {
    menu = value;
    if (stalled) await pendingMenu.future;
  }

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
  bool minimized = false;
  bool failShow = false;
  int shows = 0, focuses = 0, restores = 0;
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
  Future<bool> isMinimized() async => minimized;
  @override
  Future<void> restore() async {
    minimized = false;
    restores++;
  }

  @override
  Future<void> hide() async => visible = false;
  @override
  Future<void> show({bool inactive = false}) async {
    if (failShow) throw StateError('Test window failure');
    visible = true;
    shows++;
  }

  @override
  Future<void> focus() async {
    focuses++;
  }

  void emitClose() {
    for (final listener in observers.toList()) {
      listener.onWindowClose();
    }
  }
}

class _DeviceWindows extends DesktopAuxiliaryWindows {
  bool opened = false;
  final ready = Completer<void>();
  @override
  Future<void> open(AuxiliaryWindow kind) async {
    opened = true;
    await ready.future;
  }

  @override
  bool isOpen(AuxiliaryWindow kind) => opened;
}

void main() {
  for (final count in [1, 2]) {
    testWidgets(
      'tray management before and after choice: $count devices',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'update_check': false,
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
        final activations = <String>[];
        messenger.setMockMethodCallHandler(activation, (call) async {
          activations.add(call.method);
          return null;
        });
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
        final child = _DeviceWindows();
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
              deviceWindows: (_, _) => child,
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
            expect(
              find.byKey(const ValueKey('desktop-pairing-card')),
              findsOneWidget,
            );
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
          // A real, retained device MaterialApp must not cover management or
          // reuse its Navigator when the tray changes the root Stack.
          if (count == 1) {
            tray.click('surface');
          } else {
            for (final listener in tray.listeners.toList()) {
              listener.onTrayMenuItemClick(
                MenuItem(key: 'midi:${fleet.primaryId}'),
              );
            }
          }
          await tester.pumpAndSettle();
          expect(find.byType(Adi2RemoteApp), findsOneWidget);
          if (count == 2) {
            // Choose the non-primary device: its window lives in a child.
            final id = fleet.devices.keys.firstWhere(
              (id) => id != fleet.primaryId,
            );
            for (final listener in tray.listeners.toList()) {
              listener.onTrayMenuItemClick(MenuItem(key: 'midi:$id'));
            }
            await tester.pump();
            expect(child.opened, isTrue);
            tray.click('pair');
            await tester.pumpAndSettle();
            child.ready.complete();
            await tester.pumpAndSettle();
            // Finishing an older child launch must not hide newer management.
            expect(window.visible, isTrue);
            expect(
              find.byKey(const ValueKey('desktop-pairing-card')),
              findsOneWidget,
            );
            expect(startup.selectedDevice, id);
          }
          // Repeat each action while visible, hidden, and minimized. The
          // child stays open and the chooser has already been completed above.
          for (final state in ['visible', 'hidden', 'minimized']) {
            for (final key in ['pair', 'devices']) {
              window.visible = state != 'hidden';
              window.minimized = state == 'minimized';
              final shows = window.shows, focuses = window.focuses;
              final restores = window.restores;
              final presents = activations.where((c) => c == 'present').length;
              tray.click(key);
              await tester.pumpAndSettle();
              expect(window.visible, isTrue);
              expect(window.shows, shows + 1);
              expect(window.focuses, focuses + 1);
              expect(
                window.restores,
                restores + (state == 'minimized' ? 1 : 0),
              );
              if (Platform.isMacOS) {
                expect(
                  activations.where((c) => c == 'present').length,
                  presents + 1,
                );
              }
              expect(
                find.byKey(const ValueKey('desktop-pairing-card')),
                findsOneWidget,
              );
              expect(
                find.byType(Adi2RemoteApp, skipOffstage: false),
                findsOneWidget,
              );
              expect(
                tester
                    .widget<DesktopPairingCard>(find.byType(DesktopPairingCard))
                    .showCode,
                key == 'pair',
              );
            }
          }
          // A stuck menu refresh cannot block a pairing action.
          tray.stalled = true;
          tray.click('pair');
          await tester.pump();
          tray.click('devices');
          await tester.pump();
          expect(window.visible, isTrue);
          expect(
            tester
                .widget<DesktopPairingCard>(find.byType(DesktopPairingCard))
                .showCode,
            isFalse,
          );
          tray.stalled = false;
          tray.pendingMenu.complete();
          await tester.pumpAndSettle();
          window.failShow = true;
          tray.click('pair');
          await tester.pumpAndSettle();
          final log = HostLog.file!.readAsStringSync();
          expect(log, contains(trf('Menü: {key}', {'key': 'pair'})));
          expect(log, contains(trf('Menü: {key}', {'key': 'devices'})));
          expect(log, contains(tr('Kopplungsfenster: geöffnet')));
          expect(
            log,
            contains(
              trf('Kopplungsfenster: fehlgeschlagen ({grund})', {
                'grund': 'show: StateError',
              }),
            ),
          );
          expect(tray.icons, 1);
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
