import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/eq/eq_preset_library.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/eq_preset_library_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<EqLibraryEntry> entries;
  setUpAll(() async => entries = await EqPresetLibrary.load());
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    AppLang.instance.language = AppLanguage.de;
  });

  test('Stabiler Schlüssel und Favoriten speichern/laden/entfernen', () async {
    final entry = entries.last;
    final key =
        '${entry.brand}|${entry.model}|${entry.variant}|${entry.target}';
    expect(entry.favoriteKey, key);
    await AppSettings.instance.toggleEqFavorite(key);
    expect(
      (await SharedPreferences.getInstance()).getStringList('eq_favorites'),
      [key],
    );
    await AppSettings.instance.load();
    expect(AppSettings.instance.eqFavorites, {key});
    await AppSettings.instance.toggleEqFavorite(key);
    await AppSettings.instance.load();
    expect(AppSettings.instance.eqFavorites, isEmpty);
  });

  Future<void> launch(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: buildTheme(), home: const EqPresetLibraryPage()),
    );
    // The cached asset future originates outside the widget test's fake clock.
    await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Stern markiert, Favorit oben ohne Dublette; Entfernen löscht Abschnitt',
    (tester) async {
      await launch(tester);
      expect(find.text('Favoriten'), findsNothing);
      final tile = find.byType(ListTile).at(1);
      final model = tester
          .widget<Text>(
            find.descendant(of: tile, matching: find.byType(Text)).first,
          )
          .data!;
      final star = find.descendant(of: tile, matching: find.byType(IconButton));
      expect(tester.getSize(star).shortestSide, greaterThanOrEqualTo(44));
      await tester.tap(star);
      await tester.pumpAndSettle();
      expect(find.text('Favoriten'), findsOneWidget);
      expect(
        (tester.widget<ListTile>(find.byType(ListTile).first).title! as Text)
            .data,
        model,
      );
      expect(find.byIcon(Icons.star), findsOneWidget);
      expect(tester.widget<Icon>(find.byIcon(Icons.star)).color, Palette.amber);
      expect(find.byTooltip('Aus Favoriten entfernen'), findsOneWidget);
      await tester.enterText(find.byType(TextField), model);
      await tester.pumpAndSettle();
      final expectedCount = entries
          .where((entry) => entry.matches(model))
          .length;
      expect(find.byType(ListTile), findsNWidgets(expectedCount));
      await tester.tap(find.byTooltip('Aus Favoriten entfernen'));
      await tester.pumpAndSettle();
      expect(find.text('Favoriten'), findsNothing);
      expect(find.byIcon(Icons.star), findsNothing);
    },
  );

  testWidgets(
    'Gespeicherte Favoriten oben; Suche filtert sie; unbekannter Schlüssel ignoriert',
    (tester) async {
      final favorite = entries.last;
      SharedPreferences.setMockInitialValues({
        'eq_favorites': [favorite.favoriteKey, 'missing|model||target'],
      });
      await AppSettings.instance.load();
      await launch(tester);
      expect(find.text('Favoriten'), findsOneWidget);
      expect(
        (tester.widget<ListTile>(find.byType(ListTile).first).title! as Text)
            .data,
        favorite.model,
      );
      await tester.enterText(find.byType(TextField), favorite.model);
      await tester.pumpAndSettle();
      expect(
        find.byType(ListTile),
        findsNWidgets(
          entries.where((entry) => entry.matches(favorite.model)).length,
        ),
      );
      expect(find.byIcon(Icons.star), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        'no matching preset 123456789',
      );
      await tester.pumpAndSettle();
      expect(find.text('Favoriten'), findsNothing);
      expect(find.byIcon(Icons.star), findsNothing);
      expect(find.text('Keine passenden Presets.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      SharedPreferences.setMockInitialValues({
        'eq_favorites': ['missing|model||target'],
      });
      await AppSettings.instance.load();
      await launch(tester);
      expect(find.text('Favoriten'), findsNothing);
      expect(find.byIcon(Icons.star), findsNothing);
      expect(
        (tester.widget<ListTile>(find.byType(ListTile).first).title! as Text)
            .data,
        entries.first.model,
      );
    },
  );
}
