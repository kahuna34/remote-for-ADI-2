import 'package:adi2_remote/eq/eq_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Fine frequency steps follow the directed device grid and bounds', () {
    for (final band in eqBands) {
      expect(stepFreqFine(band, band.minF, -1), band.minF);
      expect(stepFreqFine(band, band.maxF, 1), band.maxF);
      for (var f = band.minF; f <= band.maxF; f++) {
        for (final dir in [-1, 1]) {
          final next = stepFreqFine(band, f, dir);
          expect(next, inInclusiveRange(band.minF, band.maxF));
          expect(dir > 0 ? next >= f : next <= f, isTrue);
          if (next != band.minF && next != band.maxF) {
            if (band.freqStep100) {
              expect(next % 100, 0);
            } else if (next >= 2048) {
              expect(next % 10, 0);
            }
          }
        }
      }
    }
  });

  test('Fine frequency boundary is reversible between 2047 and 2050 Hz', () {
    final band = eqBands.firstWhere((b) => !b.freqStep100 && b.maxF > 2050);
    for (final pair in [(100, 101), (2046, 2047), (2047, 2050), (2050, 2060)]) {
      expect(stepFreqFine(band, pair.$1, 1), pair.$2);
      expect(stepFreqFine(band, pair.$2, -1), pair.$1);
    }
    expect(stepFreqFine(band, 2048, 1), 2050);
    expect(stepFreqFine(band, 2048, -1), 2047);
    expect(stepFreqFine(band, 2054, -1), 2050);
    expect(stepFreqFine(band, 2054, 1), 2060);
    final coarse = eqBands.firstWhere((b) => b.freqStep100);
    expect(stepFreqFine(coarse, 3500, 1), 3600);
    expect(stepFreqFine(coarse, 3500, -1), 3400);
    expect(stepFreqFine(coarse, 3550, 1), 3600);
    expect(stepFreqFine(coarse, 3550, -1), 3500);
    expect(stepFreq(band, 100, 1), greaterThan(101));
  });
}
