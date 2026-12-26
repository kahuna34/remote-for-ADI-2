import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:adi2_host/linux_audio_rate.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeAudioSystem implements LinuxAudioSystem {
  final tools = {
    'pactl',
    'pw-cli',
    'pw-metadata',
    'pipewire',
    'pulseaudio',
    'systemctl',
    'pgrep',
    'jackd',
  };
  final files = <String, String>{
    '/proc/asound/card2/stream0': 'RME ADI-2 DAC (12345678) at usb\nCapture:\n Rates: 44100, 48000, 96000\n',
    '/sys/class/sound/card2/device/serial': '12345678',
  };
  final commands = <String>[];
  final probes = <String>[];
  int forceRate = 0;
  bool deviceMode = false, captureRunning = false, directCapture = false;
  String? failNext;
  final events = <String>[];
  final suspended = <int>{};
  void enableDeviceRate({bool recording = true}) {
    deviceMode = true;
    captureRunning = recording;
    tools.add('pw-dump');
    core = 'cookie: 111';
    nodes = [dacNode(20, true), dacNode(21, false)];
  }

  Map<String, dynamic> dacNode(
    int id,
    bool capture, {
    int card = 2,
    String unit = '12345678',
  }) => {
    'id': id,
    'type': 'PipeWire:Interface:Node',
    'info': {
      'state': 'idle',
      'props': {
        'node.name':
            'alsa_${capture ? 'input' : 'output'}.usb-ADI_2_DAC_$unit.analog-stereo',
        'api.alsa.pcm.card': card,
        'alsa.card_name': 'ADI-2 DAC ($unit)',
        'device.serial': 'ABCDEF012345',
      },
      'params': {
        'Props': [
          {
            'params': ['other.param', true, 'audio.rate', 0],
          },
        ],
      },
    },
  };
  int nodeRate(int id) =>
      ((nodes.firstWhere((n) => n['id'] == id)['info']['params']['Props']
                          as List)
                      .single['params']
                  as List)
              .last
          as int;
  void setNodeRate(int id, int value) {
    final params =
        (nodes.firstWhere((n) => n['id'] == id)['info']['params']['Props']
                    as List)
                .single['params']
            as List;
    params[params.indexOf('audio.rate') + 1] = value;
  }

  void client(
    String name, {
    int id = 80,
    int dac = 21,
    String state = 'running',
    int pid = 123,
    bool monitor = false,
  }) {
    nodes.add({
      'id': id,
      'type': 'PipeWire:Interface:Node',
      'info': {
        'state': state,
        'props': {'application.name': name, 'application.process.id': '$pid'},
      },
    });
    nodes.add({
      'id': id + 100,
      'type': 'PipeWire:Interface:Link',
      'info': {
        'output-node-id': monitor ? dac : id,
        'input-node-id': monitor ? id : dac,
      },
    });
  }

  void stopRecording() {
    events.add('stop');
    captureRunning = false;
  }

  void startRecording() {
    events.add('start');
    captureRunning = true;
    for (final n in nodes.where(
      (n) => n['type'] == 'PipeWire:Interface:Node',
    )) {
      if (n['id'] == 20) n['info']['state'] = 'running';
    }
  }

  List<Map<String, dynamic>> sinkInputs = [], sourceOutputs = [], nodes = [];
  String cliNodes = '';
  bool failInspection = false, noJson = false;
  void Function(String)? onProbe;
  String info =
      'Server Name: PulseAudio (on PipeWire 1.6.2)\nServer Version: 15.0';
  String core = '', pipewireVersion = '1.6.2', pulseVersion = '16.1';
  bool jack = false, changeWorks = true, failCommand = false;
  int? rate = 48000;
  List<int> cardNumbers = [2];
  Completer<void>? blocked;
  @override
  Future<bool> hasTool(String command) async => tools.contains(command);
  @override
  Future<String> read(String path) async {
    if (deviceMode && path == '/proc/asound/card2/pcm0p/sub0/hw_params') {
      return files[path] ?? 'closed';
    }
    if (deviceMode &&
        path == '/proc/asound/card2/pcm0c/sub0/hw_params' &&
        !captureRunning &&
        !directCapture) {
      return 'closed';
    }
    if (path == '/proc/asound/card2/pcm0c/sub0/hw_params') {
      return rate == null ? 'closed' : 'rate: $rate (44100/1)\n';
    }
    return files[path] ?? '';
  }

  @override
  Future<void> write(String path, String content) async {
    files[path] = content;
  }

  @override
  Future<void> remove(String path) async {
    files.remove(path);
  }

  @override
  Future<List<int>> cards() async => cardNumbers;
  @override
  Future<ProcessResult> run(String command, List<String> args) async {
    expect(
      tools,
      contains(command),
      reason: 'Missing executables must not run',
    );
    final key = '$command ${args.join(' ')}';
    events.add(key);
    if (command == 'pactl' && args.contains('json') && noJson) {
      return ProcessResult(1, 1, '', 'JSON unsupported');
    }
    if (command == 'pactl' && args.first == 'list') {
      probes.add(key);
      onProbe?.call(key);
      if (failInspection) return ProcessResult(1, 1, '', 'failed');
      final rows = args.last == 'sink-inputs' ? sinkInputs : sourceOutputs;
      if (args.contains('short')) {
        return ProcessResult(
          1,
          0,
          [
            for (var i = 0; i < rows.length; i++)
              '$i\t2\t3\tprotocol-native.c\tfloat32le 2ch 48000Hz',
          ].join('\n'),
          '',
        );
      }
      final heading = args.last == 'sink-inputs'
          ? 'Sink Input'
          : 'Source Output';
      final text = StringBuffer();
      for (var i = 0; i < rows.length; i++) {
        text.writeln('$heading #$i\n\tCorked: no');
        for (final entry in (rows[i]['properties'] as Map).entries) {
          text.writeln('\t${entry.key} = "${entry.value}"');
        }
      }
      return ProcessResult(1, 0, '$text', '');
    }
    if (key == 'pw-metadata -n settings 0' ||
        key == 'pw-dump ' ||
        key == 'pw-cli ls Node' ||
        args.contains('json')) {
      probes.add(key);
      onProbe?.call(key);
      if (failInspection) return ProcessResult(1, 1, '', 'failed');
      if (key == 'pw-metadata -n settings 0') {
        return ProcessResult(
          1,
          0,
          "update: id:0 key:'clock.force-rate' value:'$forceRate' type:''",
          '',
        );
      }
      if (key == 'pw-cli ls Node') return ProcessResult(1, 0, cliNodes, '');
      final rows = command == 'pw-dump'
          ? nodes
          : args.last == 'sink-inputs'
          ? sinkInputs
          : sourceOutputs;
      return ProcessResult(1, 0, jsonEncode(rows), '');
    }
    if (key == 'pw-cli info 0') {
      probes.add(key);
      return ProcessResult(1, 0, core, '');
    }
    commands.add(key);
    if (command == 'pw-cli' && const ['s', 'c'].contains(args.first)) {
      if (failNext == args.first) {
        failNext = null;
        return ProcessResult(1, 1, '', 'failed');
      }
      if (failCommand) return ProcessResult(1, 1, '', 'failed');
      final id = int.parse(args[1]);
      if (args.first == 's') {
        final value = int.parse(
          RegExp(r'audio.rate" (\d+)').firstMatch(args.last)![1]!,
        );
        setNodeRate(id, value);
        suspended.clear();
      } else {
        suspended.add(id);
        nodes.firstWhere((n) => n['id'] == id)['info']['state'] = 'suspended';
        if (suspended.containsAll([20, 21]) && !captureRunning && changeWorks) {
          final target = nodeRate(20);
          if (nodeRate(21) == target) rate = target == 0 ? 48000 : target;
        }
      }
    }
    String out = '';
    switch (key) {
      case 'pactl info':
        out = info;
      case 'pipewire --version':
        out = 'pipewire $pipewireVersion';
      case 'pulseaudio --version':
        out = 'pulseaudio $pulseVersion';
      case 'pgrep -x jackd':
        out = jack ? '42' : '';
      case 'jackd --version':
        out = 'jackdmp version 1.9.22';
      case 'aplay --version':
        out = 'aplay: version 1.2.14';
      default:
        if (key.contains('clock.force-rate')) {
          await blocked?.future;
          if (failCommand) return ProcessResult(1, 1, '', 'failed');
          final target = int.parse(args.last);
          forceRate = target;
          if (changeWorks) rate = target == 0 ? 48000 : target;
        } else if (command == 'systemctl' || command == 'pulseaudio') {
          if (failCommand) return ProcessResult(1, 1, '', 'failed');
          if (changeWorks) {
            final config = files.values.join('\n');
            rate =
                int.tryParse(
                  RegExp(
                        r'(?:default.clock.rate =|default-sample-rate =) (\d+)',
                      ).allMatches(config).lastOrNull?[1] ??
                      '',
                ) ??
                48000;
          }
        }
    }
    return ProcessResult(1, 0, out, '');
  }
}
