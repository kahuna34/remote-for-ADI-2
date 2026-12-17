import 'package:adi2_host/desktop_device_start_page.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/support/desktop_typography.dart';

void main() {
  setUpAll(loadDesktopFonts);
  for (final language in AppLanguage.values) {
    for (final size in [
      const Size(360, 300),
      const Size(640, 560),
      const Size(1100, 700),
      const Size(1440, 900),
    ]) {
      testWidgets('native chooser $language at $size', (tester) async {
        final previous = AppLang.instance.language;
        AppLang.instance.language = language;
        addTearDown(() => AppLang.instance.language = previous);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const devices = [
          HostDevice(id: 'a', label: 'ADI-2/4 Pro SE (99000001)'),
          HostDevice(id: 'b', label: 'ADI-2 DAC (99000002)'),
          HostDevice(id: 'c', label: 'ADI-2 Pro (99000003)', connected: false),
        ];
        var remember = false;
        final opened = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: StatefulBuilder(
              builder: (context, setState) => DesktopDeviceStartPage(
                devices: devices,
                remember: remember,
                onRemember: (value) => setState(() => remember = value),
                onSelect: opened.add,
              ),
            ),
          ),
        );
        expect(find.text(tr('Gerät wählen')), findsOneWidget);
        expect(find.text('ADI-2/4 Pro SE'), findsOneWidget);
        expect(find.text('99000001'), findsOneWidget);
        expect(find.text('...01'), findsNothing);
        for (final serial in ['99000001', '99000002', '99000003']) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.text(serial),
          );
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(
            paragraph.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(paragraph.size.width + .01),
          );
        }
        final a = find.byKey(const ValueKey('host-device-card-a'));
        final b = find.byKey(const ValueKey('host-device-card-b'));
        expect(tester.getSize(a), tester.getSize(b));
        if (size.width >= 640) {
          expect(tester.getTopLeft(a).dy, tester.getTopLeft(b).dy);
        }
        expect(find.text(tr('Verbunden')), findsNWidgets(2));
        expect(find.text(tr('Getrennt')), findsOneWidget);
        expect(opened, isEmpty);
        expect(
          tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
          isFalse,
        );
        expect(tester.takeException(), isNull);
        final rememberControl = find.byType(CheckboxListTile);
        await tester.ensureVisible(rememberControl);
        await tester.tap(rememberControl);
        await tester.pump();
        expect(remember, isTrue);
        expect(opened, isEmpty);
        final missing = find.byKey(const ValueKey('host-device-card-c'));
        await tester.ensureVisible(missing);
        await tester.tap(missing);
        expect(opened, isEmpty);
        final dac = find.byKey(const ValueKey('host-device-card-b'));
        await tester.ensureVisible(dac);
        await tester.tap(dac);
        expect(opened, ['b']);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'busy chooser rejects duplicate selection and preference changes',
    (tester) async {
      final selected = <String>[];
      final remembered = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: DesktopDeviceStartPage(
            devices: const [HostDevice(id: 'a', label: 'ADI-2 DAC (99000001)')],
            remember: false,
            busy: true,
            onRemember: remembered.add,
            onSelect: selected.add,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('host-device-card-a')));
      await tester.tap(find.byType(CheckboxListTile));
      expect(selected, isEmpty);
      expect(remembered, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
