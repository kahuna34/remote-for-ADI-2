import 'package:flutter/foundation.dart';

/// Per window/process. Hosted mobile clients have their own leases and are not
/// affected when the host's local window disappears into the tray.
class LinuxCaptureActivity {
  static final active = ValueNotifier<bool>(true);
  static bool _visible = true, _minimized = false, _surfaceVisible = true;
  static void setVisible(bool visible) {
    _visible = visible;
    if (visible) _minimized = false;
    active.value = _visible && !_minimized && _surfaceVisible;
  }

  static void setSurfaceVisible(bool visible) {
    _surfaceVisible = visible;
    active.value = _visible && !_minimized && _surfaceVisible;
  }

  static void setMinimized(bool minimized) {
    _minimized = minimized;
    active.value = _visible && !_minimized && _surfaceVisible;
  }
}
