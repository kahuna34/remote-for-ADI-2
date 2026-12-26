// ignore_for_file: deprecated_member_use
import 'package:adi2_host/host_tray.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tray_manager/legacy.dart';

class _Listener with TrayListener {
  final keys = <String?>[];
  int left = 0, right = 0;
  @override
  void onTrayMenuItemClick(MenuItem item) => keys.add(item.key);
  @override
  void onTrayIconMouseDown() => left++;
  @override
  void onTrayIconRightMouseDown() => right++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();

  Future<void> native(String method, [Object? arguments]) async {
    await messenger.handlePlatformMessage(
      HostTray.channel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
  }

  test(
    'macOS dispatches stable keys after the displayed menu is replaced',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(HostTray.channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(HostTray.channel, null),
      );
      final tray = HostTray(macOS: true);
      final listener = _Listener();
      tray.addListener(listener);
      addTearDown(() => tray.removeListener(listener));
      await tray.setContextMenu(Menu(items: [MenuItem(key: 'pair')]));
      await tray.setContextMenu(Menu(items: [MenuItem(key: 'devices')]));
      // The old action must survive even when absent from the latest snapshot.
      await native('menu', 'pair');
      await native('menu', 'devices');
      await native('menu', 'midi:device2');
      expect(listener.keys, ['pair', 'devices', 'midi:device2']);
      await native('leftClick');
      await native('rightClick');
      expect(listener.left, 1);
      expect(listener.right, 1);
      await tray.popUpContextMenu();
      await tray.destroy();
      expect(calls.map((call) => call.method), [
        'menu',
        'menu',
        'popup',
        'destroy',
      ]);
      // Menu updates never create another icon; only the main startup sets it.
      expect(calls.where((call) => call.method == 'icon'), isEmpty);
    },
  );

  testWidgets(
    'Linux skips equal menus and keeps replaced ones alive for late queries',
    (tester) async {
      final shown = <String?>[];
      final freed = <String?>[];
      late void Function(MenuItem) click;
      final tray = HostTray(
        legacy: trayManager,
        linuxMenu: (menu, onClick) {
          final key = menu.items!.single.key;
          shown.add(key);
          click = onClick;
          return () => freed.add(key);
        },
      );
      final listener = _Listener();
      tray.addListener(listener);
      Menu menu(String key, {bool? checked}) => Menu(
        items: [MenuItem(key: key, label: key, checked: checked)],
      );
      await tray.setContextMenu(menu('a'));
      await tray.setContextMenu(menu('a'));
      expect(shown, ['a']);
      await tray.setContextMenu(menu('b'));
      expect(shown, ['a', 'b']);
      await tester.pump(const Duration(seconds: 59));
      expect(freed, isEmpty);
      await tester.pump(const Duration(seconds: 2));
      expect(freed, ['a']);
      await tray.setContextMenu(menu('b', checked: true));
      expect(shown, ['a', 'b', 'b']);
      click(MenuItem(key: 'b'));
      expect(listener.keys, ['b']);
      tray.removeListener(listener);
      await tester.pump(const Duration(seconds: 61));
    },
  );
}
