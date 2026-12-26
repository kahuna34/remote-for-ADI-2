// ignore_for_file: deprecated_member_use
import 'dart:io';
import 'dart:math' as math;

import 'package:adi2_remote/app_settings.dart';
import 'package:flutter/widgets.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:window_manager/legacy.dart';

/// Inner height the desktop interface fills without stretching at [width].
///
/// Header (one or two rows) plus the overview canvas, which is 820 high at a
/// width of 1320 and shrinks with it (lib/ui/desktop/desktop_overview.dart).
double neededDesktopHeight(double width) {
  final header = width >= 1250 ? 83.0 : 129.0;
  final scale = math.min(1.0, (width - 105) / 1320);
  return math.max(560, header + 820 * scale).ceilToDouble();
}

native.Window? _current() {
  try {
    return native.WindowManager.instance.getCurrent();
  } catch (_) {
    return null; // No native window, for example in tests.
  }
}

/// Bounds to remember. GTK does not know its title bar before the window is
/// first shown, so a restored frame size would grow by it on every start.
/// Linux therefore keeps the inner size.
Future<Rect> rememberedBounds(WindowManager window) async {
  final bounds = await window.getBounds();
  if (!Platform.isLinux) return bounds;
  final content = _current()?.contentSize;
  if (content == null || content.width <= 0 || content.height <= 0) {
    return bounds;
  }
  return Rect.fromLTWH(bounds.left, bounds.top, content.width, content.height);
}

/// Restores [rememberedBounds], also while the window is already visible.
Future<void> restoreBounds(WindowManager window, Rect bounds) async {
  await window.setBounds(bounds);
  if (Platform.isLinux) {
    _current()?.contentSize = native.Size(
      width: bounds.width,
      height: bounds.height,
    );
  }
}

/// On opening, the window is never higher than the interface needs.
Future<void> limitWindowHeight(WindowManager manager) async {
  if (!AppSettings.instance.desktopDesign || await manager.isMaximized()) {
    return;
  }
  final window = _current();
  final content = window?.contentSize;
  if (window == null || content == null || content.width <= 0) return;
  final height = neededDesktopHeight(content.width);
  if (content.height > height) {
    window.contentSize = native.Size(width: content.width, height: height);
  }
}
