import 'support/desktop_typography.dart';

import 'dart:io';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/desktop_compact_scale.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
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
import 'package:adi2_remote/ui/desktop/desktop_loopback_flow.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/desktop_pump.dart';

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
    status = Adi2Status(List.filled(13, 0));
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

  final targets = <int, int>{};
  @override
  int? volumeTarget(int address) => targets[address];
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  Finder key(String name) => find.byKey(ValueKey(name));
  late Directory directory;

  setUpAll(() async {
    for (final family in ['Archivo', 'ArchivoNarrow']) {
      await (FontLoader(
        family,
      )..addFont(rootBundle.load('assets/fonts/$family.ttf'))).load();
    }
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setAutoFullscreenEq(false);
    AppLang.instance.language = AppLanguage.de;
    directory = await Directory.systemTemp.createTemp('desktop_round_43_');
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

  double scaleOf(WidgetTester tester, Finder finder) => tester
      .renderObject<RenderBox>(finder)
      .getTransformTo(null)
      .entry(1, 1)
      .abs();

  for (final variant in Adi2Variant.values) {
    for (final size in [const Size(1440, 900), const Size(640, 560)]) {
      testWidgets(
        'Round 43 ${variant.name}: inline equal dBu and balance inset at $size',
        (tester) async {
          final c = await show(tester, variant, size);
          for (final page in ['overview', 'outputs']) {
            await tester.tap(key('desktop-nav-$page'));
            await pumpDesktopIo(tester);
            for (final language in AppLanguage.values) {
              AppLang.instance.language = language;
              for (final dual in variant.isDac ? [true] : [true, false]) {
                c.values[Adi2Addr.device << 8 | 8] = dual ? 1 : 0;
                c.notifyListeners();
                await tester.pumpAndSettle();
                double? fontSize, paintedScale;
                Size? reservation;
                for (final output in outputsFor(variant)) {
                  final a = output.address;
                  final header = key('desktop-channel-header-$a');
                  final value = key('desktop-dbu-$a');
                  final title = find.descendant(
                    of: header,
                    matching: find.text(output.name),
                  );
                  final rect = tester.getRect(value);
                  expect(rect.top, closeTo(tester.getRect(title).top, .01));
                  expect(
                    rect.right,
                    closeTo(tester.getRect(header).right, .01),
                  );
                  final text = tester.widget<Text>(value);
                  fontSize ??= text.style!.fontSize;
                  paintedScale ??= scaleOf(tester, value);
                  reservation ??= tester.getSize(value);
                  expect(text.style!.fontSize, fontSize);
                  expect(text.style!.fontSize, desktopFontSize(11));
                  expect(text.style!.fontSize, lessThan(desktopFontSize(12)));
                  expect(scaleOf(tester, value), closeTo(paintedScale, .0001));
                  expect(tester.getSize(value), reservation);
                  expect(
                    find.descendant(
                      of: header,
                      matching: find.byType(FittedBox),
                    ),
                    findsNothing,
                  );
                  for (final finder in [value, title]) {
                    expectDesktopTextFits(
                      tester,
                      finder,
                      allowWrap:
                          finder == value &&
                          !variant.isDac &&
                          a == Adi2Addr.ph12 &&
                          !dual,
                    );
                    final bounds = tester.getRect(header).inflate(.01);
                    expect(
                      bounds.contains(tester.getRect(finder).topLeft),
                      isTrue,
                    );
                    expect(
                      bounds.contains(tester.getRect(finder).bottomRight),
                      isTrue,
                    );
                  }
                  final channel = key('desktop-channel-$a');
                  final slider = key('desktop-balance-$a-slider');
                  final channelBox = tester.renderObject<RenderBox>(channel);
                  final sliderBox = tester.renderObject<RenderBox>(slider);
                  final localBottom = channelBox
                      .globalToLocal(
                        sliderBox.localToGlobal(
                          Offset(0, sliderBox.size.height),
                        ),
                      )
                      .dy;
                  // Previously 4 px padding + 1 px border. Round 43 adds 6 px
                  // beneath the balance row without changing its hit target.
                  expect(
                    channelBox.size.height - localBottom,
                    closeTo(11, .01),
                  );
                  final bounds = tester.getRect(channel);
                  expect(bounds.left, greaterThanOrEqualTo(0));
                  expect(bounds.right, lessThanOrEqualTo(size.width + .01));
                  expect(bounds.bottom, lessThanOrEqualTo(size.height + .01));
                }
                expect(tester.takeException(), isNull);
              }
            }
          }
        },
        variant: desktop,
      );

      testWidgets(
        'Round 43 ${variant.name}: setup height goes to Options/Sound at $size',
        (tester) async {
          await show(tester, variant, size);
          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            await tester.pumpAndSettle();
            for (final output in outputsFor(variant)) {
              await tester.tap(key('desktop-channel-${output.address}'));
              await tester.pumpAndSettle();
              final a = output.address;
              final setup = key('desktop-device-setups');
              // Round 43 addendum: 94 overflowed; the card is now 98 px.
              expect(tester.getSize(setup).height, 98); // 114 - 16.
              for (final action in ['load', 'save', 'factory', 'manage']) {
                final button = key('desktop-setup-$action');
                expect(tester.getSize(button).height, 40); // 56 - 16.
              }
              final panel = key('desktop-options-panel-$a');
              final heading = key('desktop-options-heading-$a');
              final controls = key('desktop-options-controls-$a');
              final links = key('desktop-link-$a');
              final crossfeed = key('desktop-crossfeed-$a');
              final scale = scaleOf(tester, panel);
              // Keep the new padding and gaps; the 98 px setup card needs
              // 4 px more than the initial 94 px draft in the addendum.
              expect(
                tester.getRect(heading).top - tester.getRect(panel).top,
                closeTo(8 * scale, .01),
              ); // 7 + border.
              expect(
                tester.getRect(controls).top - tester.getRect(heading).bottom,
                closeTo(10 * scale, .01),
              );
              expect(
                tester.getRect(links).top - tester.getRect(controls).bottom,
                closeTo(10 * scale, .01),
              );
              final linkLabel = find.descendant(
                of: links,
                matching: find.text(tr('Link')),
              );
              final first = key('desktop-link-$a-${Adi2Addr.line}');
              expect(
                tester.getRect(first).left - tester.getRect(linkLabel).right,
                closeTo(6 * scale, .01),
              );
              if (crossfeed.evaluate().isNotEmpty) {
                final off = tester.getRect(key('desktop-crossfeed-$a-0'));
                final one = tester.getRect(key('desktop-crossfeed-$a-1'));
                final two = tester.getRect(key('desktop-crossfeed-$a-2'));
                expect(one.left - off.right, closeTo(11 * scale, .01));
                expect(two.left - one.right, closeTo(4 * scale, .01));
              }
              final left = tester.getRect(key('desktop-overview-lower-left'));
              final analyzer = tester.getRect(key('desktop-analyzer-card'));
              expect(analyzer.top, closeTo(left.top, .01));
              expect(analyzer.bottom, closeTo(left.bottom, .01));
              expect(left.bottom, lessThanOrEqualTo(size.height + .01));
              expect(tester.takeException(), isNull);
            }
          }
        },
        variant: desktop,
      );

      testWidgets(
        'Round 71c ${variant.name}: Phones has ${variant.isDac ? 'its own source picker' : 'live follow text, no source picker'} at $size',
        (tester) async {
          final c = await show(tester, variant, size);
          const a = Adi2Addr.ph12;
          if (variant.isDac) {
            for (final page in ['overview', 'outputs']) {
              await tester.tap(key('desktop-nav-$page'));
              await pumpDesktopIo(tester);
              await tester.tap(key('desktop-channel-$a'));
              await tester.pumpAndSettle();
              for (final language in AppLanguage.values) {
                AppLang.instance.language = language;
                c.values[a << 8 | OutIdx.source] = 3; // Phones: USB.
                for (final lineSource in <int?>[1, 2, 0, null]) {
                  if (lineSource == null) {
                    c.values.remove(Adi2Addr.line << 8 | OutIdx.source);
                  } else {
                    c.values[Adi2Addr.line << 8 | OutIdx.source] = lineSource;
                  }
                  c.notifyListeners();
                  await tester.pumpAndSettle();
                  expect(
                    key('desktop-choice-$a-${OutIdx.source}'),
                    findsOneWidget,
                  );
                  expect(key('desktop-follow-source-$a'), findsNothing);
                  expect(
                    tester.widget<Text>(key('desktop-channel-source-$a')).data,
                    '${tr('Quelle')} · USB',
                  );
                }
                c.values[Adi2Addr.line << 8 | OutIdx.source] = 1;
                c.notifyListeners();
                await tester.pumpAndSettle();
                await tester.tap(key('desktop-choice-$a-${OutIdx.source}'));
                await tester.pumpAndSettle();
                for (var raw = 0; raw <= c.outputSourceDefinition.max; raw++) {
                  expect(
                    tester
                        .widget<OutlinedButton>(
                          key('desktop-source-option-$a-$raw'),
                        )
                        .onPressed,
                    isNotNull,
                  );
                }
                expect(find.byType(DesktopLoopbackFlow), findsOneWidget);
                c.writes.clear();
                await tester.tap(key('desktop-source-option-$a-2'));
                await tester.pumpAndSettle();
                expect(c.writes, [(a, OutIdx.source, 2)]);
                expect(c.value(Adi2Addr.line, OutIdx.source), 1);
                expect(
                  tester.widget<Text>(key('desktop-channel-source-$a')).data,
                  '${tr('Quelle')} · Optical',
                );
                Navigator.of(tester.element(key('desktop-popup'))).pop();
                await tester.pumpAndSettle();
                expect(tester.takeException(), isNull);
              }
            }
            return;
          }
          for (final page in ['overview', 'outputs']) {
            await tester.tap(key('desktop-nav-$page'));
            await pumpDesktopIo(tester);
            for (final language in AppLanguage.values) {
              AppLang.instance.language = language;
              for (final dual in variant.isDac ? [true] : [true, false]) {
                c.values[Adi2Addr.device << 8 | 8] = dual ? 1 : 0;
                for (final source in <int?>[1, 2, 0, null]) {
                  c.values.remove(
                    a << 8 | OutIdx.source,
                  ); // No Phones readback needed.
                  if (source == null) {
                    c.values.remove(Adi2Addr.line << 8 | OutIdx.source);
                  } else {
                    c.values[Adi2Addr.line << 8 | OutIdx.source] = source;
                  }
                  c.notifyListeners();
                  await tester.pumpAndSettle();
                  expect(
                    key('desktop-choice-$a-${OutIdx.source}'),
                    findsNothing,
                  );
                  final label = key('desktop-channel-source-$a');
                  expect(
                    tester.widget<Text>(label).data,
                    c.formatOutputSource(a),
                  );
                  expect(
                    tester.widget<Text>(label).data,
                    startsWith(tr('folgt Line Out')),
                  );
                  if (source != null) {
                    expect(
                      tester.widget<Text>(label).data,
                      contains(c.formatOutputSource(Adi2Addr.line)),
                    );
                  }
                  final writes = List.of(c.writes);
                  // This read-only text can sit under IgnorePointer in an
                  // unselected/inactive strip. Exercise its screen position;
                  // the label itself intentionally is not a pointer target.
                  await tester.tapAt(tester.getCenter(label));
                  await tester.pumpAndSettle();
                  expect(c.writes, writes);
                  expect(key('desktop-popup'), findsNothing);
                  expect(tester.takeException(), isNull);
                }
              }
              // Phones 3/4 keeps its existing picker. Phones 1/2's separate
              // loopback button must not reintroduce source choices in a menu.
              if (variant.hasPhones34) {
                expect(
                  key('desktop-choice-${Adi2Addr.ph34}-${OutIdx.source}'),
                  findsOneWidget,
                );
              }
              c.values[Adi2Addr.device << 8 | 8] = 1;
              c.notifyListeners();
              await tester.pumpAndSettle();
              await tester.tap(key('desktop-channel-$a'));
              await tester.pumpAndSettle();
              final loopback = key('desktop-loopback-choice-$a');
              if (loopback.evaluate().isNotEmpty) {
                await tester.tap(loopback);
                await tester.pumpAndSettle();
                expect(find.byType(DesktopLoopbackFlow), findsOneWidget);
                for (var raw = 0; raw <= c.outputSourceDefinition.max; raw++) {
                  expect(key('desktop-source-option-$a-$raw'), findsNothing);
                }
                Navigator.of(tester.element(key('desktop-popup'))).pop();
                await tester.pumpAndSettle();
              }
            }
          }
        },
        variant: desktop,
      );
    }

    test(
      'Round 71c ${variant.name}: Phones source independence depends only on model',
      () async {
        final c = Adi2Controller();
        addTearDown(c.dispose);
        await c.startOffline(variant);
        for (final status in <Adi2Status?>[
          null,
          Adi2Status([]),
          for (var mode = 0; mode <= 7; mode++)
            Adi2Status(List.filled(13, 0)..[9] = mode),
        ]) {
          c.status = status;
          for (final dual in [0, 1]) {
            c.set(Adi2Addr.device, 8, dual);
            expect(c.outputSourceFollowsLine(Adi2Addr.ph12), variant.hasInput);
            final previous = c.value(Adi2Addr.ph12, OutIdx.source);
            final lineSource = c.value(Adi2Addr.line, OutIdx.source);
            for (var raw = 0; raw <= c.outputSourceDefinition.max; raw++) {
              expect(
                c.isParamValueDisabled(Adi2Addr.ph12, OutIdx.source, raw),
                variant.hasInput,
              );
              expect(
                c.sourceDisabledReason(Adi2Addr.ph12, raw),
                variant.hasInput ? tr('Folgt Line Out') : isNull,
              );
              c.set(Adi2Addr.ph12, OutIdx.source, raw);
              expect(
                c.value(Adi2Addr.ph12, OutIdx.source),
                variant.isDac ? raw : previous,
              );
              expect(c.value(Adi2Addr.line, OutIdx.source), lineSource);
            }
            expect(
              c.resolvedOutputSource(Adi2Addr.ph12, raw: 2),
              variant.isDac ? 'Optical' : c.resolvedOutputSource(Adi2Addr.line),
            );
            expect(
              c.outputSourceFollowsLine(Adi2Addr.ph34),
              variant.hasInput && c.reportedBasicMode == 5,
            );
          }
        }
      },
    );

    test(
      'Round 71c ${variant.name}: localized Phones source uses the correct output',
      () {
        final c = _Controller(variant);
        addTearDown(c.dispose);
        c.values[Adi2Addr.ph12 << 8 | OutIdx.source] = 2;
        for (final language in AppLanguage.values) {
          AppLang.instance.language = language;
          if (variant.isDac) {
            for (final line in <int?>[1, 0, null]) {
              if (line == null) {
                c.values.remove(Adi2Addr.line << 8 | OutIdx.source);
              } else {
                c.values[Adi2Addr.line << 8 | OutIdx.source] = line;
              }
              expect(c.formatOutputSource(Adi2Addr.ph12), 'Optical');
              expect(c.formatOutputSource(Adi2Addr.ph12, raw: 1), 'SPDIF coax');
            }
            continue;
          }
          c.values[Adi2Addr.line << 8 | OutIdx.source] = 1;
          final prefix = language == AppLanguage.de
              ? 'folgt Line Out'
              : 'follows Line Out';
          const source = 'AES';
          expect(c.formatOutputSource(Adi2Addr.ph12), '$prefix → $source');
          expect(
            c.formatOutputSource(Adi2Addr.ph12, raw: 2),
            '$prefix → $source',
          );
          c.values.remove(Adi2Addr.line << 8 | OutIdx.source);
          expect(c.formatOutputSource(Adi2Addr.ph12), prefix);
          c.values[Adi2Addr.line << 8 | OutIdx.source] = 0;
          expect(c.formatOutputSource(Adi2Addr.ph12), '$prefix → Auto');
        }
      },
    );

    for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
      testWidgets(
        'Round 71c ${variant.name}: shared ParamTile ${variant.isDac ? 'edits Phones source' : 'is read-only follow text'} on $platform',
        (tester) async {
          final c = _Controller(variant);
          addTearDown(c.dispose);
          for (final language in AppLanguage.values) {
            AppLang.instance.language = language;
            for (final source in [1, 2]) {
              c.values[Adi2Addr.line << 8 | OutIdx.source] = source;
              c.values[Adi2Addr.ph12 << 8 | OutIdx.source] = 0;
              await tester.pumpWidget(
                MaterialApp(
                  theme: buildTheme(),
                  home: Scaffold(
                    body: ParamTile(
                      ctrl: c,
                      address: Adi2Addr.ph12,
                      def: c.outputSourceDefinition,
                      desktop: platform == TargetPlatform.macOS,
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              if (variant.isDac) {
                c.writes.clear();
                if (platform == TargetPlatform.macOS) {
                  final picker = find.byType(DesktopDropdown<int>);
                  expect(picker, findsOneWidget);
                  await tester.tap(picker);
                  await tester.pumpAndSettle();
                  await tester.tap(find.text('Optical'));
                } else {
                  expect(find.byType(ParamChoices), findsOneWidget);
                  await tester.tap(find.text('Optical'));
                }
                await tester.pumpAndSettle();
                expect(c.writes, [(Adi2Addr.ph12, OutIdx.source, 2)]);
                expect(c.value(Adi2Addr.line, OutIdx.source), source);
                expect(tester.takeException(), isNull);
                continue;
              }
              final label = find.text(c.formatOutputSource(Adi2Addr.ph12));
              expect(label, findsOneWidget);
              expect(
                tester.widget<Text>(label).style!.decoration,
                isNot(TextDecoration.lineThrough),
              );
              expect(find.byType(ParamChoices), findsNothing);
              expect(find.byType(DesktopSelection<int>), findsNothing);
              expect(find.byType(DesktopDropdown<int>), findsNothing);
              await tester.tap(label);
              await tester.pumpAndSettle();
              expect(c.writes, isEmpty);
              expect(tester.takeException(), isNull);
            }
          }
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }
}
