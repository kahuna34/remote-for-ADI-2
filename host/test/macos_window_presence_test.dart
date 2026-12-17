import 'dart:io';

import 'package:adi2_host/desktop_activation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Every macOS window presents through the same activation channel',
    () async {
      const channel = MethodChannel('adi2/host_window');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await DesktopActivation.present();
      await DesktopActivation.hide();
      expect(calls.map((call) => call.method), ['present', 'hide']);
      expect(calls.first.arguments, isNull);
    },
    skip: !Platform.isMacOS,
  );

  test(
    'Native window presence changes Dock policy and keeps the last window',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'host_window_test_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final executable = '${directory.path}/window_presence_test';
      final compiled = await Process.run('xcrun', [
        'swiftc',
        '-module-cache-path',
        '${directory.path}/cache',
        'macos/Runner/HostWindowPresence.swift',
        'test/native/window_presence_test.swift',
        '-o',
        executable,
      ]);
      expect(
        compiled.exitCode,
        0,
        reason: '${compiled.stdout}\n${compiled.stderr}',
      );
      final checked = await Process.run(executable, []);
      expect(
        checked.exitCode,
        0,
        reason: '${checked.stdout}\n${checked.stderr}',
      );
      expect(checked.stdout, contains('Window presence checks passed'));
    },
    skip: !Platform.isMacOS,
  );
}
