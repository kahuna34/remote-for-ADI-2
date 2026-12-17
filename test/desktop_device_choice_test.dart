import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/ui/desktop/desktop_device_choice.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_typography.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  String? choice;
  @override
  void selectDevice(String id) => choice = id;
}

void main() {
  const devices = [
    DesktopHostDevice(id: 'a', label: 'ADI-2 DAC …01'),
    DesktopHostDevice(id: 'b', label: 'ADI-2/4 Pro SE …02'),
  ];
  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(true);
    AppLang.instance.language = AppLanguage.de;
  });
  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets(
      '$platform: device chooser selects a shortened label and preserves single-device UI',
      (tester) async {
        String? selected;
        Future<void> show({
          int count = 2,
          bool local = true,
          bool changing = false,
        }) => tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: DesktopHostActions(
              clientCount: 0,
              onPair: () {},
              devices: devices.take(count).toList(),
              selectedDevice: 'a',
              deviceChanging: changing,
              onSelectDevice: (id) async {
                selected = id;
              },
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 200,
                    child: DesktopDeviceChoice(
                      local: local,
                      child: const Text('ADI-2 DAC'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await show(count: 1);
        expect(
          find.byKey(const ValueKey('desktop-device-menu-button')),
          findsNothing,
        );
        expect(find.text('ADI-2 DAC'), findsOneWidget);
        expect(find.byIcon(Icons.arrow_drop_down), findsNothing);
        await show(local: false);
        expect(find.byIcon(Icons.arrow_drop_down), findsNothing);
        await show();
        expect(find.text('ADI-2 DAC …01'), findsOneWidget);
        expect(find.byTooltip(tr('Gerät wechseln')), findsOneWidget);
        expect(find.byIcon(Icons.usb), findsOneWidget);
        final button = tester.widget<OutlinedButton>(
          find.byKey(const ValueKey('desktop-device-menu-button')),
        );
        expect(button.style!.side!.resolve({}), isNot(BorderSide.none));
        expect(button.style!.backgroundColor!.resolve({}), Palette.surf2);
        expect(
          button.style!.overlayColor!.resolve({WidgetState.hovered}),
          isNotNull,
        );
        await tester.tap(find.byType(DesktopDeviceChoice));
        await tester.pumpAndSettle();
        expect(find.text(tr('Gerät auswählen')), findsOneWidget);
        final current = tester.widget<ListTile>(
          find.widgetWithText(ListTile, 'ADI-2 DAC …01 · ${tr('Verbunden')}'),
        );
        expect(current.selected, isTrue);
        expect(find.byIcon(Icons.check), findsOneWidget);
        await tester.tap(find.text('ADI-2/4 Pro SE …02 · ${tr('Verbunden')}'));
        await tester.pumpAndSettle();
        expect(selected, 'b');
        // Selecting this window again must also present/focus it.
        await tester.tap(find.byType(DesktopDeviceChoice));
        await tester.pumpAndSettle();
        await tester.tap(find.text('ADI-2 DAC …01 · ${tr('Verbunden')}'));
        await tester.pumpAndSettle();
        expect(selected, 'a');
        await show(changing: true);
        await tester.tap(find.byType(DesktopDeviceChoice));
        await tester.pumpAndSettle();
        expect(find.text(tr('Gerät auswählen')), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets(
    'remote desktop menu switches through HostClient and marks current',
    (tester) async {
      final host = _Host()
        ..selectedDevice = 'a'
        ..devices = const [
          HostDevice(id: 'a', label: 'ADI-2 Pro ...01'),
          HostDevice(id: 'b', label: 'ADI-2 DAC ...02'),
          HostDevice(id: 'c', label: 'ADI-2/4 Pro SE ...03', connected: false),
        ];
      addTearDown(host.dispose);
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 230,
                child: DesktopDeviceChoice(
                  local: false,
                  host: host,
                  child: const Text('ADI-2'),
                ),
              ),
            ),
          ),
        ),
      );
      await show();
      await tester.tap(find.byType(DesktopDeviceChoice));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(
                ListTile,
                'ADI-2 Pro ...01 · ${tr('Verbunden')}',
              ),
            )
            .selected,
        isTrue,
      );
      final detached = find.widgetWithText(
        ListTile,
        'ADI-2/4 Pro SE ...03 · ${tr('Getrennt')}',
      );
      expect(tester.widget<ListTile>(detached).enabled, isFalse);
      await tester.tap(detached);
      await tester.pumpAndSettle();
      expect(host.choice, isNull);
      await tester.tap(find.text('ADI-2 DAC ...02 · ${tr('Verbunden')}'));
      await tester.pumpAndSettle();
      expect(host.choice, 'b');
      host.devices = host.devices.take(1).toList();
      await show();
      expect(
        find.byKey(const ValueKey('desktop-device-menu-button')),
        findsNothing,
      );
      expect(find.text('ADI-2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'local new-window submenu calls only the additional-window action',
    (tester) async {
      final switched = <String>[], opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: DesktopHostActions(
            clientCount: 0,
            onPair: null,
            devices: devices,
            selectedDevice: 'a',
            onSelectDevice: (id) async => switched.add(id),
            onOpenDeviceWindow: (id) async => opened.add(id),
            child: const Scaffold(
              body: Center(
                child: SizedBox(
                  width: 230,
                  child: DesktopDeviceChoice(local: true, child: Text('ADI-2')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(DesktopDeviceChoice));
      await tester.pumpAndSettle();
      final submenu = find.byKey(const ValueKey('desktop-open-device-window'));
      expect(submenu, findsOneWidget);
      expect(find.byType(Divider), findsWidgets);
      await tester.tap(submenu);
      await tester.pumpAndSettle();
      expect(find.text(tr('In neuem Fenster öffnen…')), findsOneWidget);
      await tester.tap(find.text('ADI-2/4 Pro SE …02 · ${tr('Verbunden')}'));
      await tester.pumpAndSettle();
      expect(opened, ['b']);
      expect(switched, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('local detached device is marked current but disabled', (
    tester,
  ) async {
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: DesktopHostActions(
          clientCount: 0,
          onPair: null,
          devices: const [
            DesktopHostDevice(id: 'a', label: 'ADI-2 Pro ...01'),
            DesktopHostDevice(
              id: 'b',
              label: 'ADI-2 DAC ...02',
              connected: false,
            ),
          ],
          selectedDevice: 'b',
          onSelectDevice: (id) async {
            opened = id;
          },
          child: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 230,
                child: DesktopDeviceChoice(local: true, child: Text('ADI-2')),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(DesktopDeviceChoice));
    await tester.pumpAndSettle();
    final item = find.widgetWithText(
      ListTile,
      'ADI-2 DAC ...02 · ${tr('Getrennt')}',
    );
    expect(tester.widget<ListTile>(item).selected, isTrue);
    expect(tester.widget<ListTile>(item).enabled, isFalse);
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(opened, isNull);
    expect(tester.takeException(), isNull);
  });
}
