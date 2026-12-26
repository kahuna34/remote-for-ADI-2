import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:flutter_test/flutter_test.dart';

import 'linux_capture_round71_test.dart' show Recorder;

void main() {
  for (final (deviceOnly, forced, expected) in [
    (true, 0, 48000),
    (true, 96000, 96000),
    (false, 0, 44100),
  ]) {
    test(
      'capture uses ${deviceOnly ? 'system' : 'hardware'} rate, global force=$forced',
      () async {
        final recorders = <Recorder>[];
        final arguments = <List<String>>[];
        final capture = LinuxAnalyzerCapture(
          deviceName: 'ADI-2 DAC (12345678)',
          useSystemRate: () => deviceOnly,
          listCards: () async => [2],
          readFile: (path) async => path.endsWith('stream0')
              ? 'ADI-2 DAC (12345678)'
              : path.endsWith('hw_params')
              ? 'rate: 44100 (44100/1)'
              : '',
          readDmi: (_) async => 'Test Linux',
          run: (command, args) async => ProcessResult(
            1,
            0,
            command == 'pw-metadata'
                ? "key:'clock.rate' value:'48000'\nkey:'clock.force-rate' value:'$forced'"
                : args.contains('sources')
                ? jsonEncode([
                    {
                      'name': 'alsa_input.usb-ADI_2_DAC_12345678',
                      'description': 'ADI-2 DAC (12345678)',
                      'sample_specification': 'float32le 2ch 48000Hz',
                      'properties': {'alsa.card': '2'},
                    },
                  ])
                : '',
            '',
          ),
          startProcess: (_, args) async {
            arguments.add(args);
            final recorder = Recorder();
            recorders.add(recorder);
            return recorder;
          },
        );
        try {
          await capture.start();
          expect(arguments.single, contains('--rate=$expected'));
          expect(arguments.single.where((arg) => arg.startsWith('--device=')), [
            '--device=alsa_input.usb-ADI_2_DAC_12345678',
          ]);
        } finally {
          await capture.dispose();
          expect(recorders.every((r) => r.exited.isCompleted), true);
        }
      },
    );
  }
  test(
    'unknown system rate refuses capture instead of using the DAC rate',
    () async {
      var started = false;
      final capture = LinuxAnalyzerCapture(
        deviceName: 'ADI-2 DAC (12345678)',
        useSystemRate: () => true,
        listCards: () async => [],
        readDmi: (_) async => 'Test Linux',
        run: (command, args) async => ProcessResult(
          1,
          0,
          command == 'pactl'
              ? jsonEncode([
                  {'name': 'ADI-2 DAC (12345678)', 'properties': {}},
                ])
              : '',
          '',
        ),
        startProcess: (_, _) async {
          started = true;
          return Recorder();
        },
      );
      try {
        await capture.start();
        expect(started, false);
      } finally {
        await capture.dispose();
      }
    },
  );
}
