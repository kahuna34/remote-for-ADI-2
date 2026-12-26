import 'dart:math' as math;
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import 'desktop_popup.dart';
import '../../l10n/l10n.dart';

// Volume values and wheel steps are in 0.1 dB.
const desktopWheelRaiseBelow50 = 200;
const desktopWheelRaiseBelow30 = 120;
const desktopWheelRaiseBelow15 = 60;
const desktopWheelRaiseFrom15 = 30;

/// Upward budget, frozen at the first upward step of each wheel movement.
int desktopWheelRaiseLimit(int raw) => switch (raw) {
  < -500 => desktopWheelRaiseBelow50,
  < -300 => desktopWheelRaiseBelow30,
  < -150 => desktopWheelRaiseBelow15,
  _ => desktopWheelRaiseFrom15,
};

/// Accumulate high-resolution wheel fractions. On Windows the native host
/// supplies Flutter's scroll multiplier; DPI is applied exactly as by Flutter.
class DesktopScrollStepper extends StatefulWidget {
  const DesktopScrollStepper({
    super.key,
    required this.onStep,
    required this.child,
    this.maxUpSteps,
    this.maxUpStepsAtStart,
  });
  final ValueChanged<int>? onStep;
  final Widget child;
  final int? maxUpSteps;

  /// Takes precedence over [maxUpSteps]; evaluated once at the first up step.
  final int Function()? maxUpStepsAtStart;
  static const upPause = Duration(milliseconds: 300);
  @override
  State<DesktopScrollStepper> createState() => _DesktopScrollStepperState();
}

class _DesktopScrollStepperState extends State<DesktopScrollStepper> {
  double _delta = 0;
  Timer? _reset, _acceleration;
  int _upSteps = 0;
  int? _upLimit;
  bool _upStarted = false;
  int _lastDirection = 0;
  bool _fast = false;
  double? _windowsNotchPixels;
  bool _readingWindowsNotch = false;
  final _pendingScroll = <double>[];

  @override
  void initState() {
    super.initState();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      _readingWindowsNotch = true;
      unawaited(_readWindowsNotch());
    }
  }

  Future<void> _readWindowsNotch() async {
    try {
      final pixels = await const MethodChannel('adi2/host_window')
          .invokeMethod<num>('wheelNotchPixels');
      if (mounted && pixels != null && pixels > 0) {
        _windowsNotchPixels = pixels.toDouble();
      }
    } on MissingPluginException {
      // Embedders without normalization forward the native 120-unit raster.
    } on PlatformException {
      // Keep native-unit accumulation if the platform query is unavailable.
    } finally {
      _readingWindowsNotch = false;
      final pending = List<double>.of(_pendingScroll);
      _pendingScroll.clear();
      if (mounted) {
        for (final dy in pending) {
          _scroll(dy);
        }
      }
    }
  }

  @override
  void didUpdateWidget(DesktopScrollStepper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onStep == null) _clear();
  }

  void _clear() {
    _pendingScroll.clear();
    _delta = 0;
    _upSteps = 0;
    _upLimit = null;
    _upStarted = false;
    _lastDirection = 0;
    _fast = false;
    _reset?.cancel();
    _acceleration?.cancel();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  void _scroll(double dy) {
    if (widget.onStep == null || !dy.isFinite) return;
    if (_readingWindowsNotch) {
      _pendingScroll.add(dy);
      return;
    }
    _reset?.cancel();
    _reset = Timer(DesktopScrollStepper.upPause, _clear);
    if (_delta.sign != dy.sign) _delta = 0;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final extent = windows
        ? (_windowsNotchPixels == null
              ? 120.0
              : _windowsNotchPixels! / View.of(context).devicePixelRatio)
        : 20.0;
    _delta += !windows && dy.abs() >= 120 ? dy / 6 : dy;
    while (_delta.abs() + 1e-9 >= extent) {
      final direction = _delta < 0 ? 1 : -1;
      _delta += direction * extent;
      if (_delta.abs() < 1e-9) _delta = 0;
      if (direction > 0 && !_upStarted) {
        _upLimit = widget.maxUpStepsAtStart?.call() ?? widget.maxUpSteps;
        _upStarted = true;
      }
      final steps = _fast && direction == _lastDirection ? 3 : 1;
      _lastDirection = direction;
      _fast = true;
      _acceleration?.cancel();
      _acceleration = Timer(
        const Duration(milliseconds: 60),
        () => _fast = false,
      );
      for (var i = 0; i < steps; i++) {
        if (direction > 0 && _upLimit != null) {
          if (_upSteps >= _upLimit!) break;
          _upSteps++;
        }
        widget.onStep!(direction);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerSignal: (event) {
      if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        _scroll(event.scrollDelta.dy);
      });
    },
    child: widget.child,
  );
}

