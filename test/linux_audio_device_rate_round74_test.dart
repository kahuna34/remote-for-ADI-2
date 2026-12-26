import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/linux_audio_settings.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Device extends Adi2Controller {
  _Device() {
    state = ConnState.connected;
    final io = 2 | 1 << 12; // Locked coax, 44.1 kHz.
    status = Adi2Status([
      0,
      for (var k = 0; k < 4; k++) (io >> (7 * k)) & 127,
      ...List.filled(8, 0),
    ]);
    values[Adi2Addr.line << 8 | OutIdx.source] = 4;
    values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
  }
  @override
  Adi2Variant get variant => Adi2Variant.dac;
  final values = offlineDefaults(Adi2Variant.dac);
  @override
  int? value(int a, int i) => values[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) => value(a, i);
  @override
  Future<void> requestPresetNames() async {}
}

class _Analyzer extends AnalyzerController {
  @override
  bool get hasFreshLevels => true;
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
  @override
  void setMeterOnlyFor(Object owner, bool value) {}
}

void main() {
  setUp(() async {
    AppLang.instance.language = AppLanguage.de;
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });
  tearDown(() => AppLang.instance.language = AppLanguage.en);

  for (final english in [false, true]) {
    for (final automatic in [false, true]) {
      testWidgets(
        'device confirmation, English=$english automatic=$automatic',
        (tester) async {
          final host = HostClient();
          addTearDown(host.dispose);
          final sent = <Map<String, dynamic>>[];
          final audio = <String, dynamic>{
            'enabled': true,
            'deviceOnly': true,
            'revision': 7,
          };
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
          if (english) AppLang.instance.language = AppLanguage.en;
          changeLinuxAudio(
            context,
            audio,
            sent.add,
            rate: automatic ? 0 : 44100,
          ).ignore();
          await tester.pumpAndSettle();
          expect(sent, isEmpty);
          final expected = automatic
              ? tr('Der DAC folgt wieder der Samplingrate des PCs.')
              : trf(
                  'Der DAC läuft dann über USB mit {rate} kHz. Die Samplingrate des PCs bleibt gleich. Musik vom PC wird für den DAC umgerechnet.',
                  {'rate': english ? '44.1' : '44,1'},
                );
          expect(find.text(expected), findsOneWidget);
          await tester.tap(find.text(tr('Abbrechen')));
          await tester.pumpAndSettle();
          expect(sent, isEmpty);
          changeLinuxAudio(
            context,
            audio,
            sent.add,
            rate: automatic ? 0 : 44100,
          ).ignore();
          await tester.pumpAndSettle();
          await tester.tap(find.text(tr('Umstellen')));
          await tester.pumpAndSettle();
          expect(sent.single['rate'], automatic ? 0 : 44100);
          expect(sent.single['revision'], 7);
          expect(sent.single['confirmed'], true);
        },
      );
    }
  }

  testWidgets(
    'deviceRate suppresses SPDIF mismatch while analyzer stays at system rate',
    (tester) async {
      final device = _Device();
      final analyzer = _Analyzer()
        ..frame = const AnalyzerFrame(
          sampleRate: 48000,
          spectrum: [0, .1],
          peak: [-20, -22],
          rms: [-25, -27],
          clipped: [false, false],
        )
        ..status = AnalyzerStatus.running;
      Future<void> show() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: AnalyzerDisplay(
                key: UniqueKey(),
                controller: analyzer,
                deviceController: device,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show();
      expect(analyzer.spdifInputWarning(device), contains('USB 48 kHz'));
      expect(
        find.byKey(const ValueKey('analyzer-source-hint')),
        findsOneWidget,
      );
      device.host.linuxAudio = {'deviceOnly': true, 'deviceRate': 44100};
      await show();
      expect(analyzer.frame!.sampleRate, 48000);
      expect(analyzer.spdifInputWarning(device), isNull);
      expect(find.byKey(const ValueKey('analyzer-source-hint')), findsNothing);
      device.host.linuxAudio = {'deviceOnly': true, 'deviceRate': null};
      await show();
      expect(analyzer.spdifInputWarning(device), contains('USB 48 kHz'));
      expect(
        find.byKey(const ValueKey('analyzer-source-hint')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      analyzer.dispose();
      device.dispose();
      await tester.pump();
    },
  );
}
