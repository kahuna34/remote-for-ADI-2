import 'dart:ui' as ui;

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/analyzer_multichannel.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/protocol/usb_record_channels.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/desktop/desktop_level_data.dart';
import 'package:adi2_remote/ui/desktop/desktop_meter.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Device extends Adi2Controller {
  _Device(this.deviceVariant) : values = offlineDefaults(deviceVariant) {
    state = ConnState.connected;
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final missing = <int>{};
  final pending = <int, int>{};
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int a, int i) => pending[a << 8 | i] ?? values[a << 8 | i];
  @override
  int? confirmedValue(int a, int i) =>
      missing.contains(a << 8 | i) ? null : values[a << 8 | i];
}

class _Analyzer extends AnalyzerController {
  @override
  bool get hasFreshLevels => true;
  @override
  int get levelRevision => 1;
  @override
  AnalyzerFrame? pairFrame(int pair) => const AnalyzerFrame(
    sampleRate: 48000,
    spectrum: [],
    peak: [-12, -18],
    rms: [-20, -26],
    clipped: [false, false],
  );
}

void main() {
  for (final (name, variant) in [
    ('Pro', Adi2Variant.pro),
    ('Pro EX', variantFor(Adi2Model.pro, ex: true)),
    ('2/4 SE', Adi2Variant.pro4se),
    ('2/4 EX', Adi2Variant.pro4ex),
  ]) {
    test(
      'Round 49 $name: USB record 1/2, 3/4, 5/6 and device targets agree',
      () {
        final c = _Device(variant);
        addTearDown(c.dispose);
        for (final channels in [6, 8]) {
          final pcm = List<double>.generate(channels * 4, (i) => i + .25);
          for (var pair = 0; pair < 3; pair++) {
            expect(usbRecordPair(pair), ['1/2', '3/4', '5/6'][pair]);
            expect(captureStereoPair(pcm, channels, pair), [
              for (var frame = 0; frame < 4; frame++) ...[
                frame * channels + pair * 2 + .25,
                frame * channels + pair * 2 + 1.25,
              ],
            ]);
            for (final output in [Adi2Addr.line, Adi2Addr.ph34]) {
              for (var tap = 1; tap <= 3; tap++) {
                c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
                c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
                c.values[output << 8 | OutIdx.loopback] = pair * 3 + tap;
                expect(desktopOutputLoopback(c, output), (
                  tap: tap,
                  pair: pair,
                ));
                final routes = resolveCapturePairs(channels, {
                  Adi2Addr.line: c.value(Adi2Addr.line, OutIdx.loopback),
                  Adi2Addr.ph34: c.value(Adi2Addr.ph34, OutIdx.loopback),
                });
                final selected = routes.singleWhere((r) => r.index == pair);
                expect(selected.output, output);
                expect(selected.tap, tap);
                expect(selected.usb, usbRecordPair(pair));
                if (tap >= 2) {
                  expect(
                    desktopOutputMeterPair(c, output, channels: channels),
                    pair,
                  );
                }
              }
            }
          }
        }
      },
    );

    for (final language in AppLanguage.values) {
      testWidgets('Round 49 $name/$language source labels fit app and host', (
        tester,
      ) async {
        final previous = AppLang.instance.language;
        addTearDown(() => AppLang.instance.language = previous);
        AppLang.instance.language = language;
        final c = _Device(variant);
        final analyzer = AnalyzerController()..captureChannels = 8;
        addTearDown(c.dispose);
        addTearDown(analyzer.dispose);
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
        c.values[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 8;
        // Round 51 keeps the full route in the tooltip and shortens the face.
        final label = '5/6 · Phones 3/4 post';
        expect(
          analyzerCaptureSourceDescription(c, 8, 2),
          'USB 5/6 · Loopback Phones 3/4 (post FX)',
        );
        expect(analyzerCaptureSourceLabel(c, 8, 2), label);
        expect(analyzerDesktopCaptureSourceLabel(c, 8, 2), label);
        expect(analyzerCaptureSourceLabel(c, 8, 0), '1/2 · ${tr('Eingang')}');
        expect(analyzerCaptureSourceLabel(c, 8, 3), '7/8 · ${tr('frei')}');
        for (final desktop in [false, true]) {
          analyzer.setSourcePair(0);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 280,
                    child: AnalyzerCaptureSource(
                      controller: analyzer,
                      ctrl: c,
                      desktop: desktop,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (desktop) {
            await tester.tap(
              find.byKey(const ValueKey('analyzer-capture-pair-2')),
            );
          } else {
            await tester.tap(find.byType(DropdownButton<int>));
            await tester.pumpAndSettle();
            await tester.tap(find.text(label).last);
          }
          await tester.pumpAndSettle();
          expect(analyzer.sourcePair, 2);
          expect(c.value(Adi2Addr.ph34, OutIdx.loopback), 8);
          expect(tester.takeException(), isNull);
        }
        // Unknown/invalid/colliding/pending routing cannot claim a source.
        final loopKey = Adi2Addr.ph34 << 8 | OutIdx.loopback;
        c.missing.add(loopKey);
        expect(analyzerCaptureSourceLabel(c, 8, 2), '5/6');
        c.missing.clear();
        c.values[loopKey] = 10;
        expect(analyzerCaptureSourceLabel(c, 8, 2), '5/6');
        c.values[loopKey] = 8;
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 7;
        expect(analyzerCaptureSourceLabel(c, 8, 2), '5/6');
        c.values[Adi2Addr.line << 8 | OutIdx.loopback] = 0;
        c.pending[loopKey] = 5;
        expect(analyzerCaptureSourceLabel(c, 8, 2), '5/6');
        c.pending.clear();
        c.status = null;
        expect(analyzerCaptureSourceLabel(c, 8, 2), '5/6');
        expect(analyzerCaptureSourceLabel(null, 8, 2), '5/6');
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets(
    'Round 49 equal measured and derived levels paint identical RGBA',
    (tester) async {
      final analyzer = _Analyzer();
      addTearDown(analyzer.dispose);
      Future<List<int>> pixels(bool derived) async {
        final recorder = ui.PictureRecorder();
        final painter = DesktopMeterPainter(
          analyzer,
          true,
          0,
          gainDb: -12,
          muted: false,
          derived: derived,
        );
        painter.paint(Canvas(recorder), const Size(60, 200));
        final picture = recorder.endRecording();
        final image = await picture.toImage(60, 200);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        image.dispose();
        picture.dispose();
        return bytes!.buffer.asUint8List();
      }

      await tester.runAsync(() async {
        final measured = await pixels(false);
        expect(measured.any((v) => v != 0), isTrue);
        expect(await pixels(true), measured);
      });
    },
  );
}
