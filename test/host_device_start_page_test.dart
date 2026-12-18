import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/host_device_start_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/desktop_typography.dart';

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
  setUpAll(loadDesktopFonts);
  for (final desktop in [false, true]) {
    for (final size in [
      const Size(320, 240),
      const Size(360, 800),
      const Size(1440, 900),
    ]) {
      testWidgets('browser cards desktop=$desktop size=$size wait for a tap', (
        tester,
      ) async {
        final host = _Host()
          ..devices = const [
            HostDevice(id: 'dac', label: 'ADI-2 DAC ...02'),
            HostDevice(id: 'pro', label: 'ADI-2/4 Pro SE ...01'),
            HostDevice(
              id: 'absent',
              label: 'ADI-2 Pro ...03',
              connected: false,
            ),
          ];
        addTearDown(host.dispose);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: HostDeviceStartPage(host: host, desktop: desktop),
          ),
        );
        expect(find.text(tr('Gerät wählen')), findsOneWidget);
        expect(find.text('ADI-2 DAC ...02'), findsOneWidget);
        expect(find.text('ADI-2/4 Pro SE ...01'), findsOneWidget);
        expect(find.text(tr('Verbunden')), findsNWidgets(2));
        expect(find.text(tr('Getrennt')), findsOneWidget);
        expect(host.choice, isNull);
        expect(tester.takeException(), isNull);
        final missing = find.byKey(const ValueKey('host-device-card-absent'));
        await tester.ensureVisible(missing);
        await tester.tap(missing);
        await tester.pumpAndSettle();
        expect(host.choice, isNull);
        final card = find.byKey(const ValueKey('host-device-card-pro'));
        await tester.ensureVisible(card);
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(host.choice, 'pro');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
