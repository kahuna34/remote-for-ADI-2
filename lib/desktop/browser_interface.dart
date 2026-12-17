import 'package:flutter/widgets.dart';

import '../app_settings.dart';

/// Use the actual window, before DesktopCompactScale replaces MediaQuery with
/// its design canvas. This keeps automatic selection stable at the threshold.
bool get browserUsesDesktopInterface {
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  return AppSettings.instance.browserUsesDesktop(
    view.physicalSize / view.devicePixelRatio,
  );
}
