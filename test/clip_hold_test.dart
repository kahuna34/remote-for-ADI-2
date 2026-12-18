import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/clip_hold.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/analyzer_controls.dart';
import 'package:adi2_remote/ui/app_settings_page.dart';
import 'package:adi2_remote/ui/settings_catalog.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Round 34 clips follow raw arrivals rather than interpolated display frames', () {
    final controller = AnalyzerController();
    AnalyzerFrame frame(bool clip) => AnalyzerFrame(
      sampleRate: 48000,
      spectrum: const [],
      peak: const [-6, -6],
      rms: const [-12, -12],
      clipped: [clip, false],
    );
    controller.frame = frame(false);
    controller.rawFrame = frame(true);
    controller.notifyListeners();
    expect(controller.clips.held(controller.captureClipMeter, 0), isTrue);
    controller.clips.reset();
    // The old red display may remain when the next clean raw frame arrives.
    controller.frame = frame(true);
    controller.rawFrame = frame(false);
    controller.notifyListeners();
    expect(controller.clips.held(controller.captureClipMeter, 0), isFalse);
    controller.notifyListeners();
    expect(controller.clips.held(controller.captureClipMeter, 0), isFalse);
    controller.rawFrame = frame(true);
    controller.notifyListeners();
    expect(controller.clips.held(controller.captureClipMeter, 0), isTrue);
    controller.dispose();
  });

  test(
    'Round 34 clips latch independently until reset, including stale frames',
    () {
      fakeAsync((async) {
        final clips = ClipHold(clock: async.getClock(DateTime(2026)).now);
        clips.sample('input', [true, false], revision: 1);
        clips.sample('line', [true, true], revision: 1);
        clips.sample('phones', [false, true], revision: 1);
        clips.sample('input', [false, false], revision: 2);
        async.elapse(const Duration(minutes: 5));
        expect(clips.held('input', 0), isTrue);
        expect(clips.held('input', 1), isFalse);
        clips.reset('line', 0);
        clips.sample('line', [true, true], revision: 1);
        expect(clips.held('line', 0), isFalse);
        expect(clips.held('line', 1), isTrue);
        expect(clips.held('phones', 1), isTrue);
        clips.sample('line', [true, false], revision: 2);
        expect(clips.held('line', 0), isTrue);
        clips.reset();
        for (final meter in ['input', 'line', 'phones']) {
          for (var ch = 0; ch < 2; ch++) {
            expect(clips.held(meter, ch), isFalse);
          }
        }
        clips.sample('phones', [false, true], revision: 1);
        expect(clips.held('phones', 1), isFalse);
        clips.dispose();
      });
    },
  );

  for (final seconds in [2, 5, 10]) {
    test(
      'Round 34 $seconds s expires without new frames; fresh clips restart hold',
      () {
        fakeAsync((async) {
          final clips = ClipHold(
            seconds: seconds,
            clock: async.getClock(DateTime(2026)).now,
          );
          clips.sample('input', [true, true], revision: 1);
          async.elapse(Duration(seconds: seconds - 1));
          expect(clips.held('input', 0), isTrue);
          clips.sample('input', [true, false], revision: 2);
          async.elapse(const Duration(seconds: 1));
          expect(clips.held('input', 0), isTrue);
          expect(clips.held('input', 1), isFalse);
          async.elapse(Duration(seconds: seconds - 1));
          expect(clips.held('input', 0), isFalse);
          clips.sample('input', [true, false], revision: 2);
          expect(clips.held('input', 0), isFalse);
          clips.dispose();
        });
      },
    );
  }

  test('Round 34 changing hold time applies to existing clips', () {
    fakeAsync((async) {
      final clips = ClipHold(clock: async.getClock(DateTime(2026)).now);
      clips.sample('input', [true], revision: 1);
      async.elapse(const Duration(seconds: 3));
      clips.setSeconds(2);
      expect(clips.held('input', 0), isFalse);
      clips.sample('input', [true], revision: 2);
      clips.setSeconds(0);
      async.elapse(const Duration(seconds: 20));
      expect(clips.held('input', 0), isTrue);
      clips.dispose();
    });
  });

  test(
    'Round 34 hold setting defaults, persists and rejects invalid values',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings.instance;
      await settings.load();
      expect(settings.analyzerClipHoldSeconds, 0);
      for (final seconds in [2, 5, 10, 0]) {
        await settings.setAnalyzerClipHoldSeconds(seconds);
        expect(
          (await SharedPreferences.getInstance()).getInt(
            'analyzer_clip_hold_seconds',
          ),
          seconds,
        );
        settings.analyzerClipHoldSeconds = -1;
        await settings.load();
        expect(settings.analyzerClipHoldSeconds, seconds);
      }
      await settings.setAnalyzerClipHoldSeconds(3);
      expect(settings.analyzerClipHoldSeconds, 0);
      await (await SharedPreferences.getInstance()).setInt(
        'analyzer_clip_hold_seconds',
        3,
      );
      await settings.load();
      expect(settings.analyzerClipHoldSeconds, 0);
      expect(
        settingsForDesign(desktop: false),
        contains(AppSetting.analyzerClipHold),
      );
      expect(
        settingsForDesign(desktop: true),
        contains(AppSetting.analyzerClipHold),
      );
    },
  );

  testWidgets(
    'Round 37 app settings expose clip hold, help and update live holds',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.instance.load();
      await tester.pumpWidget(const MaterialApp(home: AppSettingsPage()));
      final analyzer = AnalyzerController();
      addTearDown(analyzer.dispose);
      final field = find.byType(AnalyzerClipHoldSetting);
      await tester.scrollUntilVisible(field, 200);
      expect(find.text(tr('Clip-Haltezeit')), findsOneWidget);
      for (final label in [tr('bis Reset'), '2 s', '5 s', '10 s']) {
        expect(
          find.descendant(of: field, matching: find.text(label)),
          findsOneWidget,
        );
      }
      final info = find.byKey(const ValueKey('analyzer-clip-hold-info'));
      expect(info, findsOneWidget);
      expect(
        tester.widget<Tooltip>(info).message,
        tr(
          'Clip-Anzeigen bleiben nach einer Übersteuerung bis zum Reset oder für die gewählte Haltezeit rot. Ein Klick auf eine Clip-Anzeige setzt sie zurück.',
        ),
      );
      analyzer.clips.sample('settings-test', [true, true], revision: 1);
      final fiveSeconds = find.descendant(
        of: field,
        matching: find.text('5 s'),
      );
      await tester.ensureVisible(fiveSeconds);
      await tester.pumpAndSettle();
      await tester.tap(fiveSeconds);
      await tester.pump();
      expect(AppSettings.instance.analyzerClipHoldSeconds, 5);
      expect(analyzer.clips.seconds, 5);
      // Duration changes reach a controller that already holds an overload.
      // Wall-clock expiry for each duration is covered by the fakeAsync tests.
      for (final seconds in [2, 10, 0]) {
        final label = seconds == 0 ? tr('bis Reset') : '$seconds s';
        final choice = find.descendant(of: field, matching: find.text(label));
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pump();
        expect(AppSettings.instance.analyzerClipHoldSeconds, seconds);
        expect(analyzer.clips.seconds, seconds);
        expect(analyzer.clips.held('settings-test', 0), isTrue);
        expect(analyzer.clips.held('settings-test', 1), isTrue);
      }
      await tester.pumpWidget(const SizedBox());
      await AppSettings.instance.setAnalyzerClipHoldSeconds(0);
    },
  );
}
