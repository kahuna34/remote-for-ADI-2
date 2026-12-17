import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

/// Reserves the largest possible readout before fitting it into its parent.
/// Both the field and the fitting scale stay independent of the current value.
/// Callers supply complete samples, including units or multiple lines.
class MeterValueField extends StatefulWidget {
  const MeterValueField({
    super.key,
    required this.child,
    this.samples = const ['-199,9', '−199,9', '+199,9', '-inf', 'CLIP', '—'],
    this.textAlign = TextAlign.center,
  });

  final Text child;
  final List<String> samples;
  final TextAlign textAlign;

  @override
  State<MeterValueField> createState() => _MeterValueFieldState();
}

class _MeterValueFieldState extends State<MeterValueField> {
  Object? _signature;
  List<String>? _samples;
  Size _size = Size.zero;

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    final inherited = DefaultTextStyle.of(context).style;
    final style = inherited
        .merge(child.style)
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final scaler = child.textScaler ?? MediaQuery.textScalerOf(context);
    final direction = child.textDirection ?? Directionality.of(context);
    final locale = child.locale ?? Localizations.maybeLocaleOf(context);
    final signature = (style, scaler, direction, locale, child.maxLines);
    // Live samples change the Text child, never the reserved measurements.
    if (_signature != signature || !listEquals(_samples, widget.samples)) {
      _signature = signature;
      _samples = List.of(widget.samples);
      final painter = TextPainter(
        textDirection: direction,
        textScaler: scaler,
        locale: locale,
        maxLines: child.maxLines,
      );
      var width = 0.0, height = 0.0;
      for (final sample in widget.samples) {
        painter.text = TextSpan(text: sample, style: style);
        painter.layout();
        width = math.max(width, painter.width);
        height = math.max(height, painter.height);
      }
      painter.dispose();
      _size = Size(width.ceilToDouble(), height.ceilToDouble());
    }
    return SizedBox(
      width: _size.width,
      height: _size.height,
      child: DefaultTextStyle.merge(
        style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
        textAlign: widget.textAlign,
        softWrap: false,
        child: child,
      ),
    );
  }
}
