import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/eq/eq_preset_library.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/app_settings_page.dart';
import 'package:adi2_remote/ui/desktop/desktop_licenses.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/eq_preset_library_page.dart';
import 'package:adi2_remote/ui/host_connect_page.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/header_content_picker.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/privacy_page.dart';
import 'package:adi2_remote/ui/protection_page.dart';
import 'package:adi2_remote/ui/safety_notice.dart';
import 'package:adi2_remote/ui/settings_catalog.dart';
import 'package:adi2_remote/ui/setup_wizard.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Controller extends Adi2Controller {
  bool embedded = true;
  final values = offlineDefaults(Adi2Variant.pro);
  @override
  Adi2Variant get variant => Adi2Variant.pro;
  @override
  bool get embeddedHost => embedded;
  @override
  bool get hostAvailable => true;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
}

class _Routes extends NavigatorObserver {
  final pushed = <Route<dynamic>>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      pushed.add(route);
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  late _Controller ctrl;
  late NowPlaying np;
  late AppLanguage language;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    language = AppLang.instance.language;
    AppLang.instance.language = AppLanguage.de;
    ctrl = _Controller();
    np = NowPlaying(hostOnly: true);
  });
  tearDown(() {
    ctrl.dispose();
    np.dispose();
    AppLang.instance.language = language;
  });

  Future<(_Routes, BuildContext)> harness(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
    final observer = _Routes();
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        navigatorObservers: [observer],
        home: Scaffold(
          body: Builder(
            builder: (ctx) {
              context = ctx;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return (observer, context);
  }

  void noScroll(WidgetTester tester, Finder root) {
    for (final state in tester.stateList<ScrollableState>(
      find.descendant(of: root, matching: find.byType(Scrollable)),
    )) {
      expect(
        state.position.maxScrollExtent,
        0,
        reason: 'Standard desktop content must fit',
      );
    }
    expect(tester.takeException(), isNull);
  }

  test('Every setting has explicit design ownership', () {
    final smart = settingsForDesign(desktop: false),
        desktop = settingsForDesign(desktop: true);
    expect(smart.toSet().union(desktop.toSet()), AppSetting.values.toSet());
    for (final setting in AppSetting.values) {
      expect(
        desktop.contains(setting),
        setting.audience != SettingsDesign.smart,
      );
      expect(
        smart.contains(setting),
        setting.audience != SettingsDesign.desktop,
      );
    }
    expect(desktop, isNot(contains(AppSetting.appearance)));
    expect(smart, contains(AppSetting.appearance));
  });

  for (final size in [const Size(1440, 900), const Size(1100, 700)]) {
    testWidgets('All desktop settings categories fit at $size', (tester) async {
      final (observer, context) = await harness(tester, size: size);
      showAppSettings(context, ctrl: ctrl, np: np);
      await tester.pumpAndSettle();
      expect(observer.pushed.last, isA<DialogRoute<void>>());
      expect(observer.pushed.whereType<PageRoute>().length, 1);
      expect(find.byType(AppSettingsPage), findsNothing);
      final root = find.byType(DesktopSettingsDialog);
      expect(
        find.descendant(of: root, matching: find.byType(Scaffold)),
        findsNothing,
      );
      for (final category in SettingsCategory.values) {
        await tester.tap(
          find.byKey(ValueKey('settings-category-${category.name}')),
        );
        await tester.pumpAndSettle();
        noScroll(tester, root);
        expect(find.byKey(const ValueKey('easy-open-editor')), findsNothing);
        expect(find.byType(HeaderContentPicker), findsNothing);
        expect(
          find.byKey(const ValueKey('linux-compact-setting')),
          findsNothing,
        );
      }
    }, variant: desktop);
  }

  testWidgets('Analyzer and protection popovers fit with active limit', (
    tester,
  ) async {
    final (_, context) = await harness(tester);
    final analyzer = AnalyzerController();
    addTearDown(analyzer.dispose);
    showAnalyzerSettings(context, analyzer, ctrl);
    await tester.pumpAndSettle();
    noScroll(tester, find.byKey(const ValueKey('desktop-popup')));
    expect(find.byWidgetPredicate((w) => w is DesktopDropdown), findsNothing);
    expect(find.byKey(const ValueKey('analyzer-player-setting')), findsNothing);
    Navigator.pop(tester.element(find.byKey(const ValueKey('desktop-popup'))));
    await tester.pumpAndSettle();
    final output = outputsFor(ctrl.variant).last;
    ctrl.setLimitDbu(output.address, -10);
    showProtection(context, ctrl, output);
    await tester.pumpAndSettle();
    noScroll(tester, find.byKey(const ValueKey('desktop-popup')));
    expect(find.byType(ProtectionContent), findsOneWidget);
    expect(find.byType(ProtectionPage), findsNothing);
  }, variant: desktop);

  for (final smart in [false, true]) {
    testWidgets(
      'Shared entry points use ${smart ? 'Smart pages' : 'desktop dialogs'}',
      (tester) async {
        await AppSettings.instance.setDesktopDesign(!smart);
        final (observer, context) = await harness(tester);
        showAppSettings(context, ctrl: ctrl, np: np);
        await tester.pumpAndSettle();
        expect(
          find.byType(AppSettingsPage),
          smart ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(const ValueKey('main-view-open-editor')),
          smart ? findsOneWidget : findsNothing,
        );
        Navigator.pop(context);
        await tester.pumpAndSettle();
        final left = <int, int>{
          for (final band in eqBands) ...{
            band.freqIdx: 1000,
            band.gainIdx: 0,
            band.qIdx: 10,
            if (band.typeIdx != null) band.typeIdx!: 0,
          },
        };
        final entry = EqLibraryEntry(
          brand: 'Test',
          model: 'Test',
          variant: '',
          target: 'Target',
          name: 'Preset',
          left: left,
          notes: [],
        );
        final builders = <WidgetBuilder>[
          (_) => HostConnectPage(ctrl: ctrl),
          (_) => SetupWizard(
            ctrl: ctrl,
            np: np,
            onDone: () => Navigator.pop(context),
          ),
          (_) => const PrivacyPage(),
          (_) => EqLibraryDetailPage(entry: entry),
        ];
        for (final builder in builders) {
          showDesignPage<void>(context: context, builder: builder);
          await tester.pumpAndSettle();
          if (smart) {
            expect(observer.pushed.last, isA<MaterialPageRoute<void>>());
            expect(find.byKey(const ValueKey('desktop-dialog')), findsNothing);
          } else {
            expect(observer.pushed.last, isA<DialogRoute<void>>());
            expect(
              find.byKey(const ValueKey('desktop-dialog')),
              findsOneWidget,
            );
          }
          expect(tester.takeException(), isNull);
          Navigator.pop(context);
          await tester.pumpAndSettle();
        }
        showSafetyNotice(context, requireAcceptance: false);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('desktop-dialog')),
          smart ? findsNothing : findsOneWidget,
        );
        await tester.tap(find.text('Schließen').last);
        await tester.pumpAndSettle();
        if (!smart) {
          showAppLicenses(context);
          await tester.pumpAndSettle();
          expect(find.byType(DesktopLicenses), findsOneWidget);
          expect(observer.pushed.last, isA<DialogRoute<void>>());
        }
      },
      variant: desktop,
    );
  }

  testWidgets(
    'Connect page opens shared desktop connection and settings dialogs',
    (tester) async {
      ctrl.embedded = false;
      await harness(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: ConnectPage(ctrl: ctrl, np: np),
        ),
      );
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();
      expect(find.byType(DesktopSettingsDialog), findsOneWidget);
      Navigator.pop(tester.element(find.byType(DesktopSettingsDialog)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Über Host verbinden'));
      await tester.pumpAndSettle();
      final page = find.byType(HostConnectPage);
      expect(ModalRoute.of(tester.element(page)), isA<DialogRoute<void>>());
      expect(
        find.descendant(of: page, matching: find.byType(Scaffold)),
        findsNothing,
      );
    },
    variant: desktop,
  );

  testWidgets('Setup host and privacy links remain desktop dialogs', (
    tester,
  ) async {
    final (observer, context) = await harness(tester);
    showDesignPage<void>(
      context: context,
      builder: (_) => SetupWizard(ctrl: ctrl, np: np, onDone: () {}),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Über Host verbinden'));
    await tester.pumpAndSettle();
    expect(observer.pushed.last, isA<DialogRoute<void>>());
    expect(find.byType(HostConnectPage), findsOneWidget);
    Navigator.pop(context);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Datenschutzerklärung'));
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyPage), findsOneWidget);
    expect(observer.pushed.last, isA<DialogRoute<void>>());
    expect(observer.pushed.whereType<PageRoute>().length, 1);
  }, variant: desktop);

  testWidgets(
    'Legal pages and license selection stay inside bounded desktop dialogs',
    (tester) async {
      final (observer, context) = await harness(tester);
      showAppSettings(context, ctrl: ctrl, np: np);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('settings-category-information')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Marken und Rechtliches'));
      await tester.pumpAndSettle();
      expect(observer.pushed.last, isA<DialogRoute<void>>());
      expect(find.byKey(const ValueKey('desktop-dialog')), findsNWidgets(2));
      await tester.tap(find.text('Open-Source-Lizenzen').last);
      await tester.pumpAndSettle();
      expect(find.byType(DesktopLicenses), findsOneWidget);
      expect(observer.pushed.whereType<PageRoute>().length, 1);
      expect(tester.takeException(), isNull);
    },
    variant: desktop,
  );

  testWidgets('Status shield opens ProtectionContent as desktop popover', (
    tester,
  ) async {
    await harness(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: StatusPage(ctrl: ctrl, desktop: true),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lautstärkeschutz'));
    await tester.pumpAndSettle();
    expect(find.byType(ProtectionContent), findsOneWidget);
    expect(find.byType(ProtectionPage), findsNothing);
    noScroll(tester, find.byKey(const ValueKey('desktop-popup')));
  }, variant: desktop);
}
