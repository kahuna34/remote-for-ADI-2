import 'dart:async';
import 'dart:convert';

import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/browser_code_pairing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Midi implements MidiCommand {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  late AppLanguage previousLanguage;
  setUp(() {
    previousLanguage = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => AppLang.instance.language = previousLanguage);

  for (final location in [
    Uri.parse('http://adi2-host.local/'),
    Uri.parse('http://192.168.10.5/'),
    Uri.parse('http://192.168.10.5:47322/'),
  ]) {
    testWidgets(
      'Short browser address $location accepts code and saves credentials',
      (tester) async {
        final controller = Adi2Controller(midi: _Midi());
        addTearDown(controller.dispose);
        final reply = Completer<HostCredentials>();
        HostEndpoint? requested;
        String? submitted;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BrowserCodePairing(
                location: location,
                onPair: (host, code) async {
                  requested = host;
                  submitted = code;
                  await controller.savePairedHost(await reply.future);
                },
              ),
            ),
          ),
        );
        expect(location.fragment, isEmpty);
        expect(
          find.byKey(const ValueKey('browser-pairing-code')),
          findsOneWidget,
        );
        expect(
          find.text(tr('Code aus dem Host eingeben oder QR-Code scannen')),
          findsOneWidget,
        );
        expect(submitted, isNull);
        await tester.enterText(find.byType(TextField), '012345');
        await tester.tap(find.byType(FilledButton));
        await tester.pump();
        expect(submitted, '012345');
        expect(requested!.address, location.host);
        expect(requested!.port, location.port);
        expect(requested!.secure, isFalse);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        final credentials = HostCredentials(
          HostEndpoint(
            id: 'h',
            name: 'Host',
            address: requested!.address,
            port: requested!.port,
          ),
          'browser-device',
          'stored-key',
        );
        reply.complete(credentials);
        await tester.pumpAndSettle();
        expect(controller.pairedHosts.single.key, 'stored-key');
        final prefs = await SharedPreferences.getInstance();
        final restored = HostCredentials.fromJson(
          (jsonDecode(prefs.getString('paired_hosts_v1')!) as List).single
              as Map<String, dynamic>,
        );
        expect(restored.key, credentials.key);
        expect(restored.host.address, location.host);
        expect(restored.host.port, location.port);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Browser shows code validation, wrong code and unreachable host errors',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BrowserCodePairing(
              location: Uri.parse('http://adi2-host.local:47322/'),
              onPair: (_, _) async {
                if (++calls == 1) throw const FormatException('not_paired');
                throw TimeoutException('offline');
              },
            ),
          ),
        ),
      );
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      expect(calls, 0);
      expect(
        find.text('Sechsstelligen Kopplungscode eingeben'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), '123456');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(
        find.text('Kopplungscode falsch, abgelaufen oder bereits verwendet'),
        findsOneWidget,
      );
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.text('Host nicht erreichbar'), findsOneWidget);
    },
  );
}
