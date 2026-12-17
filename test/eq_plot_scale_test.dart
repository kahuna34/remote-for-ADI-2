import 'package:adi2_remote/eq/eq_math.dart';
import 'package:adi2_remote/eq/eq_plot_scale.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Logarithmische Skala hat alle Haupt- und Nebenlinien', () {
    expect(EqPlotScale.frequencyLabels, {
      20: '20',
      100: '100',
      1000: '1k',
      10000: '10k',
    });
    expect(EqPlotScale.minorFrequencies, [
      for (var f = 30; f <= 90; f += 10) f,
      for (var f = 200; f <= 900; f += 100) f,
      for (var f = 2000; f <= 9000; f += 1000) f,
      20000,
    ]);
    expect(freqToX(20), 0);
    expect(freqToX(20000), 1);
    expect(freqToX(200), closeTo(1 / 3, 1e-10));
  });

  test('Desktop labels contain every requested frequency and 3 dB steps', () {
    expect(EqPlotScale.desktopFrequencyLabels, {
      20: '20',
      50: '50',
      100: '100',
      200: '200',
      500: '500',
      1000: '1k',
      2000: '2k',
      5000: '5k',
      10000: '10k',
      20000: '20k',
    });
    expect(
      EqPlotScale.desktopMinorFrequencies,
      containsAll([125, 150, 175, 1250, 1500, 1750, 12500, 15000, 17500]),
    );
    final scale = EqPlotScale.forShapes([]);
    expect(scale.desktopGains, [-12, -9, -6, -3, 0, 3, 6, 9, 12]);
    expect(EqPlotScale(20).desktopGains.first, -20);
    expect(EqPlotScale(20).desktopGains.last, 20);
  });

  test(
    'Desktop gain labels keep full 3-dB detail when it fits and never overlap',
    () {
      const scale = EqPlotScale(12);
      expect(scale.desktopGainLabels(160, 14), scale.desktopGains);
      for (final range in [12.0, 20.0]) {
        for (final height in [70.0, 120.0, 200.0]) {
          final labels = EqPlotScale(range).desktopGainLabels(height, 14);
          expect(labels, containsAll([-range, 0, range]));
          for (var i = 1; i < labels.length; i++) {
            expect(
              (labels[i] - labels[i - 1]) / (2 * range) * height,
              greaterThanOrEqualTo(16),
            );
          }
        }
      }
    },
  );

  test('Lineare Kurven und einzelne 12-dB-Punkte verwenden ±12', () {
    final scale = EqPlotScale.forShapes([]);
    expect(scale.range, 12);
    expect(scale.gains.map(scale.gainLabel), ['−12', '−6', '0', '+6', '+12']);
    expect(
      EqPlotScale.forShapes([const EqBandShape(FilterKind.peak, 1234, 12, 9.9)])
          .range,
      12,
    );
  });

  test('Überlagerte schmale Spitzen und Absenkungen erweitern auf ±20', () {
    for (final gain in [8.0, -8.0]) {
      final scale = EqPlotScale.forShapes([
        EqBandShape(FilterKind.peak, 1234, gain, 9.9),
        EqBandShape(FilterKind.peak, 1234, gain, 9.9),
      ]);
      expect(scale.range, 20);
      expect(scale.gains.map(scale.gainLabel), [
        '−20',
        '−12',
        '−6',
        '0',
        '+6',
        '+12',
        '+20',
      ]);
    }
    expect(
      EqPlotScale.forShapes([
        const EqBandShape(FilterKind.highPass, 1000, 0, 0.7),
      ]).range,
      20,
    );
    expect(EqPlotScale.forShapes([]).range, 12);
  });
}
