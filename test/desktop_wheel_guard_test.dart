import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Mausrad: höchstens maxUpSteps lauter pro Drehbewegung', (
    tester,
  ) async {
    final steps = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: DesktopScrollStepper(
            maxUpSteps: 3,
            onStep: steps.add,
            child: const SizedBox(width: 100, height: 100),
          ),
        ),
      ),
    );
    final center = tester.getCenter(find.byType(SizedBox).last);
    Future<void> wheel(double dy) async {
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: center, scrollDelta: Offset(0, dy)),
      );
      await tester.pump();
    }

    // Frei laufendes Rad: viele Rasten nach oben.
    for (var i = 0; i < 20; i++) {
      await wheel(-120);
    }
    expect(steps.where((d) => d > 0), hasLength(3));
    // Leiser bleibt ohne Grenze.
    for (var i = 0; i < 5; i++) {
      await wheel(120);
    }
    expect(steps.where((d) => d < 0), hasLength(5));
    // Nach einer Pause zählt lauter wieder.
    await tester.runAsync(
      () => Future<void>.delayed(
        DesktopScrollStepper.upPause + const Duration(milliseconds: 50),
      ),
    );
    await wheel(-120);
    expect(steps.where((d) => d > 0), hasLength(4));
  });
}
