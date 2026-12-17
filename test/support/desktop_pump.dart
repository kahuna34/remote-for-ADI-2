import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// File IO needs real event-loop time; pumpAndSettle advances only fake time.
/// Still fail if the page never finishes loading, then settle all animations.
Future<void> pumpDesktopIo(WidgetTester tester) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () =>
          Future<void>.delayed(Duration(milliseconds: attempt == 0 ? 60 : 20)),
    );
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
  }
  expect(
    find.byType(CircularProgressIndicator),
    findsNothing,
    reason: 'Desktop page must finish loading its files and device data',
  );
  await tester.pumpAndSettle();
}
