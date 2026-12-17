import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../analyzer/analyzer_controller.dart';
import '../theme.dart';

/// Shared dBFS rendering for desktop output strips and Analog L/R capture.
class DesktopMeterPainter extends CustomPainter {
  DesktopMeterPainter(
    this.controller,
    this.routed,
    this.barrier, {
    required this.gainDb,
    required this.muted,
    this.pair = 0,
    this.derived = false,
    this.wide = false,
    this.held,
  }) : super(repaint: controller);
  final AnalyzerController controller;
  final bool routed;
  final bool derived;
  final bool wide;
  final List<double>? held;
  final int pair;
  final int barrier;
  final double gainDb;
  final bool muted;
  // Output loopback is pre-volume (docs/BENUTZERHANDBUCH.md, Analyzer).
  // Use a confirmed post-FX tap, undo optional -6 dB capture attenuation,
  // and apply output volume and the fixed 20 dB Dim once.
  List<double>? get outputLevels =>
      routed &&
          !muted &&
          controller.hasFreshLevels &&
          !controller.inputRejected &&
          !controller.phoneMicrophone &&
          controller.levelRevision > barrier
      ? controller
            .pairFrame(pair)
            ?.displayPeak
            .map((db) => db + gainDb)
            .toList()
      : null;
  List<double>? get outputRms => outputLevels == null
      ? null
      : controller
            .pairFrame(pair)
            ?.displayRms
            .map((db) => db + gainDb)
            .toList();

  /// Output overload is measured after this output's gain, independently of
  /// capture overload. Muted/unavailable routes cannot light an output clip.
  List<bool>? get outputClipped => outputLevels?.map((db) => db >= 0).toList();

  bool get inputOverloaded =>
      outputLevels != null &&
      (controller.clipFrame(pair)?.clipped.any((v) => v) ?? false);

  @override
  void paint(Canvas canvas, Size size) {
    final values = outputLevels;
    final rms = outputRms;
    // Paired narrow RMS strips sit between the wider L/R peak bars.
    final rmsWidth = wide ? 7.0 : 4.0;
    for (var channel = 0; channel < 2; channel++) {
      final x = size.width / 2 + (channel == 0 ? -rmsWidth - 1 : 1);
      canvas.drawRect(
        Rect.fromLTWH(x, 0, rmsWidth, size.height),
        Paint()..color = const Color(0xFF3A444E),
      );
      final db = rms != null && rms.length > channel ? rms[channel] : null;
      if (db != null && db.isFinite) {
        final height = ((db + 90) / 90).clamp(0.0, 1.0) * size.height;
        canvas.drawRect(
          Rect.fromLTWH(x, size.height - height, rmsWidth, height),
          Paint()..color = Palette.bands[3],
        );
      }
    }
    // The surrounding layout is exactly the volume/tone track's extent.
    final height = size.height;
    for (var i = 0; i < 2; i++) {
      final width = wide ? size.width * .26 : 12.0;
      final rect = Rect.fromLTWH(
        size.width * (i + 0.5) / 2 - width / 2,
        0,
        width,
        height,
      );
      final fraction = values != null && values.length > i && values[i].isFinite
          ? ((values[i] + 90) / 90).clamp(0.0, 1.0)
          : 0.0;
      final colors = const LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [Palette.green, Palette.green, Palette.amber, Palette.red],
        stops: [0, 0.7, 0.9, 1],
      );
      final lit = Paint()..shader = colors.createShader(rect);
      final empty = Paint()..color = const Color(0xFF3A444E);
      // Paint from the bottom so every segment has a one-pixel gap.
      for (double bottom = rect.bottom; bottom > rect.top; bottom -= 4) {
        final segment = Rect.fromLTRB(
          rect.left,
          math.max(rect.top, bottom - 3),
          rect.right,
          bottom,
        );
        canvas.drawRect(segment, empty);
        if (fraction > 0 &&
            segment.center.dy >= rect.bottom - height * fraction) {
          canvas.drawRect(segment, lit);
        }
      }
      if (fraction > 0) {
        final y = rect.bottom - height * fraction;
        canvas.drawLine(
          Offset(rect.left, y),
          Offset(rect.right, y),
          Paint()
            ..color = Palette.text
            ..strokeWidth = 2,
        );
      }
      if (values != null && held != null && held![i].isFinite) {
        final y = rect.bottom - height * ((held![i] + 90) / 90).clamp(0, 1);
        canvas.drawLine(
          Offset(rect.left, y),
          Offset(rect.right, y),
          Paint()
            ..color = Palette.amber
            ..strokeWidth = 2,
        );
      }
    }
  }

  @override
  bool shouldRepaint(DesktopMeterPainter oldDelegate) =>
      controller != oldDelegate.controller ||
      wide != oldDelegate.wide ||
      held != oldDelegate.held ||
      routed != oldDelegate.routed ||
      derived != oldDelegate.derived ||
      pair != oldDelegate.pair ||
      gainDb != oldDelegate.gainDb ||
      muted != oldDelegate.muted ||
      barrier != oldDelegate.barrier;
}
