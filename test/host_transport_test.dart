import 'support/desktop_typography.dart';

import 'dart:math' as math;

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:adi2_remote/ui/volume_ring.dart';

import 'dart:convert';

import 'package:adi2_remote/host/host_midi_result.dart';

import 'dart:async';

import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/backup.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:adi2_remote/eq/eq_model.dart';
import 'package:adi2_remote/media/now_playing.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_errors.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/host/host_discovery.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/ui/home_page.dart';
import 'package:adi2_remote/ui/host_device_start_page.dart';
import 'package:adi2_remote/ui/outputs_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Midi implements MidiCommand {
  List<MidiDevice> available = [];
  final connected = <MidiDevice>[];
  @override
  Future<List<MidiDevice>> get devices async => available;
  @override
  Future<void> connectToDevice(
    MidiDevice device, {
    Duration? awaitConnectionTimeout,
  }) async {
    connected.add(device);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Host extends HostClient {
  bool online = false;
  bool choiceRequired = false;
  @override
  bool get needsDeviceSelection => choiceRequired || super.needsDeviceSelection;
  @override
  bool awaitingSilenceTimeout = false;
  bool failConnect = false;
  String nextDeviceName = 'ADI-2 Pro (56010042)';
  final sent = <Uint8List>[];
  void Function(Uint8List)? onSend;
  @override
  bool get connected => online;
  @override
  Future<void> connect(HostCredentials value) async {
    credentials = value;
    if (failConnect) throw StateError('Host antwortet nicht');
    error = null;
    online = true;
    midiResultsAvailable = true;
    deviceName = nextDeviceName;
    notifyListeners();
  }

  @override
  void disconnect() {
    online = false;
    super.disconnect();
  }

  @override
  void sendMidi(Uint8List bytes) {
    if (online) {
      sent.add(bytes);
      onSend?.call(bytes);
    }
  }

  void drop([String why = 'Host antwortet nicht']) {
    error = why;
    online = false;
    notifyListeners();
  }
}

class _Discovery extends HostDiscovery {
  @override
  Future<void> start() async {}
}

class _Controller extends Adi2Controller {
  _Controller(_Host host, _Midi midi) : super(host: host, midi: midi);
  @override
  bool get hostAvailable => true;
  @override
  HostDiscovery get hostDiscovery => _testDiscovery;
  final _testDiscovery = _Discovery();
}

class _CaptureStub extends AnalyzerController {
  @override
  Future<void> setHostSource(
    HostClient? host, {
    Object? deviceIdentity,
    bool available = true,
  }) async {}
  @override
  Future<void> setActiveFor(Object owner, bool active) async {}
}

void main() {
  setUpAll(loadDesktopFonts);
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Host host;
  late _Midi midi;
  late _Controller controller;
  late HostCredentials credentials;
  var disposed = false;
  setUp(() {
    disposed = false;
    SharedPreferences.setMockInitialValues({});
    host = _Host();
    midi = _Midi();
    controller = _Controller(host, midi);
    credentials = HostCredentials(
      const HostEndpoint(
        id: 'host',
        name: 'Computer',
        address: '127.0.0.1',
        port: 47321,
      ),
      'phone',
      randomToken(),
    );
  });
  tearDown(() {
    if (!disposed) controller.dispose();
  });

  for (final width in [360.0, 1440.0]) {
    testWidgets('home waits for a host device choice at width $width', (
      tester,
    ) async {
      host.choiceRequired = true;
      host.devices = const [
        HostDevice(id: 'pro', label: 'ADI-2 Pro ...01'),
        HostDevice(id: 'dac', label: 'ADI-2 DAC ...02'),
      ];
      await controller.connectHost(credentials);
      final np = NowPlaying();
      addTearDown(np.dispose);
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(ctrl: controller, np: np),
        ),
      );
      await tester.pump();
      expect(find.byType(HostDeviceStartPage), findsOneWidget);
      expect(controller.error, isNull);
      expect(host.sent, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('Embedded UI defaults to loopback without direct MIDI access', () async {
    final localHost = _Host();
    final local = Adi2Controller(
      host: localHost,
      midi: midi,
      localHost: credentials,
    );
    // An available USB port must never override the host's ownership.
    midi.available = [
      MidiDevice('usb', 'ADI-2 DAC', MidiDeviceType.serial, false),
    ];
    await local.start();
    expect(local.hostAvailable, isTrue);
    expect(local.viaHost, isTrue);
    expect(localHost.credentials!.host.address, '127.0.0.1');
    expect(midi.connected, isEmpty);
    expect(local.devices, isEmpty);
    expect(local.pairedHosts, isEmpty);
    await local.refreshDevices();
    await local.connect(midi.available.single);
    expect(midi.connected, isEmpty);
    local.dispose();
  });

  testWidgets('Embedded UI offers host choice and no local media service', (
    tester,
  ) async {
    final local = Adi2Controller(
      host: _Host(),
      midi: midi,
      localHost: credentials,
    );
    await tester.pumpWidget(MaterialApp(home: ConnectPage(ctrl: local)));
    expect(find.text(tr('Über Host verbinden')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    local.dispose();
    final player = NowPlaying(hostOnly: true);
    await player.start();
    expect(player.supported, isFalse);
    expect(player.info, isNull);
    player.dispose();
  });

  test(
    'Abriss erhält Anzeige, verwirft Rampe und Eingaben, Abgleich liest neu',
    () async {
      await controller.start();
      await controller.connectHost(credentials);
      expect(
        host.sent.any((p) => listEquals(p, buildRequestAll(0x72))),
        isTrue,
      );
      expect(controller.deviceSerial, '56010042');
      final reply = buildSetParams(0x72, [
        const Adi2Param(3, OutIdx.volume, -500),
      ]).single;
      reply[5] = Adi2Cmd.paramsToRemote;
      host.packets.add(reply);
      expect(controller.value(3, OutIdx.volume), -500);
      controller.setVolume(3, 0);
      expect(controller.volGuard.isIdle, isFalse);
      host.drop();
      expect(controller.volGuard.isIdle, isTrue);
      expect(controller.value(3, OutIdx.volume), -500);
      expect(controller.model, Adi2Model.pro);
      expect(controller.hostReconnecting, isTrue);
      expect(controller.isConnected, isFalse);
      final before = host.sent.length;
      controller.setVolume(3, 0);
      controller.set(3, OutIdx.polarity, 2);
      controller.setEq(4, 4, 10);
      controller.loadSetup(1);
      expect(controller.volGuard.isIdle, isTrue);
      expect(host.sent.length, before);
      await controller.connectHost(credentials);
      expect(
        host.sent.skip(before).every((p) => p[5] == Adi2Cmd.request),
        isTrue,
      );
      expect(controller.value(3, OutIdx.volume), -500);
      expect(controller.isConnected, isFalse); // Auth allein genügt nicht.
      final fresh = buildSetParams(0x72, [
        const Adi2Param(3, OutIdx.volume, -650),
      ]).single..[5] = Adi2Cmd.paramsToRemote;
      host.packets.add(fresh);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(controller.hostReconnecting, isFalse);
      expect(controller.isConnected, isTrue);
      expect(controller.value(3, OutIdx.volume), -650);
      expect(controller.volGuard.isIdle, isTrue);
      expect(
        host.sent.skip(before).every((p) => p[5] == Adi2Cmd.request),
        isTrue,
      );
      controller.set(3, OutIdx.polarity, 1);
      expect(host.sent.last[5], Adi2Cmd.paramsToDevice);
      await Future<void>.delayed(const Duration(milliseconds: 650));
    },
  );

  test(
    'MIDI-Watchdog leert vor der Transport-Stille-Erkennung keine Anzeige',
    () async {
      await controller.start();
      await controller.connectHost(credentials);
      host.packets.add(
        buildSetParams(0x72, [const Adi2Param(3, OutIdx.volume, -500)]).single
          ..[5] = Adi2Cmd.paramsToRemote,
      );
      host.awaitingSilenceTimeout = true;
      await Future<void>.delayed(const Duration(milliseconds: 6200));
      expect(controller.state, ConnState.connected);
      expect(controller.value(3, OutIdx.volume), -500);
      host.drop();
      expect(controller.hostReconnecting, isTrue);
      expect(controller.value(3, OutIdx.volume), -500);
    },
  );

  void receive({int id = 0x72, int volume = -500, int? polarity}) {
    host.packets.add(
      buildSetParams(id, [
        Adi2Param(3, OutIdx.volume, volume),
        if (polarity != null) Adi2Param(3, OutIdx.polarity, polarity),
      ]).single..[5] = Adi2Cmd.paramsToRemote,
    );
  }

  Future<void> cleanup(WidgetTester tester) async {
    controller.dispose();
    disposed = true;
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('Round 58: DAC host filter writes hold only their own output', (
    tester,
  ) async {
    host.nextDeviceName = 'ADI-2 DAC';
    await controller.start();
    await controller.connectHost(credentials);
    void filters(int line, int phones, int iem) {
      host.packets.add(
        buildSetParams(Adi2Model.dac.id, [
          Adi2Param(Adi2Addr.line, OutIdx.daFilter, line),
          Adi2Param(Adi2Addr.ph12, OutIdx.daFilter, phones),
          Adi2Param(Adi2Addr.ph34, OutIdx.daFilter, iem),
        ]).single..[5] = Adi2Cmd.paramsToRemote,
      );
    }

    filters(0, 0, 0);
    host.sent.clear();
    controller.set(Adi2Addr.line, OutIdx.daFilter, 1);
    expect(host.sent, hasLength(1));
    expect((parseSysex(host.sent.single) as Adi2ParamsMessage).params, const [
      Adi2Param(Adi2Addr.line, OutIdx.daFilter, 1),
    ]);
    filters(0, 2, 3);
    expect(controller.outputDaFilterValue(Adi2Addr.line), 1);
    expect(controller.confirmedValue(Adi2Addr.line, OutIdx.daFilter), 0);
    expect(controller.outputDaFilterValue(Adi2Addr.ph12), 2);
    expect(controller.confirmedValue(Adi2Addr.ph12, OutIdx.daFilter), 2);
    expect(controller.outputDaFilterValue(Adi2Addr.ph34), 3);
    expect(controller.confirmedValue(Adi2Addr.ph34, OutIdx.daFilter), 3);
    filters(1, 2, 3);
    expect(controller.confirmedValue(Adi2Addr.line, OutIdx.daFilter), 1);
    // The controller measures this hold with DateTime.now(), which pump()
    // does not advance. Let the real clock expire before the next readback.
    await tester.runAsync(
      () => Future<void>.delayed(Adi2Controller.hostOwnWriteHold),
    );
    filters(4, 2, 3);
    expect(controller.outputDaFilterValue(Adi2Addr.line), 4);
    expect(controller.confirmedValue(Adi2Addr.line, OutIdx.daFilter), 4);
    await cleanup(tester);
  });

  testWidgets('Round 48: EX source writes and device readbacks stay distinct', (
    tester,
  ) async {
    await controller.start();
    await controller.connectHost(credentials);
    receive(id: Adi2Model.pro4.id);
    controller.status = Adi2Status(List.filled(13, 0)..[0] = 4);
    // The device is authoritative even when it reports an unavailable choice.
    host.packets.add(
      buildSetParams(Adi2Model.pro4.id, [
        const Adi2Param(Adi2Addr.line, OutIdx.source, 6),
      ]).single..[5] = Adi2Cmd.paramsToRemote,
    );
    expect(controller.confirmedValue(Adi2Addr.line, OutIdx.source), 6);
    expect(controller.value(Adi2Addr.line, OutIdx.source), 6);
    expect(controller.formatOutputSource(Adi2Addr.line), 'ADAT 3/4');
    expect(controller.formatOutputSource(Adi2Addr.ph12), contains('ADAT 3/4'));
    expect(controller.resolvedOutputSource(Adi2Addr.line), 'ADAT 3/4');
    expect(
      controller.outputSourceDefinition.options,
      isNot(contains('ADAT 3/4')),
    );
    const lineSource = Adi2Addr.line << 8 | OutIdx.source;
    for (final mode in <int?>[null, 0, 1, 2, 3, 4, 7]) {
      controller.status = Adi2Status(
        mode == null
            ? [4]
            : (List.filled(13, 0)
                ..[0] = 4
                ..[9] = mode),
      );
      expect(controller.variant, Adi2Variant.pro4ex);
      controller.set(Adi2Addr.line, OutIdx.source, 0);
      host.sent.clear();
      controller.set(Adi2Addr.line, OutIdx.source, 6);
      expect(host.sent, isEmpty);
      expect(controller.value(Adi2Addr.line, OutIdx.source), 0);
      controller.setMany(const [
        Adi2Param(Adi2Addr.line, OutIdx.source, 6),
        Adi2Param(Adi2Addr.ph12, OutIdx.source, 6),
        Adi2Param(Adi2Addr.ph34, OutIdx.source, 6),
      ]);
      final written = host.sent
          .map(parseSysex)
          .whereType<Adi2ParamsMessage>()
          .expand((m) => m.params)
          .toList();
      expect(written, hasLength(1));
      expect(written.single.address, Adi2Addr.ph34);
      expect(written.single.index, OutIdx.source);
      expect(written.single.value, 6);
      expect(controller.value(Adi2Addr.line, OutIdx.source), 0);
      expect(controller.value(Adi2Addr.ph12, OutIdx.source), isNull);
      host.sent.clear();
      expect(
        await controller.restoreBackup(
          Adi2Backup(
            variant: Adi2Variant.pro4ex.name,
            label: 'ADI-2/4 Pro EX',
            created: DateTime(2026),
            values: {lineSource: 6},
            presets: [],
            setupNames: {},
          ),
        ),
        0,
      );
      expect(host.sent, isEmpty);
      expect(controller.value(Adi2Addr.line, OutIdx.source), 0);
    }
    // In DAC Basic Mode raw 6 means USB 3/4 and must remain writable.
    controller.status = Adi2Status(
      List.filled(13, 0)
        ..[0] = 4
        ..[9] = 5,
    );
    host.sent.clear();
    controller.set(Adi2Addr.line, OutIdx.source, 6);
    expect(host.sent, hasLength(1));
    expect(controller.formatOutputSource(Adi2Addr.line), 'USB 3/4');
    await cleanup(tester);
  });

  for (final limited in [false, true]) {
    testWidgets(
      'Round 31 host-clamped final tick reaches exact ${limited ? 'limit' : 'max'}',
      (tester) async {
        await controller.start();
        await controller.connectHost(credentials);
        final max = outputParams(
          Adi2Variant.pro,
          phones: false,
        ).firstWhere((d) => d.index == OutIdx.volume).max;
        final ceiling = limited ? -125 : max;
        receive(volume: ceiling - 1);
        await tester.pump();
        controller.volGuard.setLimit(Adi2Addr.line, ceiling);
        host.sent.clear();
        var clamped = false;
        final forwarded = <int>[];
        host.onSend = (bytes) {
          final message = parseSysex(bytes);
          if (bytes[5] != Adi2Cmd.paramsToDevice ||
              message is! Adi2ParamsMessage) {
            return;
          }
          final volume = message.params
              .where(
                (p) => p.address == Adi2Addr.line && p.index == OutIdx.volume,
              )
              .firstOrNull;
          if (volume == null) return;
          final actual = !clamped && volume.value == ceiling
              ? ceiling - 5
              : volume.value;
          if (actual != volume.value) clamped = true;
          forwarded.add(actual);
          // Socket delivery occurs after setMany has updated its optimistic value.
          scheduleMicrotask(
            () => host.midiResults.add(
              HostMidiResult.decode({
                'requested': base64Encode(bytes),
                'sent': base64Encode(
                  buildSetParams(0x72, [
                    Adi2Param(Adi2Addr.line, OutIdx.volume, actual),
                  ]).single,
                ),
              }),
            ),
          );
        };
        controller.setVolume(Adi2Addr.line, limited ? max : max + 1);
        for (var tick = 0; tick < 50; tick++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (clamped && !controller.volumeWritePending(Adi2Addr.line)) break;
        }
        expect(clamped, isTrue);
        expect(forwarded.last, ceiling);
        expect(forwarded, everyElement(lessThanOrEqualTo(ceiling)));
        expect(controller.value(Adi2Addr.line, OutIdx.volume), ceiling);
        expect(controller.volGuard.isIdle, isTrue);
        // A transport acknowledgement must not fake a device readback.
        expect(
          controller.confirmedValue(Adi2Addr.line, OutIdx.volume),
          ceiling - 1,
        );
        // A delayed older reply still cannot undo the completed write.
        receive(volume: ceiling - 5);
        expect(controller.value(Adi2Addr.line, OutIdx.volume), ceiling);
        expect(
          controller.confirmedValue(Adi2Addr.line, OutIdx.volume),
          ceiling - 1,
        );
        // An exact device echo can confirm it even during the echo hold.
        receive(volume: ceiling);
        expect(
          controller.confirmedValue(Adi2Addr.line, OutIdx.volume),
          ceiling,
        );
        await tester.pump(const Duration(milliseconds: 650));
        receive(volume: ceiling);
        expect(controller.value(Adi2Addr.line, OutIdx.volume), ceiling);
        expect(
          controller.confirmedValue(Adi2Addr.line, OutIdx.volume),
          ceiling,
        );
        await cleanup(tester);
      },
    );
  }

  for (final desktop in [false, true]) {
    for (final limited in [false, true]) {
      testWidgets(
        'Round 34 fast ${desktop ? 'fader' : 'app ring'} drag finishes at ${limited ? 'limit' : '+6 dB'} through real volume ramp and host writes',
        (tester) async {
          await AppSettings.instance.load();
          await controller.start();
          await controller.connectHost(credentials);
          final defaults = offlineDefaults(Adi2Variant.pro);
          for (final packet in buildSetParams(0x72, [
            for (final e in defaults.entries)
              Adi2Param(e.key >> 8, e.key & 255, e.value),
            const Adi2Param(Adi2Addr.device, 8, 1),
            for (final a in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34])
              Adi2Param(a, OutIdx.volume, -100),
          ])) {
            host.packets.add(packet..[5] = Adi2Cmd.paramsToRemote);
          }
          await tester.pump();
          const a = Adi2Addr.line;
          final ceiling = limited ? -25 : 60;
          controller.volGuard.setLimit(a, ceiling);
          controller.selectedOutput = a;
          var deviceVolume = controller.value(a, OutIdx.volume)!;
          // A real host polls the device even during a ramp. MIDI results
          // acknowledge writes; they are not device packets and do not keep
          // the controller's device watchdog alive. Without these readbacks,
          // a slow test run enters waitingForDevice and ignores the final ACK.
          final devicePoll = Timer.periodic(
            const Duration(milliseconds: 200),
            (_) => receive(volume: deviceVolume),
          );
          addTearDown(devicePoll.cancel);
          final analyzer = _CaptureStub();
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = desktop
              ? const Size(1440, 900)
              : const Size(430, 900);
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(),
              home: Scaffold(
                body: OutputsPage(
                  ctrl: controller,
                  desktopAnalyzer: desktop ? analyzer : null,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          // The app defaults to Phones 3/4; choose Line explicitly.
          if (!desktop) {
            await tester.tap(find.text(tr('Line Out')).first);
            await tester.pumpAndSettle();
          }
          host.sent.clear();
          final acknowledgedVolumes = <int>[];
          host.onSend = (bytes) {
            if (bytes[5] != Adi2Cmd.paramsToDevice) return;
            final result = HostMidiResult.decode({
              'requested': base64Encode(bytes),
              'sent': base64Encode(bytes),
            });
            final volume = result.sent
                .where((p) => p.address == a && p.index == OutIdx.volume)
                .firstOrNull;
            if (volume != null) deviceVolume = volume.value;
            scheduleMicrotask(() {
              host.midiResults.add(result);
              if (volume != null) acknowledgedVolumes.add(volume.value);
            });
          };
          if (desktop) {
            await tester.drag(
              find.byKey(const ValueKey('desktop-volume-slider-$a')),
              const Offset(0, -1500),
            );
          } else {
            final rect = tester.getRect(
              find
                  .descendant(
                    of: find.byType(VolumeRing),
                    matching: find.byType(CustomPaint),
                  )
                  .first,
            );
            final center =
                rect.topLeft + Offset(rect.width / 2, rect.width / 2);
            final radius = rect.width * .38;
            Offset point(double angle) =>
                center +
                Offset(
                  math.cos(angle * math.pi / 180) * radius,
                  math.sin(angle * math.pi / 180) * radius,
                );
            final gesture = await tester.startGesture(point(270));
            await gesture.moveTo(point(300));
            await gesture.moveTo(point(330));
            await gesture.moveTo(point(360));
            await gesture.up();
          }
          await tester.pump();
          // The drag target exceeds the first tick by much more than 1 dB.
          // Release used to cancel this ramp and display a confirmation popup.
          expect(controller.volumeTarget(a), ceiling);
          expect(find.text(tr('Anhebung angehalten')), findsNothing);
          for (var tick = 0; tick < 200; tick++) {
            await tester.pump(const Duration(milliseconds: 50));
            expect(controller.state, ConnState.connected);
            if (!controller.volumeWritePending(a)) break;
          }
          final writes = host.sent
              .where((bytes) => bytes[5] == Adi2Cmd.paramsToDevice)
              .map(parseSysex)
              .whereType<Adi2ParamsMessage>()
              .expand((m) => m.params)
              .where((p) => p.address == a && p.index == OutIdx.volume)
              .map((p) => p.value)
              .toList();
          expect(writes, isNotEmpty);
          expect(writes.last, ceiling);
          expect(writes, everyElement(lessThanOrEqualTo(ceiling)));
          expect(acknowledgedVolumes, writes);
          expect(controller.value(a, OutIdx.volume), ceiling);
          expect(controller.volGuard.isIdle, isTrue);
          expect(controller.volumeWritePending(a), isFalse);
          devicePoll.cancel();
          // Round 38: the final ACK is followed by a crossed full reply and
          // a status-pause reply, both later than the former 600 ms hold.
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 750)),
          );
          await tester.pump();
          receive(volume: ceiling - 5);
          expect(controller.value(a, OutIdx.volume), ceiling);
          receive(volume: ceiling);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 650)),
          );
          await tester.pump();
          receive(volume: ceiling - 1);
          expect(controller.value(a, OutIdx.volume), ceiling);
          receive(volume: ceiling);
          await tester.pump();
          expect(controller.confirmedValue(a, OutIdx.volume), ceiling);
          if (desktop) {
            expect(
              tester
                  .widget<Slider>(
                    find.byKey(const ValueKey('desktop-volume-slider-$a')),
                  )
                  .value,
              ceiling.toDouble(),
            );
          } else {
            expect(
              tester.widget<VolumeRing>(find.byType(VolumeRing)).actualDb,
              ceiling / 10,
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          analyzer.dispose();
          await cleanup(tester);
        },
        variant: TargetPlatformVariant.only(
          desktop ? TargetPlatform.macOS : TargetPlatform.android,
        ),
      );
    }
  }

  testWidgets('Final host volume stays pending until its transport ACK', (
    tester,
  ) async {
    await controller.start();
    await controller.connectHost(credentials);
    receive(volume: 59);
    host.sent.clear();
    controller.setVolume(Adi2Addr.line, 60);
    await tester.pump(const Duration(milliseconds: 100));
    final write = host.sent.singleWhere(
      (bytes) => bytes[5] == Adi2Cmd.paramsToDevice,
    );
    expect(controller.value(Adi2Addr.line, OutIdx.volume), 60);
    expect(controller.volGuard.isIdle, isTrue);
    expect(controller.volumeWritePending(Adi2Addr.line), isTrue);
    // Neither finishing the ramp nor a device echo replaces the host ACK.
    expect(controller.confirmedValue(Adi2Addr.line, OutIdx.volume), 59);
    receive(volume: 60);
    expect(controller.confirmedValue(Adi2Addr.line, OutIdx.volume), 60);
    expect(controller.volumeWritePending(Adi2Addr.line), isTrue);
    host.midiResults.add(
      HostMidiResult.decode({
        'requested': base64Encode(write),
        'sent': base64Encode(write),
      }),
    );
    expect(controller.volumeWritePending(Adi2Addr.line), isFalse);
    expect(controller.state, ConnState.connected);
    await cleanup(tester);
  });

  testWidgets(
    'Round 38 crossed final readbacks never confirm an ACK or undo +6 dB',
    (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      receive(volume: 59);
      controller.setVolume(Adi2Addr.line, 60);
      await tester.pump(const Duration(milliseconds: 100));
      final write = host.sent.lastWhere((b) => b[5] == Adi2Cmd.paramsToDevice);
      host.midiResults.add(
        HostMidiResult.decode({
          'requested': base64Encode(write),
          'sent': base64Encode(write),
        }),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1300)),
      );
      await tester.pump();
      receive(volume: 59);
      expect(controller.value(Adi2Addr.line, OutIdx.volume), 60);
      expect(controller.confirmedValue(Adi2Addr.line, OutIdx.volume), 59);
      receive(volume: 60);
      expect(controller.confirmedValue(Adi2Addr.line, OutIdx.volume), 60);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 650)),
      );
      await tester.pump();
      receive(
        volume: 58,
      ); // Even after the exact echo, an older poll can cross it.
      expect(controller.value(Adi2Addr.line, OutIdx.volume), 60);
      expect(controller.confirmedValue(Adi2Addr.line, OutIdx.volume), 60);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1300)),
      );
      await tester.pump();
      receive(
        volume: 20,
      ); // External device changes still become authoritative.
      expect(controller.value(Adi2Addr.line, OutIdx.volume), 20);
      expect(controller.confirmedValue(Adi2Addr.line, OutIdx.volume), 20);
      expect(controller.volGuard.isIdle, isTrue);
      await cleanup(tester);
    },
  );

  testWidgets('Round 31 older hosts do not retain unacknowledgeable targets', (
    tester,
  ) async {
    await controller.start();
    await controller.connectHost(credentials);
    host.midiResultsAvailable = false;
    receive(volume: -1);
    controller.setVolume(Adi2Addr.line, 0);
    await tester.pump(const Duration(milliseconds: 150));
    expect(controller.volumeWritePending(Adi2Addr.line), isFalse);
    expect(controller.value(Adi2Addr.line, OutIdx.volume), 0);
    await cleanup(tester);
  });

  testWidgets(
    'Round 31 cancelled/rejected host increases never resume from a late acknowledgement',
    (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      receive(volume: -1);
      controller.setVolume(Adi2Addr.line, 0);
      await tester.pump(const Duration(milliseconds: 100));
      final message = host.sent
          .where((bytes) => bytes[5] == Adi2Cmd.paramsToDevice)
          .map(parseSysex)
          .whereType<Adi2ParamsMessage>()
          .last;
      final requested = message.params
          .where((p) => p.index == OutIdx.volume)
          .toList();
      controller.stopVolumeRamp(Adi2Addr.line);
      host.midiResults.add(
        HostMidiResult(requested, [
          const Adi2Param(Adi2Addr.line, OutIdx.volume, -5),
        ]),
      );
      expect(controller.volumeWritePending(Adi2Addr.line), isFalse);
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.volGuard.isIdle, isTrue);
      controller.setVolume(Adi2Addr.line, 0);
      await tester.pump(const Duration(milliseconds: 100));
      final last = host.sent
          .where((bytes) => bytes[5] == Adi2Cmd.paramsToDevice)
          .map(parseSysex)
          .whereType<Adi2ParamsMessage>()
          .last;
      host.midiResults.add(HostMidiResult(last.params, const []));
      expect(controller.volumeWritePending(Adi2Addr.line), isFalse);
      await cleanup(tester);
    },
  );

  testWidgets('Ohne Neuverbindung endet die Anzeige nach genau zehn Sekunden', (
    tester,
  ) async {
    await controller.start();
    await controller.connectHost(credentials);
    receive();
    controller.selectedOutput = 6;
    controller.names[1] = 'Studio';
    host.failConnect = true;
    host.drop();
    await tester.pump(const Duration(milliseconds: 9999));
    expect(controller.hostReconnecting, isTrue);
    expect(controller.model, Adi2Model.pro);
    expect(controller.selectedOutput, 6);
    expect(controller.names[1], 'Studio');
    await tester.pump(const Duration(milliseconds: 1));
    expect(controller.state, ConnState.searching);
    expect(controller.model, isNull);
    expect(controller.value(3, OutIdx.volume), isNull);
    expect(host.reconnecting, isFalse);
    await cleanup(tester);
  });

  testWidgets(
    'Unvollständiger Abgleich sperrt trotz Authentifizierung bis zum Timeout',
    (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      receive(polarity: 0);
      host.drop();
      await controller.connectHost(credentials);
      receive(volume: -700); // Polarity wurde noch nicht neu bestätigt.
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.hostReconnecting, isTrue);
      final before = host.sent.length;
      controller.set(3, OutIdx.polarity, 2);
      controller.setMany([const Adi2Param(3, OutIdx.volume, 0)]);
      expect(host.sent, hasLength(before));
      await tester.pump(const Duration(milliseconds: 9500));
      expect(controller.model, isNull);
      expect(controller.hostReconnecting, isFalse);
      await cleanup(tester);
    },
  );

  for (final action in [
    'Trennen',
    'Pause',
    'Offline',
    'Hintergrund',
    'Kopplung entfernen',
    'USB',
  ]) {
    testWidgets('$action beendet die Überbrückung sofort', (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      receive();
      host.drop();
      switch (action) {
        case 'Trennen':
          controller.disconnect();
        case 'Pause':
          await controller.pauseHost();
        case 'Offline':
          await controller.startOffline(Adi2Variant.dac);
        case 'Hintergrund':
          controller.setHostForeground(false);
        case 'Kopplung entfernen':
          await controller.forgetHost(credentials.host.id);
        case 'USB':
          await controller.connect(
            MidiDevice('usb', 'ADI-2 DAC', MidiDeviceType.serial, false),
          );
      }
      expect(controller.hostReconnecting, isFalse);
      expect(controller.viaHost, isFalse);
      expect(controller.volGuard.isIdle, isTrue);
      expect(controller.model, action == 'Offline' ? Adi2Model.dac : isNull);
      await cleanup(tester);
    });
  }

  testWidgets(
    'Frischer Status und alle Parameter sind vor Freigabe erforderlich',
    (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      receive(polarity: 0);
      void status() => host.packets.add(
        Uint8List.fromList([
          0xf0,
          ...rmeVendor,
          0x72,
          Adi2Cmd.status,
          ...List.filled(24, 0),
          0xf7,
        ]),
      );
      status();
      controller.selectedOutput = 3;
      host.drop();
      await controller.connectHost(credentials);
      receive(volume: -700, polarity: 2);
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.hostReconnecting, isTrue);
      status();
      await tester.pump(const Duration(milliseconds: 150));
      expect(controller.hostReconnecting, isFalse);
      expect(controller.value(3, OutIdx.volume), -700);
      expect(controller.value(3, OutIdx.polarity), 2);
      expect(controller.selectedOutput, 3);
      await cleanup(tester);
    },
  );

  testWidgets(
    'Gedrücktgehaltene Lautstärketaste läuft nach dem Abgleich nicht weiter',
    (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      receive();
      controller.selectedOutput = 3;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: OutputsPage(ctrl: controller)),
        ),
      );
      final plus = find.descendant(
        of: find.byKey(const ValueKey('output-volume-buttons')),
        matching: find.byIcon(Icons.add),
      );
      final gesture = await tester.startGesture(tester.getCenter(plus));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(host.sent.any((p) => p[5] == Adi2Cmd.paramsToDevice), isTrue);
      host.drop();
      await controller.connectHost(credentials);
      receive(volume: -700);
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.isConnected, isTrue);
      final writes = host.sent
          .where((p) => p[5] == Adi2Cmd.paramsToDevice)
          .length;
      await tester.pump(const Duration(seconds: 1));
      expect(controller.volGuard.isIdle, isTrue);
      expect(
        host.sent.where((p) => p[5] == Adi2Cmd.paramsToDevice),
        hasLength(writes),
      );
      await gesture.up();
      await tester.pumpWidget(const SizedBox());
      await cleanup(tester);
    },
  );

  testWidgets('Neuer Abriss verlängert die ursprüngliche Frist nicht', (
    tester,
  ) async {
    await controller.start();
    await controller.connectHost(credentials);
    receive();
    host.drop();
    await tester.pump(const Duration(seconds: 6));
    await controller.connectHost(credentials);
    host.drop();
    await tester.pump(const Duration(seconds: 4));
    expect(controller.model, isNull);
    expect(controller.hostReconnecting, isFalse);
    await cleanup(tester);
  });

  testWidgets('Anderes Gerät oder Modell löscht die alte Anzeige', (
    tester,
  ) async {
    await controller.start();
    await controller.connectHost(credentials);
    receive();
    host.drop();
    host.nextDeviceName = 'ADI-2 DAC (12345678)';
    await controller.connectHost(credentials);
    expect(controller.hostReconnecting, isFalse);
    expect(controller.model, isNull);
    expect(controller.state, ConnState.waitingForDevice);
    receive(id: 0x71);
    expect(controller.model, Adi2Model.dac);
    host.drop();
    await controller.connectHost(credentials);
    receive(id: 0x73); // Gleicher USB-Name, andere Protokoll-ID.
    expect(controller.hostReconnecting, isFalse);
    expect(controller.model, Adi2Model.pro4);
    expect(controller.device, isNotNull);
    await cleanup(tester);
  });

  testWidgets(
    'Hauptansicht bleibt mit übersetztem Neuverbindungsstatus stehen',
    (tester) async {
      final language = AppLang.instance.language;
      addTearDown(() => AppLang.instance.language = language);
      AppLang.instance.language = AppLanguage.de;
      await controller.start();
      await controller.connectHost(credentials);
      receive();
      final np = NowPlaying();
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(ctrl: controller, np: np),
        ),
      );
      await tester.pump();
      host.failConnect = true;
      host.drop();
      await tester.pump();
      expect(find.text('ADI-2 Pro EX'), findsOneWidget);
      expect(find.text('Verbinde neu …'), findsOneWidget);
      expect(find.byType(ConnectPage), findsNothing);
      expect(find.byKey(const ValueKey('host-badge-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('client-badge')), findsOneWidget);
      expect(find.text('CLIENT'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is IgnorePointer && w.ignoring),
        findsWidgets,
      );
      AppLang.instance.language = AppLanguage.en;
      controller.notifyListeners();
      await tester.pump();
      expect(find.text('Reconnecting…'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      np.dispose();
      await cleanup(tester);
    },
  );

  test(
    'Änderungen anderer Host-Clients kommen als normale Geräteantworten an',
    () async {
      await controller.start();
      await controller.connectHost(credentials);
      void receive(int volume, int polarity) {
        final packet = buildSetParams(0x72, [
          Adi2Param(3, OutIdx.volume, volume),
          Adi2Param(3, OutIdx.polarity, polarity),
        ]).single..[5] = Adi2Cmd.paramsToRemote;
        host.packets.add(packet);
      }

      receive(-500, 0);
      receive(-600, 2);
      expect(controller.value(3, OutIdx.volume), -600);
      expect(controller.value(3, OutIdx.polarity), 2);
      expect(controller.volGuard.isIdle, isTrue);
      receive(-550, 1);
      expect(controller.value(3, OutIdx.volume), -550);
      expect(controller.value(3, OutIdx.polarity), 1);
      expect(host.connected, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 650));
    },
  );

  test('Presetantworten anderer Clients verunreinigen den eigenen Lesevorgang nicht', () async {
    await controller.start();
    await controller.connectHost(credentials);
    final initial = buildSetParams(0x72, [
      const Adi2Param(3, OutIdx.volume, -500),
    ]).single..[5] = Adi2Cmd.paramsToRemote;
    host.packets.add(initial);
    void response(int n, int gain) {
      final packet = buildSetParams(0x72, [
        Adi2Param(Adi2Addr.presetEqL, EqIdx2.presetFlags, (n << 4) | 1),
        Adi2Param(Adi2Addr.presetEqL, 4, gain),
        Adi2Param(Adi2Addr.presetEqR, 4, -gain),
      ]).single..[5] = Adi2Cmd.paramsToRemote;
      host.packets.add(packet);
    }

    host.onSend = (bytes) {
      if (bytes[5] != Adi2Cmd.request || bytes[6] < 0x0a || bytes[6] > 0x1d) {
        return;
      }
      final n = bytes[6] - 0x0a;
      response((n + 1) % 20, 99); // Antwort auf fremde Abfrage vor unserer.
      void ownResponse() {
        response(n, n + 1);
        response((n + 1) % 20, 99); // Fremde Antwort nach unserer.
      }

      if (n == 0) {
        // Gemeinsame Warteschlange plus Statuspause dürfen länger als 2 s dauern.
        Timer(const Duration(milliseconds: 2100), ownResponse);
      } else {
        ownResponse();
      }
    };
    final presets = await controller.readEqPresets();
    expect(presets, hasLength(20));
    for (var n = 0; n < 20; n++) {
      expect(presets[n].left[4], n + 1);
      expect(presets[n].right[4], -n - 1);
    }
  });

  test('busy erklärt das Clientlimit auf Deutsch und Englisch', () {
    final previous = AppLang.instance.language;
    addTearDown(() => AppLang.instance.language = previous);
    AppLang.instance.language = AppLanguage.de;
    expect(
      hostErrorText('FormatException: busy'),
      'Zu viele Clients am Host verbunden (maximal 4)',
    );
    AppLang.instance.language = AppLanguage.en;
    expect(
      hostErrorText('FormatException: busy'),
      'Too many clients connected to the host (maximum 4)',
    );
    expect(hostErrorText('usb_busy'), 'USB MIDI is busy on the host');
  });

  test('USB übernimmt eine bestehende Host-Sitzung', () async {
    await controller.start();
    await controller.connectHost(credentials);
    final usb = MidiDevice(
      'usb',
      'ADI-2 DAC (12345678)',
      MidiDeviceType.serial,
      false,
    );
    midi.available = [usb];
    // Derselbe Weg wie das MIDI-Setup-Ereignis bzw. der automatische Retry.
    controller.setHostForeground(true);
    await Future<void>.delayed(Duration.zero);
    expect(controller.viaHost, isFalse);
    expect(host.connected, isFalse);
    expect(midi.connected, [usb]);
  });

  testWidgets(
    'HOST ersetzt OFFLINE und bleibt in der Kopfzeile kollisionsfrei',
    (tester) async {
      await controller.start();
      await controller.connectHost(credentials);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 328,
              child: HomeHeaderRow(
                title: const Text('ADI-2'),
                badge: connectionBadge(controller),
                actions: Row(
                  key: const Key('actions'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const HostBadge(),
                    const SizedBox(width: 164, height: 44),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('host-badge')), findsOneWidget);
      expect(find.byKey(const ValueKey('offline-badge')), findsNothing);
      final badge = tester.getRect(find.byKey(const ValueKey('host-badge')));
      expect(connectionBadge(controller), isNull);
      expect(
        badge.left,
        greaterThanOrEqualTo(tester.getRect(find.text('ADI-2')).right),
      );
      expect(find.text('HOST'), findsOneWidget);
      expect(find.text('Computer'), findsNothing);
      expect(badge.height, 34);
      expect(tester.takeException(), isNull);
      controller.dispose();
      disposed = true;
    },
  );

  testWidgets('Langdruck-Menü entfernt die Kopplung und trennt', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await controller.start();
    await controller.savePairedHost(credentials);
    await controller.connectHost(credentials);
    expect(controller.hostId, credentials.host.id);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showHostMenu(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('host-menu-manage')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('host-menu-forget')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('host-menu-forget-confirm')));
    await tester.pumpAndSettle();
    expect(controller.pairedHosts, isEmpty);
    expect(controller.viaHost, isFalse);
    controller.dispose();
    disposed = true;
  });

  test(
    'Pausierte Host-Verbindung verbindet nicht automatisch, Fortsetzen schon',
    () async {
      SharedPreferences.setMockInitialValues({});
      await controller.start();
      await controller.savePairedHost(credentials);
      await controller.connectHost(credentials);
      expect(controller.viaHost, isTrue);
      receive();
      await controller.pauseHost();
      expect(controller.model, isNull);
      expect(controller.hostReconnecting, isFalse);
      expect(controller.viaHost, isFalse);
      expect(controller.hostPaused, isTrue);
      controller.setHostForeground(true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.viaHost, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool('host_paused'),
        isTrue,
      );
      await controller.resumeHost();
      expect(controller.hostPaused, isFalse);
      expect(controller.viaHost, isTrue);
    },
  );
}
