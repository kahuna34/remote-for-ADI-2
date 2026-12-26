part of '../home_page.dart';

/// Shared desktop navigation for the native host and browser client.
class _DesktopShell extends StatefulWidget {
  const _DesktopShell({
    required this.ctrl,
    required this.np,
    required this.analyzer,
  });
  final Adi2Controller ctrl;
  final NowPlaying np;
  final AnalyzerController analyzer;

  @override
  State<_DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<_DesktopShell> {
  String _page = 'overview';
  int? _eqTarget;

  @override
  Widget build(BuildContext context) {
    final c = widget.ctrl;
    final ready = c.hasDeviceDisplay && c.variant != null;
    final outputs = c.variant == null ? <OutputInfo>[] : outputsFor(c.variant!);
    final selected =
        outputs.where((o) => o.address == c.selectedOutput).firstOrNull ??
        outputs.lastOrNull;
    final entries = <(String, String, IconData)>[
      ('overview', tr('Übersicht'), Icons.dashboard_outlined),
      if (c.variant?.hasInput == true) ('inputs', tr('Eingänge'), Icons.input),
      ('outputs', tr('Ausgänge'), Icons.speaker_outlined),
      ('eq', tr('EQ'), Icons.show_chart),
      if (kIsWeb) ('analyzer', tr('Analyzer'), Icons.graphic_eq),
      ('setups', tr('Setups'), Icons.save_outlined),
      ('device', tr('Gerät'), Icons.tune),
      ('status', tr('Status'), Icons.monitor_heart_outlined),
    ];
    final index = entries.indexWhere((e) => e.$1 == _page);
    final page = index < 0 ? 'overview' : _page;
    Widget content;
    if (!ready) {
      content = ConnectPage(ctrl: c, np: widget.np, analyzer: widget.analyzer);
    } else {
      final output = selected!;
      content = switch (page) {
        'outputs' => OutputsPage(
          key: const ValueKey('desktop-outputs-page'),
          ctrl: c,
          desktopAnalyzer: widget.analyzer,
          desktopNowPlaying: widget.np,
          desktopOutputsOnly: true,
        ),
        'inputs' => InputPage(
          ctrl: c,
          desktopAnalyzer: widget.analyzer,
          desktop: true,
          onEq: () => setState(() {
            _eqTarget = Adi2Addr.input;
            _page = 'eq';
          }),
        ),
        'eq' => SetupsPage(
          key: ValueKey(('desktop-eq-workspace', c.variant)),
          ctrl: c,
          desktopEq: true,
          initialTarget: _eqTarget ?? output.address,
        ),
        'setups' => SetupsPage(
          key: ValueKey(('desktop-setups-workspace', c.variant)),
          ctrl: c,
          desktopSetups: true,
        ),
        'device' => DevicePage(
          ctrl: c,
          desktop: true,
          analyzer: widget.analyzer,
        ),
        'status' => StatusPage(ctrl: c, desktop: true),
        'analyzer' => DesktopAnalyzerWindow(
          deviceController: c,
          controller: widget.analyzer,
        ),
        _ => DesktopOverview(
          ctrl: c,
          np: widget.np,
          analyzer: widget.analyzer,
          onManageSetups: () => setState(() => _page = 'setups'),
        ),
      };
    }
    content = Focus(
      onKeyEvent: (_, event) => handleDesktopEqHistoryKey(
        c.existingEqHistory(c.selectedOutput ?? Adi2Addr.line),
        event,
      ),
      child: content,
    );
    return Theme(
      data: desktopPopupTheme(context),
      child: Scaffold(
        key: const ValueKey('desktop-shell'),
        body: SafeArea(
          child: Column(
            children: [
              _DesktopHeader(
                ctrl: c,
                np: widget.np,
                analyzer: widget.analyzer,
                onAllSettings: () => showAppSettings(
                  context,
                  ctrl: c,
                  np: widget.np,
                  analyzer: widget.analyzer,
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 104,
                      child: Container(
                        key: const ValueKey('desktop-navigation'),
                        color: const Color(0xFF20272E),
                        child: Column(
                          children: [
                            Expanded(
                              child: ListView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 18,
                                ),
                                children: [
                                  for (final e in entries)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: Container(
                                        height: 64,
                                        decoration: BoxDecoration(
                                          color: page == e.$1
                                              ? Palette.amber.withValues(
                                                  alpha: 0.05,
                                                )
                                              : Colors.transparent,
                                          border: Border.all(
                                            color: page == e.$1
                                                ? Palette.amber.withValues(
                                                    alpha: 0.2,
                                                  )
                                                : Colors.transparent,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            9,
                                          ),
                                        ),
                                        child: InkWell(
                                          key: ValueKey('desktop-nav-${e.$1}'),
                                          borderRadius: BorderRadius.circular(
                                            9,
                                          ),
                                          onTap: () {
                                            c.stopAllVolumeRamps();
                                            setState(() {
                                              _page = e.$1;
                                              if (e.$1 == 'eq') {
                                                _eqTarget = null;
                                              }
                                            });
                                          },
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              Icon(
                                                e.$3,
                                                size: 21,
                                                color: page == e.$1
                                                    ? Palette.amber
                                                    : Palette.muted,
                                              ),
                                              const SizedBox(height: 8),
                                              Text(
                                                e.$2,
                                                maxLines: 1,
                                                style: dts(
                                                  10,
                                                  color: page == e.$1
                                                      ? Palette.amber
                                                      : Palette.muted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (!kIsWeb)
                              Padding(
                                padding: EdgeInsets.only(
                                  bottom: c.offline ? 18 : 10,
                                ),
                                child: _DesktopDemoButton(ctrl: c),
                              ),
                            if (!c.offline)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 18),
                                child: Text(
                                  c.viaHost ? '• HOST' : '• USB',
                                  style: dts(9, color: Palette.green),
                                ),
                              ),
                            if (!kIsWeb &&
                                defaultTargetPlatform == TargetPlatform.linux &&
                                DesktopHostActions.maybeOf(context)?.onQuit !=
                                    null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
                                child: Tooltip(
                                  message: tr(
                                    'Beendet den Host ganz. Fenster schließen blendet ihn nur aus.',
                                  ),
                                  child: InkWell(
                                    key: const ValueKey('linux-quit'),
                                    borderRadius: BorderRadius.circular(9),
                                    onTap: DesktopHostActions.maybeOf(context)!
                                        .onQuit,
                                    child: SizedBox(
                                      height: 64,
                                      width: double.infinity,
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          const Icon(
                                            Icons.power_settings_new,
                                            size: 21,
                                            color: Palette.muted,
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            tr('Host beenden'),
                                            style: dts(
                                              10,
                                              color: Palette.muted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: IgnorePointer(
                        ignoring: c.hostReconnecting,
                        child: Opacity(
                          opacity: c.hostReconnecting ? 0.65 : 1,
                          child: content,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!_DesktopConnectionStatus.hideConnectedHost(
                c,
                DesktopHostActions.maybeOf(context),
              )) ...[
                const Divider(height: 1),
                _DesktopConnectionStatus(ctrl: c),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopConnectionStatus extends StatelessWidget {
  const _DesktopConnectionStatus({required this.ctrl});
  final Adi2Controller ctrl;
  static bool hideConnectedHost(
    Adi2Controller ctrl,
    DesktopHostActions? actions,
  ) =>
      ctrl.viaHost &&
      !ctrl.offline &&
      !ctrl.hostReconnecting &&
      !ctrl.host.deviceChanging &&
      !(ctrl.usesLocalHost && actions?.deviceChanging == true) &&
      !(ctrl.usesLocalHost && actions?.deviceNotice == true) &&
      ctrl.state == ConnState.connected &&
      ctrl.variant != null &&
      ctrl.host.deviceConnected;
  @override
  Widget build(BuildContext context) {
    final actions = DesktopHostActions.maybeOf(context);
    final waiting =
        !ctrl.offline &&
        (ctrl.hostReconnecting ||
            ctrl.host.deviceChanging ||
            (ctrl.usesLocalHost && actions?.deviceChanging == true) ||
            ctrl.state == ConnState.connecting ||
            ctrl.state == ConnState.waitingForDevice);
    final connected =
        !ctrl.offline &&
        ctrl.state == ConnState.connected &&
        ctrl.variant != null &&
        (!ctrl.viaHost || ctrl.host.deviceConnected);
    final text = ctrl.offline
        ? tr('OFFLINE')
        : ctrl.viaHost &&
              ctrl.host.connected &&
              !ctrl.host.deviceConnected &&
              !ctrl.host.deviceChanging
        ? tr('Am Host wurde kein ADI-2 gefunden')
        : ctrl.hostReconnecting
        ? tr('Verbinde neu …')
        : waiting
        ? tr('Verbinde …')
        : !connected
        ? tr('Getrennt')
        : ctrl.usesLocalHost && actions?.deviceNotice == true
        ? tr('Gerät gewechselt')
        : ctrl.viaHost
        ? tr('Verbunden')
        : tr('Verbunden über USB');
    return Container(
      key: const ValueKey('desktop-connection-status'),
      height: 30,
      color: Palette.surf,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        children: [
          Icon(
            Icons.circle,
            key: const ValueKey('desktop-connection-status-dot'),
            size: 7,
            color: waiting
                ? Palette.amber
                : connected
                ? Palette.green
                : Palette.red,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: dts(10, color: Palette.muted),
            ),
          ),
        ],
      ),
    );
  }
}

enum _DesktopDemoAction { exit }

/// Demo jederzeit starten, auch wenn ein ADI-2 angeschlossen ist.
class _DesktopDemoButton extends StatelessWidget {
  const _DesktopDemoButton({required this.ctrl});
  final Adi2Controller ctrl;

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    // Rechts neben dem Knopf, unten bündig: das Menü verdeckt weder den
    // Knopf noch die HOST-Anzeige darunter.
    final rect = Rect.fromPoints(
      box.localToGlobal(Offset.zero, ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
    final active = ctrl.offline;
    final value = await showMenu<Object>(
      context: context,
      color: Palette.surf,
      position: RelativeRect.fromLTRB(
        rect.right + 14,
        rect.bottom,
        overlay.size.width - rect.right - 14,
        overlay.size.height - rect.bottom,
      ),
      items: [
        for (final model in supportedModels)
          PopupMenuItem(
            key: ValueKey('desktop-demo-${model.name}'),
            value: model,
            height: 36,
            child: Text(model.name, style: dts(12)),
          ),
        if (active) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            key: const ValueKey('desktop-demo-exit-menu'),
            value: _DesktopDemoAction.exit,
            height: 36,
            child: Row(
              children: [
                const Icon(Icons.logout, size: 16, color: Palette.red),
                const SizedBox(width: 8),
                Text(tr('Demo beenden'), style: dts(12, color: Palette.red)),
              ],
            ),
          ),
        ],
      ],
    );
    if (value is SupportedModel) {
      await ctrl.startOffline(value.variant, label: value.name);
    } else if (value == _DesktopDemoAction.exit) {
      await ctrl.leaveOffline();
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = ctrl.offline;
    final color = active ? Palette.amber : Palette.muted;
    return Tooltip(
      message: tr('Demo starten'),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: const ValueKey('desktop-demo-button'),
          borderRadius: BorderRadius.circular(5),
          onTap: () => unawaited(_open(context)),
          child: Container(
            width: 58,
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: active ? Palette.amber : Palette.line),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr('Demo'),
                  style: dts(10, weight: 600, color: color, height: 1.15),
                ),
                Text(
                  tr('Modus'),
                  style: dts(10, weight: 600, color: color, height: 1.15),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
