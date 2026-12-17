import 'package:adi2_remote/app_settings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.load();
  });

  test('Round 53 automatic requires both logical window dimensions', () {
    expect(settings.browserInterface, BrowserInterface.automatic);
    for (final (size, desktop) in [
      (const Size(999, 600), false),
      (const Size(1000, 599), false),
      (const Size(999.99, 900), false),
      (const Size(1440, 599.99), false),
      (const Size(1000, 600), true),
      (const Size(1440, 900), true),
      (const Size(600, 1000), false),
    ]) {
      expect(settings.browserUsesDesktop(size), desktop, reason: '$size');
    }
  });

  test(
    'Round 53 manual choice overrides size and survives settings reload',
    () async {
      for (final choice in BrowserInterface.values) {
        await settings.setBrowserInterface(choice);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('browser_interface'), choice.name);
        settings.browserInterface = BrowserInterface.automatic;
        await settings.load(reload: true);
        expect(settings.browserInterface, choice);
        expect(
          settings.browserUsesDesktop(const Size(320, 480)),
          choice == BrowserInterface.desktop,
        );
        expect(
          settings.browserUsesDesktop(const Size(1440, 900)),
          choice != BrowserInterface.phone,
        );
      }
    },
  );

  test('Round 53 invalid saved choice falls back to automatic', () async {
    SharedPreferences.setMockInitialValues({'browser_interface': 'obsolete'});
    await settings.load();
    expect(settings.browserInterface, BrowserInterface.automatic);
  });
}
