import 'package:adi2_remote/ui/desktop/desktop_widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Wheel events step once and consume scroll, including small deltas',
    (tester) async {
      final steps = <int>[];
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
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
      await wheel(120);
      await wheel(-1000);
      expect(steps, [1, -1, 1]);
      for (var i = 0; i < 3; i++) {
        await wheel(-5);
      }
      expect(steps, [1, -1, 1]);
      expect(scroll.offset, 0);
      await wheel(-5);
      expect(steps, [1, -1, 1, 1]);
      // A direction change starts a fresh gesture; idle deltas do not accumulate.
      await wheel(-15);
      await wheel(5);
      expect(steps, hasLength(4));
      await tester.pump(const Duration(milliseconds: 251));
      await wheel(15);
      expect(steps, hasLength(4));
      await wheel(5);
      expect(steps.last, -1);
      expect(scroll.offset, 0);

      refresh(() => enabled = false);
      await tester.pump();
      await wheel(120);
      expect(steps, hasLength(5));
      expect(scroll.offset, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
