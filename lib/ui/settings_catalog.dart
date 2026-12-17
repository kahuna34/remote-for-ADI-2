import 'package:flutter/foundation.dart' show kIsWeb;

/// Presentation ownership is centralized here, independently of host/build
/// capabilities. Hidden settings keep their persisted values when switching.
enum SettingsDesign { smart, desktop, both }

enum SettingsCategory { general, connection, analyzer, updates, information }

enum AppSetting {
  appearance(SettingsDesign.smart, SettingsCategory.general),
  language(SettingsDesign.both, SettingsCategory.general),
  design(SettingsDesign.both, SettingsCategory.general),
  landscape(SettingsDesign.smart, SettingsCategory.general),
  compact(SettingsDesign.smart, SettingsCategory.general),
  fps(SettingsDesign.both, SettingsCategory.analyzer),
  header(SettingsDesign.smart, SettingsCategory.general),
  volumeKeys(SettingsDesign.smart, SettingsCategory.general),
  eqLibrary(SettingsDesign.both, SettingsCategory.general),
  analyzerColor(SettingsDesign.both, SettingsCategory.analyzer),
  analyzerRange(SettingsDesign.both, SettingsCategory.analyzer),
  autoOutput(SettingsDesign.both, SettingsCategory.connection),
  autoFullscreen(SettingsDesign.smart, SettingsCategory.general),
  updates(SettingsDesign.both, SettingsCategory.updates),
  setup(SettingsDesign.both, SettingsCategory.connection),
  privacy(SettingsDesign.both, SettingsCategory.information),
  about(SettingsDesign.both, SettingsCategory.information),
  // These controls are accessed from the corresponding shared dialogs.
  host(SettingsDesign.both, SettingsCategory.connection),
  protection(SettingsDesign.both, SettingsCategory.connection),
  safety(SettingsDesign.both, SettingsCategory.information),
  trademarks(SettingsDesign.both, SettingsCategory.information),
  licenses(SettingsDesign.both, SettingsCategory.information),
  autostart(SettingsDesign.desktop, SettingsCategory.connection),
  analyzerBallistics(SettingsDesign.both, SettingsCategory.analyzer),
  analyzerClipHold(SettingsDesign.both, SettingsCategory.analyzer),
  analyzerPeakHold(SettingsDesign.both, SettingsCategory.analyzer),
  analyzerLoopback(SettingsDesign.both, SettingsCategory.analyzer),
  analyzerMainView(SettingsDesign.smart, SettingsCategory.analyzer),
  analyzerPlayerGesture(SettingsDesign.smart, SettingsCategory.analyzer);

  const AppSetting(this.audience, this.category);
  final SettingsDesign audience;
  final SettingsCategory category;
  bool visibleIn({required bool desktop}) =>
      (!kIsWeb ||
          (category != SettingsCategory.updates &&
              this != AppSetting.fps &&
              this != AppSetting.volumeKeys &&
              this != AppSetting.autostart &&
              this != AppSetting.host &&
              this != AppSetting.analyzerPlayerGesture &&
              this != AppSetting.setup)) &&
      (audience == SettingsDesign.both ||
          audience ==
              (desktop ? SettingsDesign.desktop : SettingsDesign.smart));
}

List<AppSetting> settingsForDesign({required bool desktop}) => [
  for (final setting in AppSetting.values)
    if (setting.visibleIn(desktop: desktop)) setting,
];
