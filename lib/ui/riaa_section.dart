import 'package:flutter/material.dart';

import '../device/adi2_controller.dart';
import '../l10n/l10n.dart';
import '../protocol/adi2_codec.dart';
import 'theme.dart';

/// Shared presentation around the existing device-controlled RIAA parameters.
class RiaaSection extends StatelessWidget {
  const RiaaSection({
    super.key,
    required this.ctrl,
    required this.children,
    this.desktop = false,
    this.fillPanel = false,
  });
  final Adi2Controller ctrl;
  final List<Widget> children;
  final bool desktop, fillPanel;

  @override
  Widget build(BuildContext context) {
    final active = (ctrl.value(Adi2Addr.input, 11) ?? 0) > 0;
    return Container(
      key: const ValueKey('riaa-section'),
      margin: fillPanel
          ? EdgeInsets.zero
          : EdgeInsets.symmetric(vertical: desktop ? 12 : 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(
          color: active ? Palette.amber : Palette.line,
          width: desktop ? 2 : 1,
        ),
        color: active ? Palette.amber.withValues(alpha: .10) : Palette.surf2,
        borderRadius: BorderRadius.circular(desktop ? 0 : 8),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (desktop)
                  CustomPaint(
                    key: const ValueKey('desktop-riaa-record'),
                    size: const Size.square(36),
                    painter: RiaaRecordPainter(active: active),
                  )
                else
                  Icon(
                    Icons.album,
                    size: 22,
                    color: active ? Palette.amber : Palette.muted,
                  ),
                SizedBox(width: desktop ? 10 : 6),
                Text(
                  tr(desktop ? 'RIAA / Phono' : 'RIAA'),
                  style: (desktop ? dts : ts)(
                    desktop ? 12 : 16,
                    weight: 600,
                    color: active ? Palette.amber : Palette.text,
                  ),
                ),
              ],
            ),
            if (desktop) const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A record with concentric grooves, a paper label and a spindle hole.
class RiaaRecordPainter extends CustomPainter {
  const RiaaRecordPainter({required this.active});

  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 1;
    final accent = active ? Palette.amber : Palette.muted;
    canvas.drawCircle(center, radius, Paint()..color = Palette.bg);
    final groove = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final fraction in [1.0, .83, .67, .51]) {
      canvas.drawCircle(center, radius * fraction, groove);
    }
    canvas.drawCircle(center, radius * .32, Paint()..color = accent);
    canvas.drawCircle(center, 1.8, Paint()..color = Palette.bg);
  }

  @override
  bool shouldRepaint(RiaaRecordPainter oldDelegate) =>
      active != oldDelegate.active;
}
