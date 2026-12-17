import 'dart:async';

import 'package:adi2_remote/desktop/desktop_autostart.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Autostart reads back the actual state instead of assuming a successful write', () async {
    final bridge = DesktopAutostart(
      read: () async => false,
      write: (_) async {},
    );
    addTearDown(bridge.dispose);
    expect(bridge.value, isNull);
    await bridge.refresh();
    await bridge.setEnabled(true);
    expect(bridge.value, isFalse);
    expect(bridge.busy, isFalse);
  });

  test(
    'Autostart rejects overlapping changes and recovers after a failed write',
    () async {
      final pending = Completer<void>();
      final writes = <bool>[];
      final bridge = DesktopAutostart(
        read: () async => true,
        write: (value) {
          writes.add(value);
          return pending.future;
        },
      );
      addTearDown(bridge.dispose);
      await bridge.refresh();
      final change = bridge.setEnabled(false);
      final failed = expectLater(change, throwsStateError);
      expect(bridge.busy, isTrue);
      await bridge.setEnabled(true);
      expect(writes, [false]);
      pending.completeError(StateError('OS denied the write'));
      await failed;
      expect(bridge.value, isTrue);
      expect(bridge.busy, isFalse);
    },
  );
}
