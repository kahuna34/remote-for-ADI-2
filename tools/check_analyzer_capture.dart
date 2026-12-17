// Hardware-free Linux capture checks, runnable without Flutter.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/analyzer/linux_capture.dart';

void check(bool value, String message) {
  if (!value) throw StateError(message);
}

class _Process implements Process {
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  final exited = Completer<int>();
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!exited.isCompleted) {
      exited.complete(0);
      unawaited(output.close());
      unawaited(errors.close());
    }
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> main() async {
  final rows = [
    for (final (name, serial, channels) in [
      ('ADI-2 Pro', '99000001', 6),
      ('ADI-2 DAC', '99000002', 2),
      ('ADI-2/4 Pro EX', '99000003', 8),
      ('ADI-2 Pro', '99000004', 6),
    ])
      {
        'name': '$name-$serial',
        'description': name,
        'sample_specification': 'float32le ${channels}ch 48000Hz',
        'properties': {'device.serial': 'RME_$serial'},
      },
  ];
  final sources = parsePactlJson(jsonEncode(rows));
  for (var i = 0; i < sources.length; i++) {
    final target = '${sources[i].description} (9900000${i + 1})';
    check(
      selectLinuxAudioSources(sources.reversed.toList(), target).single ==
          sources[i],
      'Serial selection',
    );
  }
  check(
    selectLinuxAudioSources(sources, 'ADI-2 Pro').length == 2,
    'Equal models remain ambiguous',
  );
  check(
    selectLinuxAudioSources(sources, 'ADI-2 Pro (99000009)').isEmpty,
    'Missing serial',
  );
  const anonymous = LinuxAudioSource('ADI2_Pro', 'ADI-2 Pro', 48000, {});
  check(
    selectLinuxAudioSources([
          anonymous,
          ...sources,
        ], 'ADI-2 Pro (99000001)').single ==
        sources[0],
    'Serial outranks model',
  );
  const alsa = LinuxAudioSource('ADI2_Pro', 'ADI-2 Pro', 48000, {
    'alsa.long_card_name': 'RME ADI-2 Pro (99000004)',
  });
  check(
    selectLinuxAudioSources([
          sources[0],
          alsa,
        ], 'ADI-2 Pro (99000004)').single ==
        alsa,
    'ALSA card serial',
  );

  // Each window starts a recorder for its own physical source, including
  // equal models. Ambiguous/missing routes never launch a recording process.
  for (final target in [
    'ADI-2 Pro (99000001)',
    'ADI-2 Pro (99000004)',
    'ADI-2 Pro',
    'ADI-2 Pro (99000009)',
  ]) {
    var starts = 0;
    final received = <Map<String, dynamic>>[];
    final capture = LinuxAnalyzerCapture(
      deviceName: target,
      readDmi: (_) async => 'Test host',
      run: (_, _) async => ProcessResult(1, 0, jsonEncode(rows), ''),
      startProcess: (command, args) async {
        starts++;
        check(command == 'parec', 'Recorder command');
        final serial = RegExp(r'\((\d+)\)').firstMatch(target)!.group(1);
        check(
          args.contains('--device=ADI-2 Pro-$serial'),
          'Physical recorder device',
        );
        return _Process();
      },
    );
    final sub = capture.events.listen(received.add);
    await capture.start();
    await Future<void>.delayed(Duration.zero);
    if (target == 'ADI-2 Pro') {
      check(
        starts == 0 &&
            received.single['status'] == 'analyzer_capture_ambiguous',
        'Ambiguous route error',
      );
    } else if (target.endsWith('(99000009)')) {
      check(
        starts == 0 && received.single['status'] == 'usbUnavailable',
        'Unavailable route error',
      );
    } else {
      check(starts == 1, 'One recorder per device');
    }
    await capture.dispose();
    await sub.cancel();
  }
  stdout.writeln(
    'OK: Linux mixed/equal models, USB/ALSA serials, recorder targets and explicit ambiguity.',
  );
}
