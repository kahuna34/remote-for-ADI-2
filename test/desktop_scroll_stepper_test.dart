import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Wheel fractions, raw 120/normalized 20 notches, acceleration and scroll ownership',
    (tester) async {
      final steps = <int>[];
      final scroll = ScrollController();
      var enabled = true;
      late StateSetter refresh;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              refresh = setState;
              return ListView(
                controller: scroll,
                children: [
                  DesktopScrollStepper(
                    onStep: enabled ? steps.add : null,
                    child: const SizedBox(key: ValueKey('fader'), height: 100),
                  ),
                  const SizedBox(height: 2000),
                ],
              );
            },
          ),
        ),
      );
      Future<void> wheel(double delta) => tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(find.byKey(const ValueKey('fader'))),
          scrollDelta: Offset(0, delta),
        ),
      );
      await wheel(-120);
      expect(steps, [1]);
      await tester.pump(const Duration(milliseconds: 60));
      await wheel(-20);
      expect(steps, [1, 1]);
      await tester.pump(const Duration(milliseconds: 60));
      for (var i = 0; i < 3; i++) {
        await wheel(-5);
      }
      expect(steps, hasLength(2));
      await wheel(-5);
      expect(steps, [1, 1, 1]);
      await tester.pump(const Duration(milliseconds: 59));
      await wheel(-120);
      expect(steps, [1, 1, 1, 1, 1, 1]);
      // Direction changes get one step even during acceleration.
      await wheel(120);
      expect(steps.last, -1);
      expect(steps, hasLength(7));
      // Fractions expire only when the movement ends, and reverse cleanly.
      await wheel(-15);
      await wheel(5);
      expect(DesktopScrollStepper.upPause, const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await wheel(15);
      expect(steps, hasLength(7));
      await wheel(5);
      expect(steps, hasLength(8));
      expect(scroll.offset, 0);
      refresh(() => enabled = false);
      await tester.pump();
      await wheel(-120);
      expect(steps, hasLength(8));
      expect(scroll.offset, 0);
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
    },
  );
}
