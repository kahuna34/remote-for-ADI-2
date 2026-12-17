import 'dart:typed_data';

import 'package:adi2_remote/analyzer/analyzer_multichannel.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('all loopback targets and taps at two and six capture channels', () {
    for (final channels in [2, 6]) {
      for (var line = 0; line <= 9; line++) {
        for (var phones = 0; phones <= 9; phones++) {
          final routes = resolveCapturePairs(channels, {3: line, 9: phones});
          for (var pair = 0; pair < channels ~/ 2; pair++) {
            final owners = {3: line, 9: phones}.entries
                .where((e) => e.value > 0 && (e.value - 1) ~/ 3 == pair)
                .toList();
            final route = routes.where((r) => r.index == pair).firstOrNull;
            if (owners.length > 1) {
              expect(route, isNull, reason: '$channels / $line / $phones');
            } else if (owners.isEmpty) {
              expect(route!.output, isNull);
              expect(route.source, ['Analog In', 'AES In', 'SPDIF In'][pair]);
            } else {
              expect(route!.output, owners.single.key);
              expect(route.tap, 1 + (owners.single.value - 1) % 3);
            }
          }
          expect(routes.length, lessThanOrEqualTo(channels ~/ 2));
        }
      }
    }
    expect(resolveCapturePairs(6, {3: null, 9: 0}), isEmpty);
    expect(resolveCapturePairs(6, {3: 10, 9: 0}), isEmpty);
    expect(resolveCapturePairs(4, {3: 0, 9: 0}), isEmpty);
  });

  test(
    'eight-channel capture preserves PCM and meters without guessing input 7/8',
    () {
      expect(captureChannelCount(8), 8);
      final pcm = List<double>.generate(1600 * 8, (i) => (i % 8 + 1) / 10);
      expect(captureStereoPair(pcm.take(8).toList(), 8, 3), [.7, .8]);
      final bank = CapturePairMeters()..add(pcm, 48000, 8);
      expect(bank.frames.keys, [0, 1, 2, 3]);
      final restored = decodeCapturePairMeters(
        encodeCapturePairMeters(bank.frames),
        8,
        48000,
        .1,
      );
      expect(restored[3]!.peak.first, closeTo(amplitudeDb(.7), .051));
      expect(resolveCapturePairs(8, {3: 0, 9: 0}).map((r) => r.source), [
        'Analog In',
        'AES In',
        'SPDIF In',
      ]);
      final sources = parsePactlShort(
        '1 alsa_input.usb-RME_ADI-2-Pro-00.capture module-alsa-card.c float32le 8ch 48000Hz RUNNING',
      );
      expect(sources.single.channels, 8);
    },
  );

  test('output correction adds volume, Dim and optional six dB once', () {
    for (final volume in [-90.0, -30.0, 0.0, 6.0]) {
      for (final tap in [1, 2, 3]) {
        for (final dim in [false, true]) {
          expect(
            captureOutputGain(volume, tap, dim: dim),
            volume + (tap == 3 ? 6 : 0) - (dim ? 20 : 0),
          );
        }
      }
    }
  });

  test('interleaved PCM meters remain independent and skip every spectrum', () {
    final pcm = List<double>.generate(
      4800 * 6,
      (i) => [.1, .2, .3, .4, .5, .6][i % 6],
    );
    final bank = CapturePairMeters()..add(pcm, 48000, 6);
    expect(bank.frames.keys, [0, 1, 2]);
    for (var pair = 0; pair < 3; pair++) {
      final f = bank.frames[pair]!;
      expect(f.spectrum, isEmpty);
      expect(f.bandLevels, isEmpty);
      for (var ch = 0; ch < 2; ch++) {
        final db = amplitudeDb((pair * 2 + ch + 1) / 10);
        expect(f.peak[ch], closeTo(db, .001));
        expect(f.rms[ch], closeTo(db, .001));
      }
    }
    bank.add(List.filled(1600, 0), 48000, 2);
    expect(bank.frames.keys, [0]);
    expect(captureStereoPair([1, 2, 3, 4, 5, 6], 6, 2), [5, 6]);
    expect(() => captureStereoPair([1, 2, 3], 6, 0), throwsFormatException);
  });

  test('optional pair-meter extension roundtrips; absent means legacy 1/2', () {
    final bank = CapturePairMeters()
      ..add(List<double>.generate(4800 * 6, (i) => (i % 6 + 1) / 10), 48000, 6);
    final wire = encodeCapturePairMeters(bank.frames);
    final restored = decodeCapturePairMeters(wire, 6, 48000, .1);
    expect(restored.keys, [0, 1, 2]);
    for (var pair = 0; pair < 3; pair++) {
      expect(
        restored[pair]!.peak.first,
        closeTo(bank.frames[pair]!.peak.first, .051),
      );
    }
    expect(captureChannelCount(null), 2);
    expect(decodeCapturePairMeters(null, 2, 48000, .1), isEmpty);
    expect(
      () => decodeCapturePairMeters(wire, 2, 48000, .1),
      throwsFormatException,
    );
    expect(
      () => decodeCapturePairMeters({'3': wire['0']}, 6, 48000, .1),
      throwsFormatException,
    );
    expect(() => captureChannelCount(4), throwsFormatException);
  });

  test('Linux discovers six channels, retains whole frames across byte splits and paces all pairs', () {
    expect(
      parsePactlJson(
        '[{"name":"ADI-2","sample_specification":"float32le 6ch 96000Hz"}]',
      ).single.channels,
      6,
    );
    expect(
      parsePactlShort(
        '2 RME_ADI-2 module-alsa-card.c float32le 6ch 48000Hz RUNNING',
      ).single.channels,
      6,
    );
    final data = ByteData(12 * 4);
    for (var i = 0; i < 12; i++) {
      data.setFloat32(i * 4, i.toDouble(), Endian.little);
    }
    final bytes = data.buffer.asUint8List();
    final decoder = LinuxFloat32StereoDecoder(6);
    expect(decoder.add(bytes.sublist(0, 23)), isEmpty);
    expect(decoder.add(bytes.sublist(23, 29)), [0, 1, 2, 3, 4, 5]);
    expect(decoder.add(bytes.sublist(29)), [6, 7, 8, 9, 10, 11]);
    final pacer = LinuxPcmPacer(48000, 6);
    pacer.add(List.generate(48000 * 6, (i) => i.toDouble()));
    expect(pacer.bufferedSamples, 12000 * 6);
    expect(pacer.droppedSamples, 36000 * 6);
    final packet = pacer.take(const Duration(milliseconds: 10));
    expect(packet.length, 480 * 6);
    expect(packet.first, 36000 * 6);
    expect(packet.length % 6, 0);
  });
}
