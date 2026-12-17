import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/meter_value_field.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/ui/volume_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/analyzer_meter_geometry.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });

  for (final desktop in [false, true]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('Fixed readout desktop=$desktop scale=$scale', (
        tester,
      ) async {
        Rect? expectedField, expectedNeighbor;
        for (final value in ['−100,0', '−6,5', '0,0', 'CLIP', '-inf', '—']) {
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 65,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: MeterValueField(
                              child: Text(
                                value,
                                key: const ValueKey('value'),
                                style: (desktop ? dts : ts)(15),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(
                          key: ValueKey('neighbor'),
                          width: 20,
                          height: 100,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          final field = tester.getRect(find.byKey(const ValueKey('value')));
          final neighbor = tester.getRect(
            find.byKey(const ValueKey('neighbor')),
          );
          expectedField ??= field;
          expectedNeighbor ??= neighbor;
          expect(field, expectedField, reason: value);
          expect(neighbor, expectedNeighbor, reason: value);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.byKey(const ValueKey('value')),
          );
          expect(
            paragraph.text.style!.fontFeatures,
            contains(const FontFeature.tabularFigures()),
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
  }

  testWidgets('Audio changes preserve compact analyzer track geometry', (
    tester,
  ) async {
    final controller = AnalyzerController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 500,
              child: AnalyzerLevelBar(
                controller: controller,
                compactRow: true,
                color: Palette.amber,
                height: 10,
              ),
            ),
          ),
        ),
      ),
    );
    final bar = find.byType(AnalyzerLevelBar);
    final expected = meterTrack(tester, bar);
    final bounds = tester.getRect(bar);
    for (final state in [
      (-100.0, false),
      (-6.5, false),
      (0.0, false),
      (0.0, true),
    ]) {
      final (value, clipped) = state;
      controller.frame = AnalyzerFrame(
        sampleRate: 48000,
        spectrum: [],
        peak: [value, value],
        rms: [value, value],
        clipped: [clipped, clipped],
      );
      controller.notifyListeners();
      await tester.pump();
      expect(meterTrack(tester, bar), expected);
      expect(tester.getRect(bar), bounds);
      expect(
        meterPainter(tester, bar).peakColor,
        clipped ? Palette.red : Color.lerp(Palette.amber, Colors.white, .8),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'Round 34 app red meter holds until tapped and does not relatch a repaint',
    (tester) async {
      final controller = AnalyzerController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 500,
              child: AnalyzerLevelBar(
                controller: controller,
                compactRow: true,
                color: Palette.amber,
                height: 10,
              ),
            ),
          ),
        ),
      );
      AnalyzerFrame frame(bool clip) => AnalyzerFrame(
        sampleRate: 48000,
        spectrum: const [],
        peak: const [-12, -12],
        rms: const [-20, -20],
        clipped: [clip, false],
      );
      final bar = find.byType(AnalyzerLevelBar);
      controller.frame = frame(true);
      controller.notifyListeners();
      await tester.pump();
      expect(meterPainter(tester, bar).peakColor, Palette.red);
      controller.frame = frame(false);
      controller.notifyListeners();
      await tester.pump(const Duration(seconds: 15));
      expect(meterPainter(tester, bar).peakColor, Palette.red);
      controller.frame = frame(true);
      controller.notifyListeners();
      await tester.pump();
      await tester.tap(bar);
      await tester.pump();
      expect(meterPainter(tester, bar).peakColor, isNot(Palette.red));
      controller.notifyListeners();
      await tester.pump();
      expect(meterPainter(tester, bar).peakColor, isNot(Palette.red));
      controller.frame = frame(true);
      controller.notifyListeners();
      await tester.pump();
      expect(meterPainter(tester, bar).peakColor, Palette.red);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('App volume and dBu fields keep their bounds', (tester) async {
    Rect? expectedVolume, expectedDbu;
    for (final db in [-100.0, -6.5, 0.0, 6.0]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 300,
                child: VolumeRing(
                  actualDb: db,
                  targetDb: null,
                  limitDb: 6,
                  muted: false,
                  enabled: true,
                  onChanged: (_) {},
                  onRelease: () {},
                  levelText: '${db.toStringAsFixed(1)} dBu',
                ),
              ),
            ),
          ),
        ),
      );
      final values = find.descendant(
        of: find.byType(MeterValueField),
        matching: find.byType(Text),
      );
      expect(values, findsNWidgets(2));
      final volume = tester.getRect(values.at(0));
      final dbu = tester.getRect(values.at(1));
      expectedVolume ??= volume;
      expectedDbu ??= dbu;
      expect(volume, expectedVolume);
      expect(dbu, expectedDbu);
      expect(tester.takeException(), isNull);
    }
  });
}