/// Keyboard-accessible desktop switch with the same geometry everywhere.
class DesktopToggle extends StatelessWidget {
  const DesktopToggle({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.tile = false,
    this.inlineTile = false,
    this.compactTile = false,
    this.compact = false,
    this.large = false,
    this.icon,
    this.color = Palette.amber,
    this.status,
    this.framed = true,
  });
  final String label;
  final bool value, tile, inlineTile, compactTile, framed, compact, large;
  final ValueChanged<bool>? onChanged;
  final IconData? icon;
  final Color color;
  final String? status;

  @override
  Widget build(BuildContext context) {
    final canvasScale =
        context.findAncestorWidgetOfExactType<DesktopTextScale>()?.scale ?? 1.0;
    final indicator = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: large ? 40 : (compact ? 26 : 34),
      height: large ? 26 : (compact ? 18 : 22),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: value ? color.withValues(alpha: 0.2) : Palette.bg,
        border: Border.all(color: value ? color : Palette.line),
        borderRadius: BorderRadius.circular(5),
      ),
      child: AnimatedAlign(
        duration: const Duration(milliseconds: 120),
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: large ? 16 : 12,
          height: large ? 18 : 14,
          decoration: BoxDecoration(
            color: value ? color : Palette.muted,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ),
    );
    final caption = Text(
      label,
      maxLines: tile || compact || large ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      style: dts(
        tile || large ? 12 : 11,
        weight: tile ? 600 : 400,
        color: value ? color : (large ? Palette.muted : Palette.text),
      ),
    );
    return Semantics(
      label: label,
      toggled: value,
      enabled: onChanged != null,
      child: TextButton(
        onPressed: onChanged == null ? null : () => onChanged!(!value),
        style: TextButton.styleFrom(
          // Keep fitted channel controls usable without desktop density
          // subtracting from their explicit minimum height.
          visualDensity: compact || large ? VisualDensity.standard : null,
          minimumSize: Size(
            0,
            tile
                ? (inlineTile ? (compactTile ? 36 : 44) : 80)
                : (large
                      ? math.max(40, 32 / canvasScale)
                      : (compact ? math.max(36, 28 / canvasScale) : 32)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 2),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: tile && framed ? Palette.surf2 : Colors.transparent,
          side: tile && framed
              ? const BorderSide(color: Palette.line)
              : BorderSide.none,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        child: ExcludeSemantics(
          child: Opacity(
            opacity: onChanged == null ? 0.4 : 1,
            child: tile && inlineTile
                ? Padding(
                    padding: EdgeInsets.fromLTRB(
                      8,
                      compactTile ? 4 : 6,
                      24,
                      compactTile ? 4 : 6,
                    ),
                    child: compactTile
                        ? Row(
                            children: [
                              indicator,
                              const SizedBox(width: 6),
                              Expanded(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      caption,
                                      const SizedBox(width: 6),
                                      Text(
                                        status ??
                                            (value ? tr('An') : tr('Aus')),
                                        style: dts(
                                          9,
                                          color: value ? color : Palette.muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              indicator,
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    caption,
                                    Text(
                                      status ?? (value ? tr('An') : tr('Aus')),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: dts(
                                        9,
                                        color: value ? color : Palette.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                  )
                : tile
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            indicator,
                            if (icon != null) ...[
                              const SizedBox(width: 4),
                              Icon(icon, size: 12, color: Palette.muted),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: caption,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          status ?? (value ? tr('An') : tr('Aus')),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: dts(9, color: value ? color : Palette.muted),
                        ),
                      ],
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      indicator,
                      if (label.isNotEmpty) ...[
                        SizedBox(width: compact ? 4 : 6),
                        Flexible(
                          child: compact || large
                              ? FittedBox(fit: BoxFit.scaleDown, child: caption)
                              : caption,
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Keep text readable when the desktop canvas is fitted into a smaller window.
class DesktopTextScale extends StatelessWidget {
  const DesktopTextScale({super.key, required this.scale, required this.child});
  final double scale;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        textScaler: _DesktopTextScaler(media.textScaler, scale),
      ),
      child: child,
    );
  }
}

class _DesktopTextScaler extends TextScaler {
  const _DesktopTextScaler(this.source, this.canvasScale);
  final TextScaler source;
  final double canvasScale;
  @override
  double scale(double fontSize) => source.scale(fontSize) / canvasScale;
  @override
  double get textScaleFactor => scale(14) / 14;
  @override
  bool operator ==(Object other) =>
      other is _DesktopTextScaler &&
      other.source == source &&
      other.canvasScale == canvasScale;
  @override
  int get hashCode => Object.hash(source, canvasScale);
}

/// A shared desktop canvas keeps the approved layouts usable down to 1100×700.
class DesktopPageFrame extends StatelessWidget {
  const DesktopPageFrame({
    super.key,
    required this.title,
    required this.child,
    this.actions,
    this.titleAccessory,
    this.compactHeader = false,
  });
  final String? title;
  final Widget child;
  final Widget? actions, titleAccessory;
  final bool compactHeader;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => FittedBox(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: math.max(1260.0, box.maxWidth),
        height: math.max(760.0, box.maxHeight),
        child: DesktopTextScale(
          scale: math.min(
            box.maxWidth / math.max(1260.0, box.maxWidth),
            box.maxHeight / math.max(760.0, box.maxHeight),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title != null || actions != null) ...[
                  SizedBox(
                    height: compactHeader ? 32 : 40,
                    child: Row(
                      children: [
                        Expanded(
                          child: title == null
                              ? const SizedBox()
                              : Row(
                                  children: [
                                    Text(title!, style: dts(22, weight: 600)),
                                    if (titleAccessory != null) ...[
                                      const SizedBox(width: 20),
                                      Flexible(child: titleAccessory!),
                                    ],
                                  ],
                                ),
                        ),
                        ?actions,
                      ],
                    ),
                  ),
                  SizedBox(height: compactHeader ? 6 : 10),
                ],
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class DesktopCard extends StatelessWidget {
  const DesktopCard({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.expand = false,
    this.compact = false,
  });
  final String title;
  final Widget child;
  final Widget? trailing;
  final bool expand, compact;

  @override
  Widget build(BuildContext context) => Material(
    color: Palette.surf,
    shape: RoundedRectangleBorder(
      side: const BorderSide(color: Palette.line),
      borderRadius: BorderRadius.circular(12),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: compact ? 8 : 10,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(title, style: dts(compact ? 14 : 16, weight: 600)),
              ),
              ?trailing,
            ],
          ),
        ),
        const Divider(height: 1),
        if (expand)
          Expanded(
            child: Padding(padding: const EdgeInsets.all(16), child: child),
          )
        else
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 10 : 16,
              4,
              compact ? 10 : 16,
              compact ? 8 : 12,
            ),
            child: child,
          ),
      ],
    ),
  );
}

class DesktopDenseInfo extends InheritedWidget {
  const DesktopDenseInfo({super.key, required super.child});
  @override
  bool updateShouldNotify(DesktopDenseInfo oldWidget) => false;
}

class DesktopInfoRow extends StatelessWidget {
  const DesktopInfoRow(
    this.label,
    this.value, {
    super.key,
    this.color,
    this.valueWidget,
  });
  final String label, value;
  final Color? color;

  /// Ersetzt den Text rechts, z. B. durch Funktions-Chips (rechtsbündig).
  final Widget? valueWidget;
  @override
  Widget build(BuildContext context) {
    final dense =
        context.dependOnInheritedWidgetOfExactType<DesktopDenseInfo>() != null;
    return Padding(
      // The fixed status canvas also includes USB record-pair rows. Keep
      // space for output warnings and DSP chips without shrinking the text.
      padding: EdgeInsets.symmetric(vertical: dense ? .5 : 9),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: dts(
                dense ? 10 : 12,
                height: dense ? 1.1 : null,
                color: Palette.muted,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: valueWidget == null ? 1 : 3,
            child:
                valueWidget ??
                Text(
                  value,
                  style: dts(
                    dense ? 10 : 12,
                    height: dense ? 1.1 : null,
                    color: color ?? Palette.text,
                  ),
                  textAlign: TextAlign.right,
                ),
          ),
        ],
      ),
    );
  }
}

/// Mixer-style grip, sized in the Slider's horizontal coordinate system.
/// Vertical sliders rotate the complete control, including this cap.
class DesktopFaderThumb extends SliderComponentShape {
  const DesktopFaderThumb({
    this.selected = false,
    this.vertical = false,
    this.volume = false,
    this.spacious = false,
  });
  final bool selected, vertical, volume, spacious;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => vertical
      ? (spacious
            ? Size(volume ? 16 : 14, volume ? 34 : 30)
            : Size(volume ? 12 : 10, volume ? 18 : 22))
      : const Size(12, 20);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final enabled = enableAnimation.value > 0;
    final amber = selected && enabled;
    final rect = Rect.fromCenter(
      center: center,
      width: getPreferredSize(enabled, isDiscrete).width,
      height: getPreferredSize(enabled, isDiscrete).height,
    );
    final shape = RRect.fromRectAndRadius(rect, const Radius.circular(3));
    context.canvas.drawShadow(
      Path()..addRRect(shape),
      Colors.black54,
      2,
      false,
    );
    context.canvas.drawRRect(
      shape,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: amber
              ? [const Color(0xFFF2C06F), const Color(0xFFC18A39)]
              : [const Color(0xFFC0C7CE), const Color(0xFF6E7B88)],
        ).createShader(rect),
    );
    context.canvas.drawRRect(
      shape,
      Paint()
        ..color = amber ? Palette.amber : Palette.muted.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    context.canvas.drawLine(
      Offset(center.dx, rect.top + 4),
      Offset(center.dx, rect.bottom - 4),
      Paint()
        ..color = amber ? const Color(0xFF79551E) : const Color(0xFF52606C)
        ..strokeWidth = 1,
    );
  }
}

// Volume, tone, scale and meter use the same vertical track geometry.
const double desktopFaderInset = 14;
// Reserve two lines for the loopback tap and L/R RMS caption in every strip.
const double desktopFaderLabelHeight = 28;
// Two larger numeric rows plus the shared dBFS caption; all tracks stay aligned.
const double desktopFaderFooterHeight = 40;

SliderThemeData desktopFaderTheme(
  BuildContext context, {
  bool selected = false,
  bool vertical = false,
  bool volume = false,
  bool spacious = false,
}) => SliderTheme.of(context).copyWith(
  trackHeight: spacious ? (volume ? 10 : 8) : (volume ? 7 : 4),
  trackShape: const DesktopFaderTrack(),
  activeTrackColor: selected ? Palette.amber : const Color(0xFF65717D),
  inactiveTrackColor: const Color(0xFF171D23),
  disabledActiveTrackColor: const Color(0xFF20262D),
  disabledInactiveTrackColor: const Color(0xFF20262D),
  activeTickMarkColor: Colors.transparent,
  inactiveTickMarkColor: Colors.transparent,
  disabledActiveTickMarkColor: Colors.transparent,
  disabledInactiveTickMarkColor: Colors.transparent,
  thumbShape: DesktopFaderThumb(
    selected: selected,
    vertical: vertical,
    volume: volume,
    spacious: spacious,
  ),
  overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
  overlayColor: Palette.amber.withValues(alpha: 0.08),
);

/// Stable endpoint geometry for the adjacent scale and stereo meter.
class DesktopFaderTrack extends RoundedRectSliderTrackShape {
  const DesktopFaderTrack();
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => Rect.fromLTWH(
    offset.dx + desktopFaderInset,
    offset.dy + (parentBox.size.height - sliderTheme.trackHeight!) / 2,
    math.max(0, parentBox.size.width - 2 * desktopFaderInset),
    sliderTheme.trackHeight!,
  );
}

/// Spur mit Füllung von [center] (0..1) bis zum Regler, z. B. Balance.
class DesktopCenterFaderTrack extends SliderTrackShape
    with BaseSliderTrackShape {
  const DesktopCenterFaderTrack({required this.center});
  final double center;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => const DesktopFaderTrack().getPreferredRect(
    parentBox: parentBox,
    offset: offset,
    sliderTheme: sliderTheme,
    isEnabled: isEnabled,
    isDiscrete: isDiscrete,
  );

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final radius = Radius.circular(rect.height / 2);
    final canvas = context.canvas;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, radius),
      Paint()
        ..color = isEnabled
            ? sliderTheme.inactiveTrackColor!
            : sliderTheme.disabledInactiveTrackColor!,
    );
    final mid = rect.left + rect.width * center;
    final from = math.min(mid, thumbCenter.dx);
    final to = math.max(mid, thumbCenter.dx);
    if (to - from > .5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(from, rect.top, to, rect.bottom),
          radius,
        ),
        Paint()
          ..color = isEnabled
              ? sliderTheme.activeTrackColor!
              : sliderTheme.disabledActiveTrackColor!,
      );
    }
    // Mittenmarke.
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(mid, rect.center.dy),
        width: 1.5,
        height: rect.height + 6,
      ),
      Paint()..color = const Color(0xFF65717D),
    );
  }
}

