import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Inline desktop headers need the bundled fonts' real glyph widths. Ahem's
/// square glyphs do not represent the layout used by the host.
Future<void> loadDesktopFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final family in ['Archivo', 'ArchivoNarrow']) {
    await (FontLoader(
      family,
    )..addFont(rootBundle.load('assets/fonts/$family.ttf'))).load();
  }
}

/// Check every laid-out line: Round 43 permits the inactive Phones status to
/// wrap, while numeric values and channel names must still fit in full.
void expectDesktopTextFits(
  WidgetTester tester,
  Finder finder, {
  bool allowWrap = false,
}) {
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final reason = paragraph.text.toPlainText();
  expect(paragraph.didExceedMaxLines, isFalse, reason: reason);
  if (!allowWrap) {
    expect(
      paragraph.getMaxIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(paragraph.size.width + .01),
      reason: reason,
    );
  }
  final painter = TextPainter(
    text: paragraph.text,
    textAlign: paragraph.textAlign,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    maxLines: paragraph.maxLines,
    ellipsis: paragraph.overflow == TextOverflow.ellipsis ? '\u2026' : null,
    locale: paragraph.locale,
    strutStyle: paragraph.strutStyle,
    textWidthBasis: paragraph.textWidthBasis,
    textHeightBehavior: paragraph.textHeightBehavior,
  )..layout(maxWidth: paragraph.size.width);
  try {
    expect(painter.didExceedMaxLines, isFalse, reason: reason);
    for (final line in painter.computeLineMetrics()) {
      expect(line.left, greaterThanOrEqualTo(-.01), reason: reason);
      expect(
        line.left + line.width,
        lessThanOrEqualTo(paragraph.size.width + .01),
        reason: reason,
      );
    }
    expect(
      painter.height,
      lessThanOrEqualTo(paragraph.size.height + .01),
      reason: reason,
    );
  } finally {
    painter.dispose();
  }
}
