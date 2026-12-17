// Pure Dart checks for environments where Flutter/native builds run elsewhere.
import 'dart:typed_data';
import 'dart:io';

import 'package:adi2_remote/protocol/loopback_codec.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';

import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/analyzer_multichannel.dart';
import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

void main() {
  // Pro FS R v3.8 §§17.1–17.6 explicitly retain USB recording in every mode.
  for (final mode in [0, 1, 2, 3, 4, 5]) {
    check(usbRecordingInBasicMode(mode), 'USB recording in Basic Mode $mode');
  }
  for (final mode in [null, -1, 6, 7, 127]) {
    check(!usbRecordingInBasicMode(mode), 'Reject unknown Basic Mode $mode');
  }
  // Independent golden values from RME MIDI v1.2 and the supplied ODS table.
  for (final address in [Adi2Addr.line, Adi2Addr.ph34]) {
    for (var tap = 1; tap <= 3; tap++) {
      final raw = encodeLoopback(tap: tap, pair: 2, hasInput: true);
      check(raw == 6 + tap, 'USB 5/6 uses MIDI values 7/8/9');
      final bytes = encodeParam(Adi2Param(address, 17, raw));
      check(
        bytes[0] == (address == Adi2Addr.line ? 0x1c : 0x4c) &&
            bytes[1] == 0x20 &&
            bytes[2] == raw,
        'Loopback MIDI container',
      );
      final reply = decodeParam(bytes[0], bytes[1], bytes[2]);
      check(
        reply.address == address &&
            reply.index == 17 &&
            decodeLoopback(reply.value, hasInput: true) == (tap: tap, pair: 2),
        'USB 5/6 readback',
      );
    }
  }
  var combinations = 0;
  for (final channels in [2, 6]) {
    for (var line = 0; line <= 9; line++) {
      for (var phones = 0; phones <= 9; phones++) {
        final routes = resolveCapturePairs(channels, {3: line, 9: phones});
        for (var pair = 0; pair < channels ~/ 2; pair++) {
          final owners = {3: line, 9: phones}.entries
              .where((e) => e.value > 0 && (e.value - 1) ~/ 3 == pair)
              .toList();
          final r = routes.where((r) => r.index == pair).firstOrNull;
          check(
            owners.length > 1 ? r == null : r != null,
            'Route availability $channels/$line/$phones/$pair',
          );
          if (r != null) {
            check(r.output == owners.firstOrNull?.key, 'Route owner');
            check(
              r.tap == (owners.isEmpty ? 0 : 1 + (owners.single.value - 1) % 3),
              'Route tap',
            );
          }
        }
        combinations++;
      }
    }
  }
  check(resolveCapturePairs(6, {3: null, 9: 0}).isEmpty, 'Missing MIDI');
  for (final tap in [1, 2, 3]) {
    for (final dim in [false, true]) {
      check(
        captureOutputGain(-30, tap, dim: dim) ==
            -30 + (tap == 3 ? 6 : 0) - (dim ? 20 : 0),
        'Volume correction',
      );
    }
  }
  final pcm = List<double>.generate(4800 * 6, (i) => (i % 6 + 1) / 10);
  final bank = CapturePairMeters()..add(pcm, 48000, 6);
  check(bank.frames.length == 3, 'Three pair meters');
  final restored = decodeCapturePairMeters(
    encodeCapturePairMeters(bank.frames),
    6,
    48000,
    .1,
  );
  for (var pair = 0; pair < 3; pair++) {
    final f = bank.frames[pair]!;
    check(f.spectrum.isEmpty && f.bandLevels.isEmpty, 'Meter-only DSP');
    for (var ch = 0; ch < 2; ch++) {
      final db = amplitudeDb((pair * 2 + ch + 1) / 10);
      check((f.peak[ch] - db).abs() < .001, 'Independent peak');
      check((f.rms[ch] - db).abs() < .001, 'Independent RMS');
      check(
        (restored[pair]!.peak[ch] - db).abs() < .051,
        'Meter wire roundtrip',
      );
    }
  }
  for (var pair = 0; pair < 3; pair++) {
    final selected = AnalyzerDsp()
        .add(captureStereoPair(pcm, 6, pair), 48000)
        .last;
    for (final wire in [
      encodeHostAnalyzerFrame(selected),
      encodeHostAnalyzerFrameV2(selected),
    ]) {
      final decoded = decodeHostAnalyzerFrame({...wire, 'sampleRate': 48000});
      check(
        (decoded.peak.first - selected.peak.first).abs() <= .26,
        'v1/v2 compatibility',
      );
    }
  }
  check(captureChannelCount(null) == 2, 'Legacy default');
  check(decodeCapturePairMeters(null, 2, 48000, .1).isEmpty, 'Legacy meters');
  final data = ByteData(48);
  for (var i = 0; i < 12; i++) {
    data.setFloat32(i * 4, i.toDouble(), Endian.little);
  }
  final bytes = data.buffer.asUint8List();
  final decoder = LinuxFloat32StereoDecoder(6);
  check(decoder.add(bytes.sublist(0, 23)).isEmpty, 'Partial frame retained');
  check(decoder.add(bytes.sublist(23, 29)).length == 6, 'First whole frame');
  check(decoder.add(bytes.sublist(29)).first == 6, 'Next frame aligned');
  final pacer = LinuxPcmPacer(48000, 6)..add(pcm);
  check(
    pacer.take(const Duration(milliseconds: 10)).length == 480 * 6,
    'Six-channel pacing',
  );
  check(
    parsePactlJson(
          '[{"name":"ADI-2","sample_specification":"float32le 6ch 96000Hz"}]',
        ).single.channels ==
        6,
    'JSON channel discovery',
  );
  check(
    parsePactlShort('2 RME_ADI-2 module float32le 6ch 48000Hz RUNNING')
            .single
            .channels ==
        6,
    'Short channel discovery',
  );
  stdout.writeln(
    'OK: $combinations routing combinations, meter DSP, volume/-6 dB, v1/v2, Linux decoding/pacing.',
  );
}
