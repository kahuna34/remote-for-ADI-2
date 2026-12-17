import 'analyzer_dsp.dart';
import '../protocol/usb_record_channels.dart';

/// USB record order from the Pro manual, §17.4. Independent of playback order.
class CapturePair {
  const CapturePair(this.index, this.source, {this.output, this.tap = 0});
  final int index;
  final String source;
  final int? output;
  final int tap;
  String get usb => usbRecordPair(index);
}

/// Pro FS R v3.8 §§17.1–17.6: every Basic Mode retains USB recording.
/// Stereo records Analog In; Multi-channel records Analog/AES/SPDIF. Loopback
/// replaces the chosen record pair in every mode, independently of playback.
/// Auto's effective mode comes from the status packet, not an optimistic write.
/// No known Basic Mode disables recording; missing/unknown status is untrusted.
bool usbRecordingInBasicMode(int? mode) =>
    mode != null && mode >= 0 && mode <= 5;

/// Null/invalid readbacks and collisions never masquerade as input meters.
/// Loopback values: 0=off, otherwise three taps for each successive USB pair.
List<CapturePair> resolveCapturePairs(int channels, Map<int, int?> loopbacks) {
  if (channels != 2 && channels != 6 && channels != 8) return const [];
  if (loopbacks.values.any((v) => v == null || v < 0 || v > 9)) {
    return const [];
  }
  return [
    for (
      var pair = 0;
      pair < channels ~/ 2 && pair < usbRecordInputs.length;
      pair++
    )
      ...(() {
        final owners = loopbacks.entries
            .where((e) => e.value! > 0 && (e.value! - 1) ~/ 3 == pair)
            .toList();
        if (owners.length > 1) return <CapturePair>[];
        if (owners.isEmpty) {
          return [CapturePair(pair, usbRecordInputs[pair].label)];
        }
        final owner = owners.single;
        return [
          CapturePair(
            pair,
            owner.key == 3
                ? 'Line-Loopback'
                : owner.key == 6
                ? 'Phones-1/2-Loopback'
                : 'Phones-3/4-Loopback',
            output: owner.key,
            tap: 1 + (owner.value! - 1) % 3,
          ),
        ];
      })(),
  ];
}

/// Reconstruct the analog output level; Post FX contains no volume control.
double captureOutputGain(double volume, int tap, {bool dim = false}) =>
    volume - (dim ? 20 : 0) + (tap == 3 ? 6 : 0);

int captureChannelCount(Object? value) {
  if (value == null) return 2; // Legacy native events and hosts.
  if (value != 2 && value != 6 && value != 8) {
    throw const FormatException('Analyzer capture channels');
  }
  return value as int;
}

List<double> captureStereoPair(List<double> pcm, int channels, int pair) {
  captureChannelCount(channels);
  if (pcm.length % channels != 0 || pair < 0 || pair >= channels ~/ 2) {
    throw const FormatException('Analyzer PCM channel layout');
  }
  if (channels == 2) return pcm;
  return List<double>.generate(
    pcm.length ~/ channels * 2,
    // Zero-based record pair 2 is channels 5/6 in every supported Pro variant.
    // Playback 5/6 (AES) is unrelated to these interleaved record samples.
    (i) => pcm[i ~/ 2 * channels + pair * 2 + i % 2],
  );
}

/// Other pairs run only the existing peak/RMS ballistics, never FFT or filters.
class CapturePairMeters {
  final frames = <int, AnalyzerFrame>{};
  final updates = <int, AnalyzerFrame>{};
  final _dsps = <int, AnalyzerDsp>{};
  int? _rate, _channels;
  void reset() {
    frames.clear();
    updates.clear();
    _dsps.clear();
    _rate = _channels = null;
  }

  void add(List<double> pcm, int rate, int channels) {
    if (_rate != rate || _channels != channels) reset();
    _rate = rate;
    _channels = channels;
    updates.clear();
    for (var pair = 0; pair < channels ~/ 2; pair++) {
      final dsp = _dsps.putIfAbsent(
        pair,
        () => AnalyzerDsp(spectrumAnalysis: false),
      );
      for (final frame in dsp.add(
        captureStereoPair(pcm, channels, pair),
        rate,
      )) {
        frames[pair] = frame;
        updates[pair] = coalesceAnalyzerFrames(updates[pair], frame);
      }
    }
  }
}
