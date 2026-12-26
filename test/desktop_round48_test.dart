import 'dart:io';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/easy/easy_layout.dart';
import 'package:adi2_remote/ui/easy_mode_editor.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/ui/param_tile.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_pump.dart';
import 'support/desktop_typography.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {}
}

class _Controller extends Adi2Controller {
  _Controller(this.deviceVariant)
    : values = offlineDefaults(deviceVariant),
      super(host: _Host()) {
    state = ConnState.connected;
    selectedOutput = Adi2Addr.line;
    status = Adi2Status(List.filled(13, 0)..[9] = 2);
    values[Adi2Addr.device << 8 | 8] = 1;
  }
  final Adi2Variant deviceVariant;
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  @override
  bool get viaHost => true;
  @override
  bool get embeddedHost => true;
  @override
  bool get hasEss => deviceVariant.isPro4;
  @override
  Adi2Variant get variant => deviceVariant;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int? confirmedValue(int address, int index) => value(address, index);
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  int? eqValue(int address, int index) => value(address, index);
  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    values[address << 8 | index] = raw;
    notifyListeners();
  }

  @override
  void setEq(int address, int index, int raw) => set(address, index, raw);
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  Finder key(String name) => find.byKey(ValueKey(name));
  late Directory directory;

  setUpAll(loadDesktopFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round_48_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await directory.delete(recursive: true);
  });

  Future<_Controller> show(
    WidgetTester tester,
    Adi2Variant variant,
    Size size,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final c = _Controller(variant);
    final np = NowPlaying(hostOnly: true);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      np.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        builder: (context, child) =>
            DesktopCompactScale(preferDesktop: true, child: child!),
        home: Scaffold(
          body: HomePage(ctrl: c, np: np, updatesReady: false),
        ),
      ),
    );
    await pumpDesktopIo(tester);
    return c;
  }

  for (final variant in Adi2Variant.values) {
    test('Round 48 ${variant.name}: source options match physical outputs', () {
      final c = _Controller(variant);
      addTearDown(c.dispose);
      for (final mode in <int?>[null, 0, 1, 2, 3, 4, 5]) {
        c.status = mode == null
            ? null
            : Adi2Status(List.filled(13, 0)..[9] = mode);
        for (final address in Adi2Controller.volumeAddresses) {
          final def = c.outputSourceDefinitionFor(address);
          expect(
            def.options!.contains('ADAT 3/4'),
            variant == Adi2Variant.pro4ex &&
                address == Adi2Addr.ph34 &&
                mode != 5,
          );
          expect(def.options, hasLength(def.max + 1));
          if (variant.isDac) {
            expect(def.options, [
              'Auto',
              'SPDIF coax',
              'Optical',
              'USB',
              'USB (Rec coax)',
              'USB (Rec opt.)',
            ]);
          }
        }
      }
    });

    for (final size in [const Size(1440, 900), const Size(640, 560)]) {
      testWidgets('Round 48 ${variant.name}: host source menus at $size', (
        tester,
      ) async {
        final c = await show(tester, variant, size);
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          if (variant == Adi2Variant.pro4ex) {
            c.values[Adi2Addr.line << 8 | OutIdx.source] = 6;
            c.notifyListeners();
          }
          for (final page in ['overview', 'outputs']) {
            await tester.tap(key('desktop-nav-$page'));
            await pumpDesktopIo(tester);
            if (variant == Adi2Variant.pro4ex) {
              expect(
                tester
                    .widget<Text>(
                      key('desktop-channel-source-${Adi2Addr.line}'),
                    )
                    .data,
                contains('ADAT 3/4'),
              );
              expect(
                tester
                    .widget<Text>(
                      key('desktop-channel-source-${Adi2Addr.ph12}'),
                    )
                    .data,
                contains('ADAT 3/4'),
              );
            }
            for (final address in [
              Adi2Addr.line,
              if (variant.isDac) Adi2Addr.ph12,
              Adi2Addr.ph34,
            ]) {
              await tester.tap(key('desktop-channel-$address'));
              await tester.pumpAndSettle();
              await tester.tap(key('desktop-choice-$address-${OutIdx.source}'));
              await tester.pumpAndSettle();
              expect(
                key('desktop-source-option-$address-6'),
                variant == Adi2Variant.pro4ex && address == Adi2Addr.ph34
                    ? findsOneWidget
                    : findsNothing,
              );
              if (variant == Adi2Variant.pro4ex && address == Adi2Addr.ph34) {
                final option = key('desktop-source-option-$address-6');
                expect(
                  tester.widget<OutlinedButton>(option).onPressed,
                  isNotNull,
                );
                await tester.tap(option);
                await tester.pumpAndSettle();
                expect(c.writes.last, (address, OutIdx.source, 6));
              }
              if (variant.isDac && address == Adi2Addr.ph12) {
                final lineSource = c.value(Adi2Addr.line, OutIdx.source);
                final option = key('desktop-source-option-$address-2');
                expect(
                  tester.widget<OutlinedButton>(option).onPressed,
                  isNotNull,
                );
                c.writes.clear();
                await tester.tap(option);
                await tester.pumpAndSettle();
                expect(c.writes, [(address, OutIdx.source, 2)]);
                expect(c.value(Adi2Addr.line, OutIdx.source), lineSource);
              }
              final popup = tester.getRect(key('desktop-popup'));
              expect(popup.left, greaterThanOrEqualTo(0));
              expect(popup.top, greaterThanOrEqualTo(0));
              expect(popup.right, lessThanOrEqualTo(size.width));
              expect(popup.bottom, lessThanOrEqualTo(size.height));
              Navigator.of(tester.element(key('desktop-popup'))).pop();
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
            }
            expect(
              key('desktop-choice-${Adi2Addr.ph12}-${OutIdx.source}'),
              variant.isDac ? findsOneWidget : findsNothing,
            );
          }
        }
      }, variant: desktop);
    }
  }

  for (final desktopControl in [false, true]) {
    for (final buttons in [false, true]) {
      testWidgets(
        'Round 48: parameter source readback with desktop=$desktopControl buttons=$buttons',
        (tester) async {
          final c = _Controller(Adi2Variant.pro4ex);
          addTearDown(c.dispose);
          c.status = null;
          c.values[Adi2Addr.line << 8 | OutIdx.source] = 6;
          for (final address in [Adi2Addr.line, Adi2Addr.ph34]) {
            c.values[address << 8 | OutIdx.source] = 6;
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(),
                home: Scaffold(
                  body: ParamTile(
                    ctrl: c,
                    address: address,
                    // A stale caller definition must not leak ADAT into Line choices.
                    def: c.outputSourceDefinitionFor(Adi2Addr.ph34),
                    desktop: desktopControl,
                    choiceButtons: buttons,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            if (desktopControl) {
              final items = buttons
                  ? tester
                        .widget<DesktopSelection<int>>(
                          find.byType(DesktopSelection<int>),
                        )
                        .items
                  : tester
                        .widget<DesktopDropdown<int>>(
                          find.byType(DesktopDropdown<int>),
                        )
                        .items;
              expect(items.any((i) => i.value == 6), address == Adi2Addr.ph34);
            } else {
              final choices = tester.widget<ParamChoices>(
                find.byType(ParamChoices),
              );
              expect(
                choices.labels.contains('ADAT 3/4'),
                address == Adi2Addr.ph34,
              );
              expect(choices.selected, 6);
            }
            expect(find.text('ADAT 3/4'), findsWidgets);
            expect(tester.takeException(), isNull);
          }
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }
  }

  testWidgets(
    'Round 48: app output source picker keeps ADAT only on Phones 3/4',
    (tester) async {
      final c = _Controller(Adi2Variant.pro4ex);
      addTearDown(c.dispose);
      c.status = null;
      for (final address in [Adi2Addr.line, Adi2Addr.ph34]) {
        c.selectedOutput = address;
        c.values[address << 8 | OutIdx.source] = 6;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: OutputsPage(key: ValueKey(address), ctrl: c),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final tile = find
            .ancestor(
              of: find.descendant(
                of: key('output-tiles'),
                matching: find.text(tr('Quelle')),
              ),
              matching: find.byType(InkWell),
            )
            .first;
        expect(
          find.descendant(of: tile, matching: find.text('ADAT 3/4')),
          findsOneWidget,
        );
        await tester.tap(tile);
        await tester.pumpAndSettle();
        final choices = tester.widget<ParamChoices>(find.byType(ParamChoices));
        expect(choices.labels.contains('ADAT 3/4'), address == Adi2Addr.ph34);
        expect(find.text('ADAT 3/4'), findsWidgets);
        Navigator.of(tester.element(find.byType(ParamChoices))).pop();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
  for (final initialOutput in [Adi2Addr.line, Adi2Addr.ph34]) {
    testWidgets(
      'Round 48: editor handles saved source 6 on output $initialOutput',
      (tester) async {
        final c = _Controller(Adi2Variant.pro4ex);
        addTearDown(c.dispose);
        c.status = null;
        await AppSettings.instance.setEasyLayout(
          c.variant,
          EasyLayout(
            tiles: [
              EasyTile(
                type: EasyTileType.sourceDirect,
                output: initialOutput,
                param: 6,
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: EasyModeEditor(ctrl: c),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(key('easy-edit-0'));
        await tester.tap(key('easy-edit-0'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final output in [Adi2Addr.ph34, Adi2Addr.line, Adi2Addr.ph34]) {
          await tester.ensureVisible(key('easy-output'));
          await tester.tap(key('easy-output'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.text(output == Adi2Addr.line ? 'Line Out' : 'Phones 3/4').last,
          );
          await tester.pumpAndSettle();
          final dropdown = tester.widget<DropdownButton<int>>(
            find.descendant(
              of: key('easy-param'),
              matching: find.byType(DropdownButton<int>),
            ),
          );
          expect(
            dropdown.items!.any((item) => item.value == 6),
            output == Adi2Addr.ph34,
          );
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