/// Shared adapters keep Compact's original Material controls intact.
/// Desktop branches use the same callbacks and rectangular controls everywhere,
/// including settings pages opened outside the main shell.
Widget designSwitch({
  Key? key,
  required bool value,
  required ValueChanged<bool>? onChanged,
  MaterialTapTargetSize? materialTapTargetSize,
}) => usesDesktopPopups
    ? DesktopToggle(key: key, label: '', value: value, onChanged: onChanged)
    : Switch(
        key: key,
        value: value,
        onChanged: onChanged,
        materialTapTargetSize: materialTapTargetSize,
      );

Widget designSwitchListTile({
  Key? key,
  Widget? title,
  Widget? subtitle,
  EdgeInsetsGeometry? contentPadding,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) => usesDesktopPopups
    ? ListTile(
        key: key,
        contentPadding: contentPadding,
        title: title,
        subtitle: subtitle,
        trailing: DesktopToggle(label: '', value: value, onChanged: onChanged),
        onTap: onChanged == null ? null : () => onChanged(!value),
      )
    : SwitchListTile(
        key: key,
        title: title,
        subtitle: subtitle,
        contentPadding: contentPadding,
        value: value,
        onChanged: onChanged,
      );

Widget _desktopSegment({
  Key? key,
  required Widget label,
  Widget? avatar,
  bool selected = false,
  VoidCallback? onPressed,
  TextStyle? labelStyle,
  BorderSide? side,
}) => Semantics(
  selected: selected,
  child: OutlinedButton(
    key: key,
    style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      minimumSize: const Size(0, 34),
      textStyle: labelStyle ?? dts(12),
      foregroundColor: selected ? Palette.amber : Palette.text,
      backgroundColor: selected ? Palette.surf2 : Palette.bg,
      side: side ?? BorderSide(color: selected ? Palette.amber : Palette.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    onPressed: onPressed,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (avatar != null) ...[avatar, const SizedBox(width: 6)],
        label,
      ],
    ),
  ),
);

