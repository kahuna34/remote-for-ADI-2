import 'eq_math.dart';

/// Gemeinsame Skala für Live-EQ und Preset-Editor.
class EqPlotScale {
  const EqPlotScale(this.range);
  final double range;

  static const frequencyLabels = {
    20: '20',
    100: '100',
    1000: '1k',
    10000: '10k',
  };
  static const desktopFrequencyLabels = {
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
  };

  List<double> get desktopGains => [
    if (range > 18) -range,
    for (var gain = -(range ~/ 3) * 3; gain <= range; gain += 3)
      gain.toDouble(),
    if (range > 18) range,
  ];

  List<double> desktopGainLabels(double plotHeight, double labelHeight) {
    final gap = labelHeight + 2;
    for (final step in [3, 6, 12, 24, 48]) {
      final labels = <double>{
        -range,
        0,
        range,
        for (var gain = step; gain < range; gain += step) ...[
          -gain.toDouble(),
          gain.toDouble(),
        ],
      }.toList()..sort();
      if (labels
          .skip(1)
          .indexed
          .every(
            (entry) =>
                (entry.$2 - labels[entry.$1]) / (2 * range) * plotHeight >= gap,
          )) {
        return labels;
      }
    }
    return [-range, 0, range];
  }

  static final minorFrequencies = <int>[
    for (final decade in [10, 100, 1000])
      for (var digit = 2; digit <= 9; digit++)
        if (decade * digit > 20) decade * digit,
    20000,
  ];

  static final desktopMinorFrequencies = <int>[
    ...minorFrequencies,
    for (final decade in [100, 1000, 10000])
      for (final percent in [125, 150, 175]) decade * percent ~/ 100,
  ]..sort();

  List<double> get gains => [
    if (range > 12) -range,
    -12,
    -6,
    0,
    6,
    12,
    if (range > 12) range,
  ];

  String gainLabel(double gain) =>
      gain == 0 ? '0' : '${gain > 0 ? '+' : '−'}${gain.abs().round()}';

  factory EqPlotScale.forShapes(Iterable<EqBandShape> shapes) {
    final active = shapes.toList();
    // Bandfrequenzen zusätzlich prüfen, damit schmale Spitzen und Punkte
    // zwischen den Abtaststellen ebenfalls den Bereich erweitern.
    final frequencies = [
      for (var n = 0; n <= 600; n++) xToFreq(n / 600),
      for (final shape in active) shape.freq,
    ];
    final expanded = frequencies.any(
      (f) => totalResponseDb(active, f).abs() > 12.000001,
    );
    return EqPlotScale(expanded ? 20 : 12);
  }
}
