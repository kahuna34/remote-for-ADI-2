import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setDesktopDesign(true);
  });

  testWidgets('Desktop text grows without changing ts or Compact', (
    tester,
  ) async {
    expect(ts(10).fontSize, 10);
    expect(ts(14).fontSize, 14);
    expect(dts(10).fontSize, desktopFontSize(10));
    expect(dts(14).fontSize, 17);
    expect(dts(10).fontSize, greaterThanOrEqualTo(12));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: const Scaffold(body: Text('Theme')),
      ),
    );
    expect(tester.takeException(), isNull);
    await AppSettings.instance.setDesktopDesign(false);
    expect(ts(10).fontSize, 10);
    expect(ts(14).fontSize, 14);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: const Scaffold(body: Text('Smart')),
      ),
    );
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets(
    'Desktop and Compact button themes animate in both directions',
    (tester) async {
      Future<void> show(bool desktop) async {
        await AppSettings.instance.setDesktopDesign(desktop);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: Column(
                children: [
                  OutlinedButton(
                    onPressed: () {},
                    child: const Text('Outlined'),
                  ),
                  ElevatedButton(
                    onPressed: () {},
                    child: const Text('Elevated'),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      void expectButtonText(bool desktop) {
        for (final label in ['Outlined', 'Elevated']) {
          final style = DefaultTextStyle.of(tester.element(find.text(label)))
              .style;
          expect(style.fontSize, desktop ? desktopFontSize(13) : 14);
          // dts(13) uses regular Archivo, including its variable weight axis.
          expect(style.fontWeight, desktop ? FontWeight.w400 : FontWeight.w500);
          expect(
            style.fontVariations,
            desktop
                ? const [FontVariation('wght', 400), FontVariation('wdth', 100)]
                : isNull,
          );
        }
      }

      await show(true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expectButtonText(true);
      for (final desktop in [false, true]) {
        await show(desktop);
        // Cover intermediate styles and the return to Material's defaults.
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 20));
          expect(tester.takeException(), isNull);
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectButtonText(desktop);
      }
    },
    variant: TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );

  Widget controls(ValueChanged<bool> change) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      designSwitch(
        key: const ValueKey('switch'),
        value: false,
        onChanged: change,
      ),
      designSwitchListTile(
        key: const ValueKey('tile'),
        title: const Text('Option'),
        subtitle: const Text('Status'),
        value: false,
        onChanged: change,
      ),
      designChoiceChip(
        key: const ValueKey('choice'),
        label: const Text('Choice'),
        selected: false,
        onSelected: change,
      ),
      designFilterChip(
        key: const ValueKey('filter'),
        label: const Text('Filter'),
        selected: false,
        onSelected: change,
      ),
      designActionChip(
        label: const Text('Action'),
        onPressed: () => change(true),
      ),
      designChip(label: const Text('Info')),
      TextButton(onPressed: () {}, child: const Text('Button')),
      FilledButton(onPressed: () {}, child: const Text('Filled')),
      OutlinedButton(onPressed: () {}, child: const Text('Outlined')),
    ],
  );

  testWidgets('Desktop popup controls are rectangular and preserve callbacks', (
    tester,
  ) async {
    final values = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDesktopPopup<void>(
                context: context,
                builder: (_) => controls(values.add),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byType(FilterChip), findsNothing);
    expect(find.byType(ActionChip), findsNothing);
    expect(find.byType(Chip), findsNothing);
    final popup = find.byKey(const ValueKey('desktop-popup'));
    final materials = tester.widgetList<Material>(
      find.descendant(of: popup, matching: find.byType(Material)),
    );
    for (final material in materials) {
      expect(material.shape, isNot(isA<StadiumBorder>()));
      expect(material.shape, isNot(isA<CircleBorder>()));
    }
    for (final key in ['switch', 'tile', 'choice', 'filter']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Action'));
    expect(values, [true, true, true, true, true]);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Compact retains original Material controls', (tester) async {
    await AppSettings.instance.setDesktopDesign(false);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: controls((_) {})),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsNWidgets(2));
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(find.byType(ChoiceChip), findsOneWidget);
    expect(find.byType(FilterChip), findsOneWidget);
    expect(find.byType(ActionChip), findsOneWidget);
    expect(find.byType(Chip), findsOneWidget);
    expect(find.byType(DesktopToggle), findsNothing);
    expect(ts(9).fontSize, 9);
    expect(tester.takeException(), isNull);
  }, variant: macOS);

  testWidgets('Canvas fitting preserves a minimum 12 px desktop label', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            height: 150,
            child: FittedBox(
              child: SizedBox(
                width: 400,
                height: 200,
                child: DesktopTextScale(
                  scale: .75,
                  child: Text('Readable', style: ts(9)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final paragraph = tester.renderObject<RenderParagraph>(
      find.text('Readable'),
    );
    final fontSize = (paragraph.text as TextSpan).style!.fontSize!;
    final actual =
        paragraph.textScaler.scale(fontSize) *
        paragraph.getTransformTo(null).getMaxScaleOnAxis();
    expect(actual, closeTo(12, .01));
    expect(tester.takeException(), isNull);
  }, variant: macOS);
}
