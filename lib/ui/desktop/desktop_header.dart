part of '../home_page.dart';

class _DesktopHeader extends StatelessWidget {
  const _DesktopHeader({
    required this.ctrl,
    required this.np,
    required this.analyzer,
    required this.onAllSettings,
  });
  final AnalyzerController analyzer;
  final VoidCallback onAllSettings;
  final Adi2Controller ctrl;
  final NowPlaying np;

  @override
  Widget build(BuildContext context) {
    final actions = DesktopHostActions.maybeOf(context);
    final v = ctrl.variant;
    final defs = v == null ? <ParamDef>[] : deviceParams(v);
    String deviceValue(int index) {
      final def = defs.where((d) => d.index == index).firstOrNull;
      final raw = ctrl.value(Adi2Addr.device, index);
      return def == null || raw == null ? '–' : def.format(raw);
    }

    final deviceMenu =
        (ctrl.offline &&
            ctrl.demoDevices.isNotEmpty &&
            ((actions?.devices.isNotEmpty ?? false) ||
                ctrl.devices.isNotEmpty)) ||
        (ctrl.usesLocalHost
            ? actions != null &&
                  actions.devices.length > 1 &&
                  actions.onSelectDevice != null
            : ctrl.viaHost &&
                  ctrl.host.credentials?.targetDevice == null &&
                  ctrl.host.devices.length > 1);
    const brandWidth = 200.0;
    final deviceWidth = deviceMenu ? 230.0 : 156.0;
    final signalWidth = deviceMenu ? 126.0 : 200.0;
    double textWidth(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width.ceilToDouble();
      painter.dispose();
      return width;
    }

    final hostWidth =
        textWidth(
          ctrl.usesLocalHost ? 'HOST' : 'CLIENT',
          dts(10, weight: 700, spacing: 1),
        ) +
        18; // Padding and border.
    final buttonStyle = dts(11, weight: 600, spacing: 0);
    // Icon (16), gap (8), horizontal padding (20).
    final pairWidth = textWidth(tr('Client koppeln'), buttonStyle) + 44;
    final exitWidth = textWidth(tr('Beenden'), buttonStyle) + 44;
    // Cover/controls/gaps (196) plus a readable minimum for the track text (64).
    const playerWidth = 260.0;
    final singleRowWidth =
        math.max(
          1320.0,
          40 +
              brandWidth +
              deviceWidth +
              signalWidth +
              3 * 16 +
              24 +
              playerWidth +
              hostWidth +
              12 +
              (kIsWeb ? 0 : 120 + 16 + pairWidth + 16) +
              32,
        ) +
        (ctrl.offline ? 8 + exitWidth : 0);
    return LayoutBuilder(
      builder: (context, box) {
        // Demo adds only the exit button and its gap to the required width.
        final twoRows = box.maxWidth < singleRowWidth;
        final brand = SizedBox(
          width: brandWidth,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Remote for ADI-2'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: dts(21, weight: 600, height: 1.2),
              ),
              SizedBox(height: 28, child: DesktopDesignSwitch(ctrl: ctrl)),
            ],
          ),
        );
        final device = SizedBox(
          width: deviceWidth,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DesktopDeviceChoice(
                key: const ValueKey('desktop-header-device-choice'),
                host: ctrl.viaHost && !ctrl.usesLocalHost ? ctrl.host : null,
                local: ctrl.usesLocalHost,
                controller: ctrl,
                child: Text(
                  ctrl.deviceLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: dts(14, weight: 600),
                ),
              ),
            ],
          ),
        );
        final signal = SizedBox(
          width: signalWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '${ctrl.status?.internalRate ?? deviceValue(DevIdx.sampleRate)} · ${tr(ctrl.status?.clockSourceName ?? deviceValue(DevIdx.clockSource))}',
                  key: const ValueKey('desktop-signal-info'),
                  maxLines: 1,
                  style: dts(
                    15,
                    weight: 600,
                    // Avoid inherited tracking outside the fitted line bounds.
                    spacing: 0,
                    color: desktopClockColor(ctrl) ?? Palette.muted,
                  ),
                ),
              ),
              if (desktopSrcMode(ctrl) case final mode?)
                Text(
                  switch (mode) {
                    1 => tr('SRC: AES'),
                    2 => tr('SRC: SPDIF'),
                    _ => tr('SRC: aus'),
                  },
                  key: const ValueKey('desktop-src-status'),
                  style: dts(10, color: Palette.muted, height: 1, spacing: 0),
                ),
              if (desktopUsedDigitalLocks(ctrl) case final locks
                  when locks.isNotEmpty)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    locks.length == 1 &&
                            ctrl.status?.clockSourceName !=
                                (locks.single == 'ADAT'
                                    ? 'SPDIF'
                                    : locks.single)
                        ? trf(
                            '{source} nur Lock – Clock auf {clock} stellen für Sync',
                            {
                              'source': locks.single,
                              'clock': locks.single == 'ADAT'
                                  ? 'SPDIF'
                                  : locks.single,
                            },
                          )
                        : trf('{source} nur Lock – Clock-Einstellung prüfen', {
                            'source': locks.join(' / '),
                          }),
                    key: const ValueKey('desktop-digital-lock-warning'),
                    // SRC and both warnings must fit below the signal row
                    // within the fixed header, including the bundled fonts.
                    style: dts(
                      10,
                      color: desktopLockColor,
                      height: 1,
                      spacing: 0,
                    ),
                  ),
                ),
              if (ctrl.usbClockWarning)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    tr('USB stumm: Clock nicht intern'),
                    key: const ValueKey('desktop-usb-clock-warning'),
                    style: dts(10, color: Palette.amber, height: 1, spacing: 0),
                  ),
                ),
            ],
          ),
        );
        final player = Expanded(
          child: SizedBox(
            height: 44,
            child: kIsWeb
                ? const SizedBox.shrink()
                : _DesktopPlayer(ctrl: ctrl, np: np),
          ),
        );
        final host = InkWell(
          key: const ValueKey('desktop-host-choice'),
          onTap: ctrl.canSelectDesktopHost
              ? () {
                  ctrl.stopAllVolumeRamps();
                  showHostConnect(context, ctrl);
                }
              : null,
          child: Container(
            key: ValueKey(ctrl.usesLocalHost ? 'host-badge' : 'client-badge'),
            height: 24,
            width: hostWidth,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: (ctrl.usesLocalHost ? Palette.green : Palette.client)
                  .withValues(alpha: 0.05),
              border: Border.all(
                color: (ctrl.usesLocalHost ? Palette.green : Palette.client)
                    .withValues(alpha: 0.25),
              ),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              ctrl.usesLocalHost ? 'HOST' : 'CLIENT',
              style: dts(
                10,
                weight: 700,
                spacing: 1,
                color: ctrl.usesLocalHost ? Palette.green : Palette.client,
              ),
            ),
          ),
        );
        final clients = SizedBox(
          width: 120,
          child: Text(
            actions == null
                ? '–'
                : !ctrl.usesLocalHost
                ? trf('{n} lokale Clients', {'n': actions.clientCount})
                : actions.clientCount == 1
                ? tr('1 Client verbunden')
                : trf('{n} Clients verbunden', {'n': actions.clientCount}),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: dts(11, color: Palette.muted),
          ),
        );
        final pair = OutlinedButton.icon(
          key: const ValueKey('desktop-pair-client'),
          onPressed: actions?.onPair,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 28),
            fixedSize: Size(pairWidth, 28),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: Palette.text,
            side: const BorderSide(color: Palette.line),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
          ),
          icon: const Icon(Icons.devices_outlined, size: 16),
          label: Text(tr('Client koppeln'), maxLines: 1, style: buttonStyle),
        );
        final settings = Builder(
          builder: (anchorContext) => IconButton(
            key: const ValueKey('desktop-settings'),
            tooltip: tr('App-Einstellungen'),
            constraints: const BoxConstraints.tightFor(width: 32, height: 28),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
              side: const BorderSide(color: Palette.line),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(7),
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.settings_outlined, size: 18),
            onPressed: () => _showDesktopSettings(
              anchorContext,
              ctrl,
              analyzer,
              onAllSettings,
            ),
          ),
        );
        final actionsRow = [
          host,
          const SizedBox(width: 12),
          if (!kIsWeb) ...[
            clients,
            const SizedBox(width: 16),
            pair,
            const SizedBox(width: 16),
          ],
          settings,
          if (ctrl.offline) ...[
            const SizedBox(width: 8),
            FilledButton.icon(
              key: const ValueKey('desktop-demo-exit'),
              onPressed: ctrl.leaveOffline,
              style: FilledButton.styleFrom(
                backgroundColor: Palette.red,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 28),
                fixedSize: Size(exitWidth, 28),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: buttonStyle,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              icon: const Icon(Icons.logout, size: 16),
              label: Text(tr('Beenden'), maxLines: 1),
            ),
          ],
        ];
        return SizedBox(
          key: const ValueKey('desktop-header'),
          height: twoRows ? 128 : 82,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: twoRows
                ? Column(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            brand,
                            const SizedBox(width: 16),
                            device,
                            const Spacer(),
                            ...actionsRow,
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 48,
                        child: Row(
                          children: [signal, const SizedBox(width: 16), player],
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      brand,
                      const SizedBox(width: 16),
                      device,
                      const SizedBox(width: 16),
                      signal,
                      const SizedBox(width: 16),
                      player,
                      const SizedBox(width: 24),
                      ...actionsRow,
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _DesktopPlayer extends StatelessWidget {
  const _DesktopPlayer({required this.ctrl, required this.np});
  final Adi2Controller ctrl;
  final NowPlaying np;

  @override
  Widget build(BuildContext context) => PlayerSourceView(
    np: np,
    deviceController: ctrl,
    builder: (context, source) {
      final info = source.info;
      final enabled = source.available && info?.hasContent == true;
      return Row(
        key: const ValueKey('desktop-player'),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: SizedBox(
              width: 44,
              height: 44,
              child: info?.art == null
                  ? const DecoratedBox(
                      key: ValueKey('desktop-player-cover'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color(0xFF6F5B40),
                            Color(0xFF343B40),
                            Color(0xFF1D2832),
                          ],
                        ),
                      ),
                      child: CustomPaint(painter: _DesktopCoverPainter()),
                    )
                  : Image.memory(
                      info!.art!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const Icon(Icons.music_note),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info?.title ?? tr('Player'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: dts(12),
                ),
                Text(
                  info?.artist ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: dts(10, color: Palette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          for (final control in [
            ('previous', Icons.skip_previous, tr('Vorheriger Titel')),
            (
              info?.playing == true ? 'pause' : 'play',
              info?.playing == true ? Icons.pause : Icons.play_arrow,
              tr('Abspielen'),
            ),
            ('next', Icons.skip_next, tr('Nächster Titel')),
          ]) ...[
            if (control.$1 != 'previous') const SizedBox(width: 12),
            IconButton(
              tooltip: control.$3,
              constraints: BoxConstraints.tightFor(
                width: control.$1 == 'previous' || control.$1 == 'next'
                    ? 32
                    : 40,
                height: control.$1 == 'previous' || control.$1 == 'next'
                    ? 32
                    : 40,
              ),
              style: IconButton.styleFrom(
                backgroundColor:
                    control.$1 == 'previous' || control.$1 == 'next'
                    ? Colors.transparent
                    : Palette.surf2,
                side: control.$1 == 'previous' || control.$1 == 'next'
                    ? BorderSide.none
                    : const BorderSide(color: Palette.line),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              padding: EdgeInsets.zero,
              iconSize: 22,
              onPressed: enabled ? () => source.command(control.$1) : null,
              icon: Icon(control.$2),
            ),
          ],
        ],
      );
    },
  );
}

class _DesktopCoverPainter extends CustomPainter {
  const _DesktopCoverPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = const Color(0x66E7C17B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7;
    canvas.drawCircle(
      Offset(size.width * 0.76, size.height * 0.76),
      size.width * 0.44,
      ink,
    );
    canvas.drawLine(
      Offset(size.width * 0.85, 0),
      Offset(size.width * 0.1, size.height),
      ink,
    );
  }

  @override
  bool shouldRepaint(_DesktopCoverPainter oldDelegate) => false;
}
