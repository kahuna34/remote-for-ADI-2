// ignore_for_file: deprecated_member_use
import 'package:adi2_host/host_device_startup.dart';
import 'package:adi2_host/host_menu.dart';
import 'package:adi2_host/host_preferences.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = 'a' * 64, b = 'b' * 64, missing = 'c' * 64;
  late HostPreferences preferences;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = HostPreferences(
      await SharedPreferences.getInstance(),
      platform: 'macos',
    );
  });

  test(
    'hidden discovery opens nothing; surface waits for an explicit choice',
    () async {
      final startup = HostDeviceStartup(preferences);
      final opened = <String>[];
      var choosers = 0, defaults = 0;
      Future<void> open() => startup.openSurface(
        openDevice: (id) async => opened.add(id),
        showChooser: () async => choosers++,
        showDefault: () async => defaults++,
      );
      for (final devices in [
        [a, b],
        [b, a],
        [a, b],
      ]) {
        startup.updateDevices(devices);
        expect(startup.needsChoice, isTrue);
        expect(startup.selectedDevice, isNull);
      }
      expect(opened, isEmpty);
      expect(choosers, 0); // Autostart has not requested a surface.
      await open();
      expect(choosers, 1);
      expect(opened, isEmpty);
      await startup.choose(b);
      await open();
      expect(opened, [b]);
      expect(defaults, 0);
      expect(preferences.getString(HostDeviceStartup.deviceKey), isNull);
      final restart = HostDeviceStartup(preferences)..updateDevices([b, a]);
      expect(restart.needsChoice, isTrue);
    },
  );

  test(
    'remember restores only the chosen attached device; menu can turn it off',
    () async {
      final startup = HostDeviceStartup(preferences)..updateDevices([a, b]);
      expect(startup.remember, isFalse);
      await startup.setRemember(true);
      await startup.choose(b);
      final restart = HostDeviceStartup(preferences)..updateDevices([a, b]);
      expect(restart.needsChoice, isFalse);
      final opened = <String>[];
      await restart.openSurface(
        openDevice: (id) async => opened.add(id),
        showChooser: () async => fail('Unexpected chooser'),
        showDefault: () async => fail('Unexpected default surface'),
      );
      expect(opened, [b]);
      final absent = HostDeviceStartup(preferences)
        ..updateDevices([a, missing]);
      expect(absent.needsChoice, isTrue);
      expect(absent.selectedDevice, isNull);
      // The same setter is used by the menu outside the chooser.
      await restart.setRemember(false);
      expect(preferences.getString(HostDeviceStartup.deviceKey), isNull);
      final disabled = HostDeviceStartup(preferences)..updateDevices([a, b]);
      expect(disabled.remember, isFalse);
      expect(disabled.needsChoice, isTrue);
    },
  );

  test(
    'enabling remember outside the chooser saves the current window',
    () async {
      final startup = HostDeviceStartup(preferences)..updateDevices([a, b]);
      await startup.choose(a);
      await startup.setRemember(true);
      final restart = HostDeviceStartup(preferences)..updateDevices([b, a]);
      expect(restart.selectedDevice, a);
    },
  );

  test(
    'one device bypasses chooser and no device keeps the default surface',
    () async {
      for (final devices in [
        <String>[],
        [a],
      ]) {
        final startup = HostDeviceStartup(preferences)..updateDevices(devices);
        var defaults = 0;
        final opened = <String>[];
        await startup.openSurface(
          openDevice: (id) async => opened.add(id),
          showChooser: () async => fail('Unexpected chooser'),
          showDefault: () async => defaults++,
        );
        expect(startup.needsChoice, isFalse);
        expect(opened, devices);
        expect(defaults, devices.isEmpty ? 1 : 0);
      }
    },
  );

  test(
    'host menu exposes remembering in both languages, even with one device',
    () {
      final previous = AppLang.instance.language;
      addTearDown(() => AppLang.instance.language = previous);
      for (final language in AppLanguage.values) {
        AppLang.instance.language = language;
        for (final enabled in [false, true]) {
          final items = buildHostMenu(
            hasInterface: true,
            rememberStartupDevice: enabled,
            version: 'test',
            windows: false,
            autostart: false,
            updatesEnabled: false,
          );
          final item = items.singleWhere(
            (i) => i.key == 'remember-startup-device',
          );
          expect(item.type, 'checkbox');
          expect(item.checked, enabled);
          expect(item.label, tr('Gerätewahl beim Start merken'));
          expect(
            tr('Auswahl merken'),
            language == AppLanguage.de
                ? 'Auswahl merken'
                : 'Remember selection',
          );
        }
      }
    },
  );
}
