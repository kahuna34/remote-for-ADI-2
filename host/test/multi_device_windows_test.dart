import 'package:adi2_host/auxiliary_processes.dart';
import 'package:adi2_host/auxiliary_window_arguments.dart';
import 'package:adi2_host/host_menu.dart';
import 'package:adi2_host/window_preferences.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/desktop/desktop_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'auxiliary_windows_test.dart' show FakeProcess;

void main() {
  final a = 'a' * 64, b = 'b' * 64;
  test(
    'one tracked device window per device, public IDs only on argv',
    () async {
      final calls = <List<String>>[];
      final children = <FakeProcess>[];
      Future<AuxiliaryProcess> start(
        String executable,
        List<String> args,
      ) async {
        calls.add(args);
        final child = FakeProcess()..started.complete();
        children.add(child);
        return child;
      }

      final wa = DesktopAuxiliaryWindows(deviceId: a, start: start);
      final wb = DesktopAuxiliaryWindows(deviceId: b, start: start);
      await Future.wait([
        wa.open(AuxiliaryWindow.device),
        wb.open(AuxiliaryWindow.device),
      ]);
      await wa.open(AuxiliaryWindow.device);
      expect(children, hasLength(2));
      expect(children.first.commands, ['present', 'present']);
      expect(children.last.commands, ['present']);
      expect(calls, [
        ['--window=device', '--device=$a'],
        ['--window=device', '--device=$b'],
      ]);
      expect(AuxiliaryWindowArguments.parse(calls.first)!.deviceId, a);
      await wa.closeAll();
      await wb.closeAll();
    },
  );

  test('device window IDs are validated before startup', () {
    for (final id in ['', 'unknown', '../private', 'a' * 65]) {
      expect(
        () =>
            AuxiliaryWindowArguments.parse(['--window=device', '--device=$id']),
        throwsFormatException,
      );
    }
  });

  test('device geometry, view and analyzer settings are isolated in the disk owner', () async {
    final store = InMemorySharedPreferencesStore.withData({
      'flutter.analyzer_bars': true,
    });
    final service = WindowPreferenceService(store, platform: 'macos');
    Future<Object?> request(String id, Map<String, dynamic> data) =>
        service.handle(AuxiliaryWindow.device, {'targetDevice': id, ...data});
    final pa = WindowPreferences(
      kind: AuxiliaryWindow.device,
      runtimeDirectory: '',
      request: (data) => request(a, data),
    );
    final pb = WindowPreferences(
      kind: AuxiliaryWindow.device,
      runtimeDirectory: '',
      request: (data) => request(b, data),
    );
    final boundsA = 'flutter.macos_host.device_${a}_window_bounds';
    final boundsB = 'flutter.macos_host.device_${b}_window_bounds';
    await pa.setValue('Bool', 'flutter.linux_compact', true);
    await pb.setValue('Bool', 'flutter.linux_compact', false);
    await pa.setValue('Bool', 'flutter.analyzer_bars', false);
    await pa.setValue('String', boundsA, '[1,2,900,600]');
    await pb.setValue('String', boundsB, '[3,4,1200,800]');
    final settingsA = await pa.getAll(), settingsB = await pb.getAll();
    expect(settingsA['flutter.linux_compact'], true);
    expect(settingsB['flutter.linux_compact'], false);
    expect(settingsA['flutter.analyzer_bars'], false);
    expect(settingsB['flutter.analyzer_bars'], true);
    expect(settingsA[boundsA], '[1,2,900,600]');
    expect(settingsB[boundsB], '[3,4,1200,800]');
    expect(settingsA.containsKey(boundsB), false);
    expect(settingsB.containsKey(boundsA), false);
    expect((await store.getAll())['flutter.analyzer_bars'], true);
  });

  test('analyzer preferences follow their device window and remain private to that device', () async {
    final store = InMemorySharedPreferencesStore.withData({});
    final service = WindowPreferenceService(store, platform: 'macos');
    Future<Object?> write(
      AuxiliaryWindow kind,
      String id,
      String key,
      Object value,
    ) => service.handle(kind, {
      'targetDevice': id,
      'method': 'setValue',
      'valueType': 'Bool',
      'key': key,
      'value': value,
    });
    await write(AuxiliaryWindow.device, a, 'flutter.analyzer_bars', true);
    final first = await service.handle(AuxiliaryWindow.analyzer, {
      'targetDevice': a,
      'method': 'getAll',
    }) as Map;
    expect(first['flutter.analyzer_bars'], true);
    await write(AuxiliaryWindow.analyzer, a, 'flutter.analyzer_bars', false);
    final updated = await service.handle(AuxiliaryWindow.device, {
      'targetDevice': a,
      'method': 'getAll',
    }) as Map;
    final other = await service.handle(AuxiliaryWindow.device, {
      'targetDevice': b,
      'method': 'getAll',
    }) as Map;
    expect(updated['flutter.analyzer_bars'], false);
    expect(other.containsKey('flutter.analyzer_bars'), false);
  });

  test(
    'tray opens each known device window without changing MIDI selection',
    () {
      // ignore: deprecated_member_use
      final menu = buildHostMenu(
        deviceWindows: true,
        midiDevices: const [
          DesktopHostDevice(id: 'a', label: 'ADI-2 Pro ...01'),
          DesktopHostDevice(id: 'b', label: 'ADI-2 DAC ...02'),
        ],
        version: 'test',
        windows: false,
        autostart: false,
        updatesEnabled: false,
      );
      // ignore: deprecated_member_use
      final entries = menu
          .where((i) => i.submenu != null)
          .single
          .submenu!
          .items!;
      expect(entries.map((i) => i.key), ['midi:a', 'midi:b']);
      expect(entries.map((i) => i.label), [
        'ADI-2 Pro ...01',
        'ADI-2 DAC ...02',
      ]);
      expect(entries.every((i) => i.type == 'normal'), isTrue);
    },
  );
}
