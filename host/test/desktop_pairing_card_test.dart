import 'dart:convert';

import 'package:adi2_host/desktop_pairing_card.dart';
import 'package:adi2_host/browser_access.dart';
import 'package:adi2_host/browser_pairing_controls.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final desktop = TargetPlatformVariant({
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  });
  late HostPairing pairing;
  late AppLanguage previousLanguage;
  var now = DateTime(2026, 11, 26, 12);
  var address = '192.168.1.2';
  var closes = 0;
  var issued = 0;
  final removed = <String>[];

  Finder key(String value) => find.byKey(ValueKey(value));

  setUp(() async {
    previousLanguage = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    now = DateTime(2026, 11, 26, 12);
    pairing = HostPairing(now: () => now)..issue();
    pairing.ensureLocal();
    pairing.devices['phone'] = const PairedDevice('phone', 'Test phone', 'key');
    address = '192.168.1.2';
    closes = 0;
    issued = 0;
    removed.clear();
  });

  tearDown(() => AppLang.instance.language = previousLanguage);

  Future<void> show(
    WidgetTester tester,
    Size size, {
    bool showCode = true,
    bool browser = false,
    int browserPort = 80,
    String? hostname = 'adi2-host.local',
    List<String> addresses = const ['192.168.1.2', '10.0.0.2'],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    var open = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: open
                ? DesktopPairingCard(
                    pairing: pairing,
                    browser: browser,
                    fallbackEndpoint: browser && hostname != null
                        ? browserPairingUrl(
                            hostname,
                            browserPort,
                            pairing.code!,
                          )
                        : null,
                    advancedControls: browser
                        ? BrowserAdvancedSettings(
                            enabled: true,
                            secure: false,
                            busy: false,
                            onEnabled: (_) {},
                            onSecure: (_) {},
                          )
                        : null,
                    showCode: showCode,
                    valid:
                        pairing.code != null && now.isBefore(pairing.expires!),
                    secondsLeft: pairing.expires!.difference(now).inSeconds,
                    qrData: browser
                        ? browserPairingUrl(address, browserPort, pairing.code!)
                        : jsonEncode({
                            'address': address,
                            'code': pairing.code,
                          }),
                    endpoint: browser
                        ? browserPairingUrl(address, browserPort, pairing.code!)
                        : '$address:47321',
                    address: address,
                    addresses: addresses,
                    status: 'Host status',
                    onAddress: (value) => setState(() => address = value),
                    onNewCode: () => setState(() {
                      issued++;
                      pairing.issue();
                    }),
                    onRemove: (device) => setState(() {
                      removed.add(device.id);
                      pairing.revoke(device.id);
                    }),
                    onClose: () => setState(() {
                      closes++;
                      open = false;
                    }),
                  )
                : const SizedBox(key: ValueKey('returned-to-surface')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final size in [
    const Size(640, 560),
    const Size(1100, 700),
    const Size(1440, 900),
  ]) {
    testWidgets('Round 52 short addresses, code and full QR at $size', (
      tester,
    ) async {
      pairing.issue(browser: true);
      await show(tester, size, browser: true);
      final ip = key('desktop-pairing-endpoint');
      final name = key('desktop-pairing-fallback');
      expect(
        tester.widget<SelectableText>(key('desktop-pairing-code')).data,
        pairing.browserShortCode,
      );
      expect(
        tester.getRect(name).top,
        greaterThanOrEqualTo(tester.getRect(ip).bottom),
      );
      // URL fragments encode Base64 padding; the browser decodes it before
      // redeeming the original token (browser_pairing_web.dart).
      final encodedToken = Uri.encodeQueryComponent(pairing.code!);
      expect(tester.widget<SelectableText>(name).data, 'adi2-host.local');
      expect(tester.widget<SelectableText>(ip).data, address);
      expect(tester.widget<SelectableText>(ip).style!.fontSize, 26);
      expect(pairing.browserShortCode, matches(RegExp(r'^\d{6}$')));
      final qrUrl = tester
          .widget<DesktopPairingCard>(find.byType(DesktopPairingCard))
          .qrData;
      expect(qrUrl, 'http://192.168.1.2/#pair=$encodedToken');
      expect(Uri.splitQueryString(Uri.parse(qrUrl).fragment), {
        'pair': pairing.code,
      });
      expect(
        find.text(tr('Im Browser öffnen und Code eingeben')),
        findsOneWidget,
      );
      expect(
        tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .map((text) => text.data)
            .whereType<String>()
            .any(
              (text) => text.contains('#pair=') || text.contains(pairing.code!),
            ),
        isFalse,
      );
      expect(
        tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data)
            .whereType<String>()
            .any(
              (text) => text.contains('#pair=') || text.contains(pairing.code!),
            ),
        isFalse,
      );
      expect(key('desktop-pairing-computer'), findsNothing);
      expect(
        find.text('HTTPS verwenden (selbstsigniertes Zertifikat)'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    }, variant: desktop);

    testWidgets('Pairing card closes with button at $size', (tester) async {
      await show(tester, size);
      expect(key('desktop-pairing-dialog'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(key('desktop-pairing-qr'), findsOneWidget);
      expect(tester.widget<QrImageView>(key('desktop-pairing-qr')).size, 210);
      expect(find.text(pairing.code!), findsOneWidget);
      expect(find.text('Warte auf Gerät …'), findsOneWidget);
      expect(find.text('Test phone'), findsOneWidget);
      expect(find.text('Diese Oberfläche'), findsNothing);
      final dialog = tester.getRect(key('desktop-pairing-card'));
      expect(dialog.center.dx, closeTo(size.width / 2, 1));
      expect(dialog.center.dy, closeTo(size.height / 2, 1));
      expect(dialog.width, lessThanOrEqualTo(820));
      expect(dialog.height, lessThanOrEqualTo(size.height - 48));
      expect(tester.takeException(), isNull);
      await tester.tap(key('desktop-pairing-close'));
      await tester.pumpAndSettle();
      expect(closes, 1);
      expect(key('desktop-pairing-dialog'), findsNothing);
      expect(key('returned-to-surface'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: desktop);

    testWidgets('Pairing card closes with Escape from code at $size', (
      tester,
    ) async {
      await show(tester, size);
      await tester.ensureVisible(key('desktop-pairing-code'));
      await tester.pumpAndSettle();
      await tester.tap(key('desktop-pairing-code'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(closes, 1);
      expect(key('desktop-pairing-dialog'), findsNothing);
      expect(key('returned-to-surface'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: desktop);
  }

  testWidgets('Round 49 one LAN address hides the address selector', (
    tester,
  ) async {
    pairing.issue(browser: true);
    await show(
      tester,
      const Size(640, 560),
      browser: true,
      addresses: const ['192.168.1.2'],
    );
    expect(key('desktop-pairing-address'), findsNothing);
    expect(key('desktop-pairing-qr'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: desktop);

  for (final hostname in ['adi2-host-2.local', 'computer.local', null]) {
    testWidgets(
      'Round 52 fallback port and hostname $hostname at minimum size',
      (tester) async {
        pairing.issue(browser: true);
        await show(
          tester,
          const Size(640, 560),
          browser: true,
          browserPort: 47322,
          hostname: hostname,
        );
        expect(find.text('$address:47322'), findsOneWidget);
        expect(find.text(pairing.browserShortCode!), findsOneWidget);
        expect(
          key('desktop-pairing-fallback'),
          hostname == null ? findsNothing : findsOneWidget,
        );
        if (hostname != null) {
          expect(find.text('$hostname:47322'), findsOneWidget);
        }
        final qrUrl = tester
            .widget<DesktopPairingCard>(find.byType(DesktopPairingCard))
            .qrData;
        expect(Uri.parse(qrUrl).port, 47322);
        expect(
          Uri.splitQueryString(Uri.parse(qrUrl).fragment)['pair'],
          pairing.code,
        );
        expect(tester.takeException(), isNull);
      },
      variant: desktop,
    );
  }

  testWidgets('Round 49 primary and name links have separate copy actions', (
    tester,
  ) async {
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    pairing.issue(browser: true);
    await show(tester, const Size(640, 560), browser: true);
    for (final label in ['Link kopieren', 'Name-Link kopieren']) {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final encodedToken = Uri.encodeQueryComponent(pairing.code!);
    expect(copied, [
      'http://192.168.1.2/#pair=$encodedToken',
      'http://adi2-host.local/#pair=$encodedToken',
    ]);
    expect(
      copied.first,
      tester.widget<DesktopPairingCard>(find.byType(DesktopPairingCard)).qrData,
    );
    for (final url in copied) {
      expect(Uri.splitQueryString(Uri.parse(url).fragment), {
        'pair': pairing.code,
      });
    }
    expect(tester.takeException(), isNull);
  }, variant: desktop);

  testWidgets('Address, QR, renewal and removal keep their callbacks', (
    tester,
  ) async {
    await show(tester, const Size(1100, 700));
    await tester.tap(key('desktop-pairing-address'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text('10.0.0.2'));
    await tester.pumpAndSettle();
    expect(address, '10.0.0.2');
    final card = tester.widget<DesktopPairingCard>(
      find.byType(DesktopPairingCard),
    );
    expect(jsonDecode(card.qrData)['address'], address);
    expect(jsonDecode(card.qrData)['code'], pairing.code);
    expect(key('desktop-pairing-qr'), findsOneWidget);
    await tester.tap(key('desktop-pairing-new-code'));
    await tester.pumpAndSettle();
    expect(issued, 1);
    expect(find.text(pairing.code!), findsOneWidget);
    await tester.tap(key('desktop-pairing-remove-phone'));
    await tester.pumpAndSettle();
    expect(removed, ['phone']);
    expect(find.text('Test phone'), findsNothing);
    expect(find.text('Keine gekoppelten Geräte'), findsOneWidget);
    expect(
      pairing.devices.values.where((device) => device.local),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  }, variant: desktop);

  testWidgets('Expired code can be renewed and long device list scrolls', (
    tester,
  ) async {
    now = now.add(const Duration(minutes: 3));
    for (var i = 0; i < 20; i++) {
      pairing.devices['phone-$i'] = PairedDevice('phone-$i', 'Phone $i', 'key');
    }
    await show(tester, const Size(1100, 700));
    expect(key('desktop-pairing-qr'), findsNothing);
    expect(key('desktop-pairing-code'), findsNothing);
    expect(find.text('Warte auf Gerät …'), findsNothing);
    expect(find.text('Code abgelaufen oder verwendet'), findsOneWidget);
    await tester.tap(key('desktop-pairing-new-code'));
    await tester.pumpAndSettle();
    expect(issued, 1);
    expect(key('desktop-pairing-code'), findsOneWidget);
    expect(find.text('Warte auf Gerät …'), findsOneWidget);
    await tester.ensureVisible(key('desktop-pairing-remove-phone-19'));
    await tester.pumpAndSettle();
    await tester.tap(key('desktop-pairing-remove-phone-19'));
    await tester.pumpAndSettle();
    expect(removed, ['phone-19']);
    // Closing stays outside the scroller, even at the end of a long list.
    await tester.tap(key('desktop-pairing-close'));
    await tester.pumpAndSettle();
    expect(key('returned-to-surface'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: desktop);

  testWidgets('Devices view also supports Escape without issuing a code', (
    tester,
  ) async {
    await show(tester, const Size(1100, 700), showCode: false);
    expect(key('desktop-pairing-code'), findsNothing);
    expect(find.text('Test phone'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(issued, 0);
    expect(closes, 1);
    expect(key('returned-to-surface'), findsOneWidget);
  }, variant: desktop);
}