Widget designChoiceChip({
  Key? key,
  required Widget label,
  Widget? avatar,
  required bool selected,
  ValueChanged<bool>? onSelected,
  Color? selectedColor,
  Color? backgroundColor,
  TextStyle? labelStyle,
  bool? showCheckmark,
  BorderSide? side,
  VisualDensity? visualDensity,
  MaterialTapTargetSize? materialTapTargetSize,
}) => usesDesktopPopups
    ? _desktopSegment(
        key: key,
        label: label,
        avatar: avatar,
        selected: selected,
        onPressed: onSelected == null ? null : () => onSelected(!selected),
        labelStyle: labelStyle,
        side: side,
      )
    : ChoiceChip(
        key: key,
        label: label,
        avatar: avatar,
        selected: selected,
        onSelected: onSelected,
        selectedColor: selectedColor,
        backgroundColor: backgroundColor,
        labelStyle: labelStyle,
        showCheckmark: showCheckmark,
        side: side,
        visualDensity: visualDensity,
        materialTapTargetSize: materialTapTargetSize,
      );

Widget designFilterChip({
  Key? key,
  required Widget label,
  required bool selected,
  ValueChanged<bool>? onSelected,
  Color? checkmarkColor,
  Color? selectedColor,
  Color? backgroundColor,
  TextStyle? labelStyle,
  bool? showCheckmark,
  BorderSide? side,
  EdgeInsetsGeometry? padding,
  EdgeInsetsGeometry? labelPadding,
  MaterialTapTargetSize? materialTapTargetSize,
}) => usesDesktopPopups
    ? _desktopSegment(
        key: key,
        label: label,
        selected: selected,
        onPressed: onSelected == null ? null : () => onSelected(!selected),
        labelStyle: labelStyle,
        side: side,
      )
    : FilterChip(
        key: key,
        label: label,
        selected: selected,
        onSelected: onSelected,
        checkmarkColor: checkmarkColor,
        selectedColor: selectedColor,
        backgroundColor: backgroundColor,
        labelStyle: labelStyle,
        showCheckmark: showCheckmark,
        side: side,
        padding: padding,
        labelPadding: labelPadding,
        materialTapTargetSize: materialTapTargetSize,
      );

Widget designActionChip({required Widget label, VoidCallback? onPressed}) =>
    usesDesktopPopups
    ? _desktopSegment(label: label, onPressed: onPressed)
    : ActionChip(label: label, onPressed: onPressed);

Widget designChip({
  required Widget label,
  Widget? avatar,
  VisualDensity? visualDensity,
}) => usesDesktopPopups
    ? Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          border: Border.all(color: Palette.line),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (avatar != null) ...[avatar, const SizedBox(width: 6)],
            label,
          ],
        ),
      )
    : Chip(label: label, avatar: avatar, visualDensity: visualDensity);
