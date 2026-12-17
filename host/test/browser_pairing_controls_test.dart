import 'dart:async';

import 'package:adi2_host/browser_access.dart';
import 'package:adi2_host/browser_pairing_controls.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final language in AppLanguage.values) {
    for (final desktop in [false, true]) {
      for (final port in [80, 47322]) {
        testWidgets(
          'Round 52 short addresses and full clipboard $language/$desktop/$port',
          (tester) async {
            final previous = AppLang.instance.language;
            addTearDown(() => AppLang.instance.language = previous);
            AppLang.instance.language = language;
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(640, 560);
            addTearDown(tester.view.reset);
            final links = browserPairingLinks(
              address: '192.168.10.5',
              hostname: 'adi2-host-2.local',
              port: port,
              token: 'full-secret-token=',
            );
            final copied = <String>[];
            final messenger = TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger;
            messenger.setMockMethodCallHandler(SystemChannels.platform, (
              call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                copied.add((call.arguments as Map)['text'] as String);
              }
              return null;
            });
            addTearDown(
              () => messenger.setMockMethodCallHandler(
                SystemChannels.platform,
                null,
              ),
            );
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(
                  body: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      BrowserPairingAddresses(
                        link: links.primary,
                        nameLink: links.name,
                        desktop: desktop,
                      ),
                    ],
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final suffix = port == 80 ? '' : ':$port';
            expect(find.text('192.168.10.5$suffix'), findsOneWidget);
            expect(find.text('adi2-host-2.local$suffix'), findsOneWidget);
            expect(
              find.text(tr('Im Browser öffnen und Code eingeben')),
              findsOneWidget,
            );
            expect(
              tester
                  .widgetList<SelectableText>(find.byType(SelectableText))
                  .map((text) => text.data),
              ['192.168.10.5$suffix', 'adi2-host-2.local$suffix'],
            );
            expect(
              tester
                  .widgetList<Text>(find.byType(Text))
                  .map((text) => text.data)
                  .whereType<String>()
                  .any(
                    (text) =>
                        text.contains('#pair=') ||
                        text.contains('full-secret-token'),
                  ),
              isFalse,
            );
            for (final label in ['Link kopieren', 'Name-Link kopieren']) {
              await tester.tap(find.text(tr(label)));
              await tester.pumpAndSettle();
            }
            expect(copied, [links.primary, links.name]);
            expect(tester.takeException(), isNull);
          },
        );
      }
      testWidgets(
        'Round 49 browser opt-in and advanced controls $language/$desktop',
        (tester) async {
          final previous = AppLang.instance.language;
          addTearDown(() => AppLang.instance.language = previous);
          AppLang.instance.language = language;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = desktop
              ? const Size(640, 560)
              : const Size(440, 600);
          addTearDown(tester.view.reset);
          var browser = false, enabled = false, secure = false, busy = false;
          var enables = 0;
          final ready = Completer<void>();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, update) => ListView(
                    children: [
                      BrowserPairingSelector(
                        browser: browser,
                        busy: busy,
                        enabled: () => enabled,
                        enable: () async {
                          enables++;
                          update(() => busy = true);
                          await ready.future;
                          update(() {
                            enabled = true;
                            busy = false;
                          });
                        },
                        onSelected: (value) => update(() => browser = value),
                        textStyle: desktop ? dts(13) : null,
                      ),
                      BrowserAdvancedSettings(
                        enabled: enabled,
                        secure: secure,
                        busy: busy,
                        onEnabled: (value) => update(() {
                          enabled = value;
                          if (!value) browser = false;
                        }),
                        onSecure: (value) => update(() => secure = value),
                        textStyle: desktop ? dts(13) : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          expect(find.byType(SwitchListTile), findsNothing);
          await tester.tap(find.text(tr('Browser')));
          await tester.pump();
          expect(enables, 1);
          expect(
            browser,
            isFalse,
          ); // Code is issued only after successful start.
          expect(
            tester
                .widget<SegmentedButton<bool>>(
                  find.byType(SegmentedButton<bool>),
                )
                .onSelectionChanged,
            isNull,
          );
          ready.complete();
          await tester.pumpAndSettle();
          expect(browser, isTrue);
          await tester.tap(find.text(tr('App')));
          await tester.pumpAndSettle();
          expect(browser, isFalse);
          expect(enabled, isTrue);
          await tester.tap(find.text(tr('Browser')));
          await tester.pumpAndSettle();
          expect(browser, isTrue);
          expect(enables, 1); // Existing access remains enabled.
          await tester.tap(find.text(tr('Erweitert')));
          await tester.pumpAndSettle();
          expect(find.byType(SwitchListTile), findsNWidgets(2));
          await tester.tap(
            find.text(tr('HTTPS verwenden (selbstsigniertes Zertifikat)')),
          );
          await tester.pumpAndSettle();
          expect(secure, isTrue);
          await tester.tap(find.text(tr('Browser-Zugang')));
          await tester.pumpAndSettle();
          expect(enabled, isFalse);
          expect(browser, isFalse);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Round 49 failed startup keeps App selected', (tester) async {
    var selected = false, attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BrowserPairingSelector(
            browser: false,
            busy: false,
            enabled: () => false,
            enable: () async {
              attempts++;
            },
            onSelected: (value) => selected = value,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(selected, isFalse);
    expect(tester.takeException(), isNull);
  });
}
