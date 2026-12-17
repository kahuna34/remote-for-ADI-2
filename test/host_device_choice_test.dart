import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/ui/host_device_choice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  String? choice;
  @override
  void selectDevice(String id) {
    choice = id;
  }
}

void main() {
  for (final width in [360.0, 1440.0]) {
    testWidgets('phone/browser header selects a device at width $width', (
      tester,
    ) async {
      final host = _Host()
        ..selectedDevice = 'pro'
        ..devices = const [
          HostDevice(id: 'pro', label: 'ADI-2 Pro ...01'),
          HostDevice(id: 'dac', label: 'ADI-2 DAC ...02'),
        ];
      addTearDown(host.dispose);
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              title: const Text('ADI-2'),
              actions: [HostDeviceChoice(host: host)],
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('host-device-choice')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'ADI-2 DAC ...02'),
      );
      await tester.pumpAndSettle();
      expect(host.choice, 'dac');
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'single device and pinned local windows keep the existing header',
    (tester) async {
      final host = _Host()
        ..devices = const [HostDevice(id: 'a', label: 'ADI-2 Pro')];
      addTearDown(host.dispose);
      Future<void> show() =>
          tester.pumpWidget(MaterialApp(home: HostDeviceChoice(host: host)));
      await show();
      expect(find.byType(PopupMenuButton<String>), findsNothing);
      host.devices = const [
        HostDevice(id: 'a', label: 'ADI-2 Pro'),
        HostDevice(id: 'b', label: 'ADI-2 DAC'),
      ];
      host.credentials = const HostCredentials(
        HostEndpoint(
          id: 'local',
          name: 'Local',
          address: '127.0.0.1',
          port: 47321,
        ),
        'ui',
        'test-key',
        targetDevice: 'a',
      );
      await show();
      expect(find.byType(PopupMenuButton<String>), findsNothing);
    },
  );
}
