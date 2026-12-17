import 'dart:async';

import 'package:adi2_host/device_window_routes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DeviceWindowRoutes routes;
  late List<String> events;
  var next = 0;
  setUp(() {
    events = [];
    next = 0;
    routes = DeviceWindowRoutes(
      present: (window) async => events.add('focus:$window'),
      change: (window, device) async => events.add('switch:$window:$device'),
      create: (device) async {
        final window = 'child-${next++}';
        events.add('open:$window:$device');
        return window;
      },
    )..attach('main', 'pro');
  });

  test(
    'selection changes the current window without creating another',
    () async {
      expect(await routes.select('main', 'dac'), isTrue);
      expect(routes.deviceFor('main'), 'dac');
      expect(events, ['switch:main:dac']);
      await routes.open('pro');
      expect(events.last, 'open:child-0:pro');
      expect(routes.deviceFor('child-0'), 'pro');
    },
  );

  test(
    'an already open target is focused and the source keeps its device',
    () async {
      await routes.open('dac');
      events.clear();
      expect(await routes.select('main', 'dac'), isFalse);
      expect(routes.deviceFor('main'), 'pro');
      expect(events, ['focus:child-0']);
      expect(await routes.select('child-0', 'pro'), isFalse);
      expect(routes.deviceFor('child-0'), 'dac');
      expect(events.last, 'focus:main');
    },
  );

  test(
    'new-window action adds a window and reuses an existing target',
    () async {
      await routes.open('dac');
      await routes.open('dac');
      expect(routes.deviceFor('main'), 'pro');
      expect(events, ['open:child-0:dac', 'focus:child-0']);
    },
  );

  test(
    'a moved child releases its previous device and closed windows are removed',
    () async {
      await routes.open('dac');
      expect(await routes.select('child-0', 'other'), isTrue);
      await routes.open('dac');
      expect(routes.deviceFor('child-0'), 'other');
      expect(routes.deviceFor('child-1'), 'dac');
      routes.remove('child-0');
      await routes.open('other');
      expect(routes.deviceFor('child-2'), 'other');
    },
  );

  test(
    'simultaneous selections serialize ownership and failures leave it intact',
    () async {
      final pending = Completer<void>();
      var created = 0;
      final focused = <String>[];
      final r =
          DeviceWindowRoutes(
              present: (window) async => focused.add(window),
              change: (_, device) async {
                if (device == 'missing') throw StateError('Unavailable');
                await pending.future;
              },
              create: (_) async => 'child-${created++}',
            )
            ..attach('main', 'pro')
            ..attach('second', 'other');
      final first = r.select('main', 'dac');
      final second = r.select('second', 'dac');
      pending.complete();
      expect(await first, isTrue);
      expect(await second, isFalse);
      expect(created, 0);
      expect(focused, ['main']);
      expect(r.deviceFor('second'), 'other');
      await expectLater(r.select('main', 'missing'), throwsStateError);
      expect(r.deviceFor('main'), 'dac');
      await r.open('pro');
      expect(created, 1);
    },
  );
}
