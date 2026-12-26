import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/linux_audio_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Client extends HostClient {
  final commands = <(String, Map<String, dynamic>)>[];
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {
    commands.add((type, payload));
  }
}

void main() {
  setUp(() {
    AppLang.instance.language = AppLanguage.de;
  });
  tearDown(() {
    AppLang.instance.language = AppLanguage.en;
  });

  Future<_Client> show(
    WidgetTester tester, {
    bool restart = false,
    bool enabled = true,
    bool busy = false,
  }) async {
    final client = _Client();
    addTearDown(client.dispose);
    client.linuxAudio = {
      'system': 'PipeWire 1.6.2',
      'enabled': enabled,
      'busy': busy,
      'restart': restart,
      'selectedRate': 0,
      'followSpdif': false,
      'spdifRate': 44100,
      'hint': enabled
          ? ''
          : 'Werkzeug fehlt: pw-metadata. Paket: pipewire-bin.',
      'result': 'USB läuft mit 48 kHz',
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(children: [LinuxAudioSettings(host: client)]),
        ),
      ),
    );
    return client;
  }

  testWidgets('USB options, readback and runtime SPDIF switch are visible', (
    tester,
  ) async {
    final client = await show(tester);
    expect(find.text('Audiosystem: PipeWire 1.6.2'), findsOneWidget);
    expect(find.text('USB läuft mit 48 kHz'), findsOneWidget);
    final dropdown = tester.widget<DropdownButton<int>>(
      find.byType(DropdownButton<int>),
    );
    expect(dropdown.items!.map((i) => i.value), [
      0,
      44100,
      48000,
      88200,
      96000,
      176400,
      192000,
    ]);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(client.commands, isEmpty);
    expect(
      find.textContaining('für den ganzen PC auf 44,1 kHz'),
      findsOneWidget,
    );
    await tester.tap(find.text('Umstellen'));
    await tester.pumpAndSettle();
    expect(client.commands.single.$1, 'linux_audio_set');
    expect(client.commands.single.$2['follow'], true);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('Zurücksetzen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Umstellen'));
    await tester.pumpAndSettle();
    expect(client.commands.last.$2['reset'], true);
  });
  testWidgets(
    'config changes require confirmation and cancellation sends nothing',
    (tester) async {
      final client = await show(tester, restart: true);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(find.textContaining('für den ganzen PC'), findsOneWidget);
      expect(client.commands, isEmpty);
      await tester.tap(find.text('Abbrechen'));
      await tester.pumpAndSettle();
      expect(client.commands, isEmpty);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Umstellen'));
      await tester.pumpAndSettle();
      expect(client.commands.single.$2['confirmed'], true);
      expect(client.commands.single.$2['follow'], true);
    },
  );
  testWidgets('missing tools disable all rate actions and show package', (
    tester,
  ) async {
    final client = await show(tester, enabled: false);
    expect(find.textContaining('pipewire-bin'), findsOneWidget);
    expect(
      tester
          .widget<DropdownButton<int>>(find.byType(DropdownButton<int>))
          .onChanged,
      isNull,
    );
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
    await tester.tap(find.text('Zurücksetzen'));
    await tester.pump();
    expect(client.commands, isEmpty);
  });
  testWidgets('analyzer rate button enables SPDIF matching', (tester) async {
    final client = await show(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LinuxAudioRateButton(host: client, rate: 44100)),
      ),
    );
    await tester.tap(find.text('USB-Samplingrate auf 44,1 kHz stellen'));
    await tester.pumpAndSettle();
    expect(client.commands, isEmpty);
    await tester.tap(find.text('Umstellen'));
    await tester.pumpAndSettle();
    expect(client.commands.single.$2['follow'], true);
    expect(client.commands.single.$2['rate'], 44100);
    // Without a new answer the last known result is shown.
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(find.text('USB läuft mit 48 kHz'), findsOneWidget);
  });
  testWidgets('a click while the host is busy still asks', (tester) async {
    final client = await show(tester, busy: true);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    setLinuxAudio(context, client, rate: 44100, follow: true).ignore();
    await tester.pumpAndSettle();
    expect(find.text('Umstellen'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(client.commands, isEmpty);
  });
  testWidgets(
    'runtime cancellation sends nothing, pending SPDIF requires another confirmation',
    (tester) async {
      final client = await show(tester);
      tester
          .widget<DropdownButton<int>>(find.byType(DropdownButton<int>))
          .onChanged!(96000);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('für den ganzen PC auf 96 kHz'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Abbrechen'));
      await tester.pumpAndSettle();
      expect(client.commands, isEmpty);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Umstellen'));
      await tester.pumpAndSettle();
      expect(client.commands.length, 1);
      client.linuxAudio!['followSpdif'] = true;
      client.linuxAudio!['pendingRate'] = 96000;
      // Rebuild using a fresh view of the host state.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LinuxAudioSettings(host: client)),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('linux-audio-pending-rate')));
      await tester.pumpAndSettle();
      expect(client.commands.length, 1);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('für den ganzen PC auf 96 kHz'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Umstellen'));
      await tester.pumpAndSettle();
      expect(client.commands.last.$2['rate'], 96000);
      expect(client.commands.last.$2['confirmed'], true);
    },
  );
  testWidgets('other hosts expose no Linux controls', (tester) async {
    final client = _Client();
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LinuxAudioSettings(host: client)),
      ),
    );
    expect(find.text('USB-Samplingrate'), findsNothing);
    expect(find.textContaining('Audiosystem:'), findsNothing);
  });
  testWidgets(
    'English confirmation explains the global change before sending',
    (tester) async {
      final client = await show(tester);
      AppLang.instance.language = AppLanguage.en;
      tester
          .widget<DropdownButton<int>>(find.byType(DropdownButton<int>))
          .onChanged!(44100);
      await tester.pumpAndSettle();
      expect(find.textContaining('44.1 kHz for the entire PC'), findsOneWidget);
      expect(client.commands, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(client.commands, isEmpty);
    },
  );
}
