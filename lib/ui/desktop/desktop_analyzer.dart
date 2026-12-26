part of '../analyzer_panel.dart';

/// The same desktop analyzer card in the shared auxiliary process. Fit the
/// toolbar as a whole when the native window reaches its minimum size.
class DesktopAnalyzerWindow extends StatelessWidget {
  const DesktopAnalyzerWindow({
    super.key,
    required this.deviceController,
    this.controller,
  });
  final Adi2Controller deviceController;
  final AnalyzerController? controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = math.min(
        1.0,
        math.min(box.maxWidth / 640, box.maxHeight / 300),
      );
      return FittedBox(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: box.maxWidth / scale,
          height: box.maxHeight / scale,
          child: AnalyzerPanel(
            controller: controller,
            deviceController: deviceController,
            expanded: true,
            desktopOverview: true,
            desktopPeaks: true,
            allowFullscreen: false,
            padding: EdgeInsets.zero,
          ),
        ),
      );
    },
  );
}

extension _DesktopAnalyzer on _AnalyzerPanelState {
  Widget _buildDesktopAnalyzer(BuildContext context) => _DesktopAnalyzerView(
    controller: _controller,
    deviceController: widget.deviceController,
    np: widget.np,
    routing: _routing,
    onFullscreen: widget.allowFullscreen ? () => _open() : null,
    onSettings: (anchor) => _showControls(desktopAnchor: anchor),
  );
}

/// Shared presentation; capture ownership stays with panel/fullscreen.
class _DesktopAnalyzerView extends StatelessWidget {
  const _DesktopAnalyzerView({
    required this.controller,
    required this.deviceController,
    required this.np,
    required this.routing,
    required this.onSettings,
    this.onFullscreen,
    this.fullscreen = false,
  });
  final AnalyzerController controller;
  final Adi2Controller? deviceController;
  final NowPlaying? np;
  final AnalyzerRouting routing;
  final ValueChanged<Rect> onSettings;
  final VoidCallback? onFullscreen;
  final bool fullscreen;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('desktop-analyzer-card'),
    decoration: BoxDecoration(
      color: Palette.surf,
      border: Border.all(color: Palette.line),
      borderRadius: BorderRadius.circular(12),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: ListenableBuilder(
      listenable: Listenable.merge([
        controller.presentation,
        AppSettings.instance,
        ?deviceController,
      ]),
      builder: (context, _) {
        final hasData =
            controller.frame != null &&
            (controller.status == AnalyzerStatus.running ||
                controller.status == AnalyzerStatus.silent);
        final source = analyzerLoopbackSource(deviceController);
        final sourceHint = _analyzerSourceHint(controller, deviceController);
        final sourceName = controller.captureChannels > 2
            ? analyzerDesktopCaptureSourceLabel(
                deviceController,
                controller.captureChannels,
                controller.sourcePair,
              )
            : dacSpdifInputLabel(deviceController) ??
                  source?.name ??
                  tr('USB 1/2');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnalyzerCaptureSource(
              controller: controller,
              ctrl: deviceController,
              desktop: true,
            ),
            SizedBox(
              height: 32,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${tr('Analyzer')} · ${dacSpdifInputLabel(deviceController) ?? trf('Loopback: {Quelle}', {'Quelle': sourceName})}',
                      key: const ValueKey('desktop-analyzer-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: dts(16, weight: 600, narrow: true),
                    ),
                  ),
                  Container(
                    key: const ValueKey('desktop-analyzer-mode'),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      border: Border.all(color: Palette.line),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        for (final bars in [true, false])
                          SizedBox(
                            width: 60,
                            height: 28,
                            child: TextButton(
                              key: ValueKey(
                                bars
                                    ? 'desktop-analyzer-bars'
                                    : 'desktop-analyzer-line',
                              ),
                              style: TextButton.styleFrom(
                                minimumSize: Size.zero,
                                padding: EdgeInsets.zero,
                                shape: const RoundedRectangleBorder(),
                                side: BorderSide(
                                  color: controller.bars == bars
                                      ? Palette.amber
                                      : Palette.line,
                                ),
                                backgroundColor: controller.bars == bars
                                    ? Palette.surf2
                                    : Colors.transparent,
                                foregroundColor: controller.bars == bars
                                    ? Palette.amber
                                    : Palette.muted,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () => controller.setBars(bars),
                              child: Text(
                                bars ? tr('Balken') : tr('Linie'),
                                style: dts(
                                  10,
                                  color: controller.bars == bars
                                      ? Palette.amber
                                      : Palette.muted,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  DesktopToggle(
                    key: const ValueKey('analyzer-peak-hold'),
                    label: tr('Peak hold'),
                    value: controller.peakHold,
                    onChanged: controller.setPeakHold,
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    key: const ValueKey('analyzer-peak-reset'),
                    tooltip: tr('Zurücksetzen'),
                    constraints: const BoxConstraints.tightFor(
                      width: 26,
                      height: 26,
                    ),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.restart_alt, size: 17),
                    onPressed: controller.peakHold
                        ? controller.resetPeaks
                        : null,
                  ),
                  const SizedBox(width: 8),
                  Text('dBFS', style: dts(10, color: Palette.muted)),
                  const SizedBox(width: 8),
                  if (onFullscreen != null)
                    IconButton(
                      key: ValueKey(
                        fullscreen
                            ? 'desktop-analyzer-fullscreen-exit'
                            : 'desktop-analyzer-fullscreen',
                      ),
                      tooltip: fullscreen
                          ? tr('Vollbild schließen')
                          : tr('Vollbild'),
                      constraints: const BoxConstraints.tightFor(
                        width: 26,
                        height: 26,
                      ),
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(
                        fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                        size: 18,
                        color: Palette.muted,
                      ),
                      onPressed: onFullscreen,
                    ),
                  Builder(
                    builder: (anchorContext) => IconButton(
                      key: const ValueKey('desktop-analyzer-settings'),
                      tooltip: tr('Analyzer-Einstellungen'),
                      constraints: const BoxConstraints.tightFor(
                        width: 26,
                        height: 26,
                      ),
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(
                        Icons.settings_outlined,
                        size: 16,
                        color: Palette.muted,
                      ),
                      onPressed: () {
                        onSettings(desktopPopupAnchor(anchorContext));
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            if (hasData && sourceHint != null)
              _AnalyzerSourceHint(
                sourceHint,
                short: controller.spdifInputWarning(
                  deviceController,
                  short: true,
                ),
                compact: true,
                onTap:
                    deviceController != null &&
                        deviceController!.host.linuxAudio?['enabled'] == true &&
                        dacSpdifLockedRate(deviceController) != null
                    ? () => setLinuxAudio(
                        context,
                        deviceController!.host,
                        rate: dacSpdifLockedRate(deviceController),
                        follow: true,
                      )
                    : null,
              ),
            Expanded(
              child: SizedBox.expand(
                key: const ValueKey('desktop-analyzer-spectrum'),
                child: hasData
                    ? _AnalyzerSpectrum(
                        controller: controller,
                        compact: true,
                        desktop: true,
                        deviceController: deviceController,
                        np: np,
                      )
                    : AnalyzerDisplay(
                        controller: controller,
                        desktopPeaks: true,
                        spectrumOnly: true,
                        showLevelValues: false,
                        deviceController: deviceController,
                        routing: routing,
                        np: np,
                      ),
              ),
            ),
          ],
        );
      },
    ),
  );
}
