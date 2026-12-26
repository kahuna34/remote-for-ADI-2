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
      await tester.pump(const Duration(milliseconds: 60));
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
    // Nach 299 ms seit dem letzten Event bleibt dieselbe Bewegung begrenzt.
    await tester.pump(
      const Duration(milliseconds: 239),
    ); // wheel() pumpt 60 ms.
    await wheel(-120);
    expect(steps.where((d) => d > 0), hasLength(3));
    // Erst 300 ms ohne Event starten ein neues Budget.
    await tester.pump(const Duration(milliseconds: 240));
    await wheel(-120);
    expect(steps.where((d) => d > 0), hasLength(4));
    await tester.pumpWidget(const SizedBox());
  });
}
