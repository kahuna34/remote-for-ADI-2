import 'linux_audio_settings.dart';
import 'settings_catalog.dart';
import 'desktop/desktop_licenses.dart';
import '../analyzer/analyzer_controller.dart';
import 'protection_page.dart';
import 'desktop/desktop_autostart_setting.dart';
import 'host_connect_page.dart';
import 'desktop/desktop_widgets.dart';
import 'desktop/desktop_popup.dart';
import '../desktop/host_interface.dart';
import '../desktop/desktop_host_actions.dart';
import '../desktop/desktop_windows.dart';

import '../eq/eq_library_feature.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;

import 'browser_interface_setting.dart';

import '../app_info.dart';
import 'eq_preset_library_page.dart';
import '../dev/analyzer_selftest_page.dart'
    if (dart.library.js_interop) '../dev/analyzer_selftest_page_web.dart';
import '../app_settings.dart';
import '../protocol/adi2_params.dart';
import '../device/adi2_controller.dart';
import 'easy_mode_editor.dart';
import 'main_view_colors_editor.dart';
import 'easy_slot_preview.dart';
import 'outputs_page.dart';
import '../device/supported_models.dart';
import '../l10n/l10n.dart';
import '../store_build.dart';
import 'theme.dart';
import 'header_content_picker.dart';
import 'analyzer_controls.dart';
import 'update_settings.dart';
import 'setup_wizard.dart';
import 'privacy_page.dart';
import 'safety_notice.dart';
import '../media/now_playing.dart';

/// App-Menü: Einstellungen der App selbst (nicht des Geräts).
class AppSettingsPage extends StatelessWidget {
  const AppSettingsPage({super.key, this.ctrl, this.np});
  final Adi2Controller? ctrl;
  final NowPlaying? np;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([AppLang.instance, AppSettings.instance]),
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(tr('App-Einstellungen'))),
        body: SafeArea(
          top: false,
          maintainBottomViewPadding: true,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              if (!kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.linux &&
                  DesktopHostActions.maybeOf(context)?.onQuit != null)
                Tooltip(
                  message: tr(
                    'Beendet den Host ganz. Fenster schließen blendet ihn nur aus.',
                  ),
                  child: ListTile(
                    key: const ValueKey('linux-quit'),
                    leading: const Icon(Icons.power_settings_new),
                    title: Text(tr('Host beenden')),
                    onTap: DesktopHostActions.maybeOf(context)!.onQuit,
                  ),
                ),
              // Je nach Modus nur der passende Editor: Hauptansicht-Farben
              // ohne Custom-Modus, Custom-Editor nur im Custom-Modus.
              _AppSettingControl(
                setting: AppSetting.appearance,
                ctrl: ctrl,
                np: np,
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                child: Text(
                  tr('Sprache'),
                  style: (usesDesktopPopups ? dts : ts)(
                    14,
                    weight: 600,
                    color: Palette.muted,
                  ),
                ),
              ),
              _AppSettingControl(
                setting: AppSetting.language,
                ctrl: ctrl,
                np: np,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
                child: Text(
                  tr('Bedienung'),
                  style: (usesDesktopPopups ? dts : ts)(
                    14,
                    weight: 600,
                    color: Palette.muted,
                  ),
                ),
              ),
              Panel(
                child: Material(
                  type: MaterialType.transparency,
                  child: ListenableBuilder(
                    listenable: AppSettings.instance,
                    builder: (context, _) => Column(
                      children: [
                        _AppSettingControl(
                          setting: AppSetting.design,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.landscape,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.compact,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.fps,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.header,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.volumeKeys,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.eqLibrary,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.analyzerColor,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.analyzerRange,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.analyzerClipHold,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.autoOutput,
                          ctrl: ctrl,
                          np: np,
                        ),
                        _AppSettingControl(
                          setting: AppSetting.autoFullscreen,
                          ctrl: ctrl,
                          np: np,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              if (!isPlayStoreBuild) ...[
                _AppSettingControl(
                  setting: AppSetting.updates,
                  ctrl: ctrl,
                  np: np,
                ),
                const SizedBox(height: 20),
              ],
              if (ctrl != null) LinuxAudioSettings(host: ctrl!.host),
              _AppSettingControl(setting: AppSetting.setup, ctrl: ctrl, np: np),
              _AppSettingControl(
                setting: AppSetting.privacy,
                ctrl: ctrl,
                np: np,
              ),
              _AppSettingControl(setting: AppSetting.about, ctrl: ctrl, np: np),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showAppSettings(
  BuildContext context, {
  Adi2Controller? ctrl,
  NowPlaying? np,
  AnalyzerController? analyzer,
}) => showDesignPage<void>(
  context: context,
  builder: (_) => usesDesktopPopups
      ? DesktopSettingsDialog(ctrl: ctrl, np: np, analyzer: analyzer)
      : AppSettingsPage(ctrl: ctrl, np: np),
);

class DesktopSettingsDialog extends StatefulWidget {
  const DesktopSettingsDialog({super.key, this.ctrl, this.np, this.analyzer});
  final Adi2Controller? ctrl;
  final NowPlaying? np;
  final AnalyzerController? analyzer;
  @override
  State<DesktopSettingsDialog> createState() => _DesktopSettingsDialogState();
}

class _DesktopSettingsDialogState extends State<DesktopSettingsDialog> {
  AnalyzerController? _ownedAnalyzer;
  AnalyzerController get _analyzer =>
      widget.analyzer ??
      (_ownedAnalyzer ??= AnalyzerController(host: widget.ctrl?.host));
  @override
  void dispose() {
    _ownedAnalyzer?.dispose();
    super.dispose();
  }

  SettingsCategory _category = SettingsCategory.general;
  String _title(SettingsCategory category) => switch (category) {
    SettingsCategory.general => tr('Darstellung'),
    SettingsCategory.connection => tr('Verbindung und Schutz'),
    SettingsCategory.analyzer => tr('Analyzer'),
    SettingsCategory.updates => tr('Updates'),
    SettingsCategory.information => tr('Über die App'),
  };
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      AppSettings.instance,
      AppLang.instance,
      ?widget.ctrl,
    ]),
    builder: (context, _) {
      // Distribution is presentation only. The widgets below own all setters.
      final columns = switch (_category) {
        SettingsCategory.general => (
          [AppSetting.language],
          [AppSetting.design, AppSetting.eqLibrary],
        ),
        SettingsCategory.connection => (
          [AppSetting.host, AppSetting.autoOutput, AppSetting.setup],
          [AppSetting.protection, AppSetting.autostart],
        ),
        SettingsCategory.analyzer => (
          [AppSetting.analyzerColor],
          [
            AppSetting.analyzerRange,
            AppSetting.analyzerClipHold,
            AppSetting.fps,
            AppSetting.analyzerLoopback,
          ],
        ),
        SettingsCategory.updates => ([AppSetting.updates], <AppSetting>[]),
        SettingsCategory.information => (
          [AppSetting.about],
          [AppSetting.privacy, AppSetting.licenses],
        ),
      };
      Widget column(List<AppSetting> settings, String title) => Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_category == SettingsCategory.connection &&
                  settings.contains(AppSetting.host) &&
                  widget.ctrl != null)
                LinuxAudioSettings(host: widget.ctrl!.host),
              if (settings.isNotEmpty)
                Text(title, style: dts(14, weight: 600, color: Palette.amber)),
              const SizedBox(height: 16),
              for (final setting in settings)
                if (settingsForDesign(desktop: true).contains(setting))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: KeyedSubtree(
                      key: ValueKey('setting-${setting.name}'),
                      child: _desktopControl(context, setting),
                    ),
                  ),
            ],
          ),
        ),
      );
      return DesktopDialogBody(
        title: Text(tr('App-Einstellungen')),
        width: 1260,
        height: 800,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 210,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final category in SettingsCategory.values)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            key: ValueKey('settings-category-${category.name}'),
                            selected: _category == category,
                            selectedTileColor: Palette.amber.withValues(
                              alpha: .08,
                            ),
                            title: Text(
                              _title(category),
                              style: dts(
                                13,
                                color: _category == category
                                    ? Palette.amber
                                    : Palette.text,
                              ),
                            ),
                            onTap: () => setState(() => _category = category),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            column(columns.$1, switch (_category) {
              SettingsCategory.general => tr('Sprache'),
              SettingsCategory.connection => tr('Host'),
              SettingsCategory.analyzer => tr('Spektrum'),
              SettingsCategory.updates => tr('Updates'),
              SettingsCategory.information => tr('Über die App'),
            }),
            const VerticalDivider(width: 1),
            column(columns.$2, switch (_category) {
              SettingsCategory.general => tr('Bedienung'),
              SettingsCategory.connection => tr('Schutz & Warnungen'),
              SettingsCategory.analyzer => tr('Darstellung'),
              SettingsCategory.updates => tr('Updates'),
              SettingsCategory.information => tr('Datenschutz'),
            }),
          ],
        ),
      );
    },
  );

  Widget _desktopControl(BuildContext context, AppSetting setting) {
    final ctrl = widget.ctrl;
    return switch (setting) {
      AppSetting.host => ListTile(
        title: Text(tr('Über Host verbinden')),
        trailing: const Icon(Icons.chevron_right),
        onTap: ctrl == null ? null : () => showHostConnect(context, ctrl),
      ),
      AppSetting.protection => Column(
        children: [
          if (ctrl?.variant != null)
            for (final output in outputsFor(ctrl!.variant!))
              ListTile(
                title: Text('${tr('Volume Limit')} · ${output.name}'),
                trailing: const Icon(Icons.shield_outlined),
                onTap: () => showProtection(context, ctrl, output),
              ),
        ],
      ),
      AppSetting.autostart => const DesktopAutostartSetting(),
      AppSetting.licenses => ListTile(
        title: Text(tr('Open-Source-Lizenzen')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showAppLicenses(context),
      ),
      AppSetting.analyzerLoopback => ListTile(
        title: Text(tr('Analyzer-Einstellungen')),
        subtitle: Text(tr('Ballistik')),
        trailing: const Icon(Icons.tune),
        onTap: () => showAnalyzerSettings(context, _analyzer, ctrl),
      ),
      _ => _AppSettingControl(setting: setting, ctrl: ctrl, np: widget.np),
    };
  }
}

class _TrademarksPage extends StatelessWidget {
  const _TrademarksPage();

  @override
  Widget build(BuildContext context) {
    return DesignPageFrame(
      desktop: usesDesktopPopups,
      appBar: AppBar(title: Text(tr('Marken und Rechtliches'))),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                tr(
                  'RME ist eine eingetragene Marke von RME Intelligent Audio Solutions. ADI-2 Pro ist eine Marke von RME Intelligent Audio Solutions; ADI-2 und ADI-2 Remote sind Produktnamen von RME.',
                ),
                style: (usesDesktopPopups ? dts : ts)(14, height: 1.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                tr(
                  'Alesis und ADAT sind eingetragene Marken der Alesis Corp. ADAT optical ist eine Marke der Alesis Corp.',
                ),
                style: (usesDesktopPopups ? dts : ts)(14, height: 1.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                tr('Apple, iPhone und Lightning sind Marken der Apple Inc.'),
                style: (usesDesktopPopups ? dts : ts)(14, height: 1.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                tr('Android ist eine Marke der Google LLC.'),
                style: (usesDesktopPopups ? dts : ts)(14, height: 1.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                tr(
                  'Direct Stream Digital und DSD sind Marken der jeweiligen Inhaber (Sony / Philips).',
                ),
                style: (usesDesktopPopups ? dts : ts)(14, height: 1.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                tr(
                  'Alle weiteren genannten Marken und Produktnamen sind Eigentum ihrer jeweiligen Inhaber und werden nur zur Bezeichnung der kompatiblen Geräte und Funktionen verwendet.',
                ),
                style: (usesDesktopPopups ? dts : ts)(14, height: 1.5),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.description_outlined),
                label: Text(tr('Open-Source-Lizenzen')),
                onPressed: () => showAppLicenses(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Custom layouts with a dedicated editor button and separate slot activation.
class _EasyModeCard extends StatelessWidget {
  const _EasyModeCard({this.ctrl});
  final Adi2Controller? ctrl;

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final variant = ctrl?.variant;
    final slots = variant == null ? null : settings.easySlots(variant);
    final outputs = variant == null ? <OutputInfo>[] : outputsFor(variant);
    final selected =
        outputs.where((o) => o.address == ctrl?.selectedOutput).firstOrNull ??
        (variant == null ? null : (variant.isDac ? outputs[1] : outputs.last));
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Palette.line),
    );
    return Material(
      key: const ValueKey('easy-settings-card'),
      color: Palette.surf,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Palette.surf2,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.dashboard_customize,
                    color: Palette.muted,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    tr('Eigene Ansicht einrichten'),
                    style: (usesDesktopPopups ? dts : ts)(20, weight: 650),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              tr('Eigenes Bedienfeld aus Kacheln bauen'),
              style: (usesDesktopPopups ? dts : ts)(
                14,
                color: Palette.muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const ValueKey('easy-open-editor'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Palette.text,
                  side: const BorderSide(color: Palette.line),
                ),
                icon: const Icon(Icons.edit_outlined),
                label: Text(tr('Bearbeiten')),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => EasyModeEditor(ctrl: ctrl)),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (variant == null)
              Text(tr('Gerät anschließen oder offline ein Modell wählen'))
            else
              Row(
                children: [
                  for (var i = 0; i < 4; i++)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: i == 3 ? 0 : 6),
                        child: EasySlotPreview(
                          showPreview: !hostHasInterface,
                          key: ValueKey('easy-slot-$i'),
                          ctrl: ctrl,
                          output: selected?.address,
                          index: i,
                          layout: slots!.layouts[i]?.pageFor(selected!.address),
                          name: slots.names[i],
                          active: slots.active == i,
                          onTap: () async {
                            if (slots.active == i) return;
                            final confirmed = await confirmEasyAction(
                              context,
                              trf('Eigene Ansicht {n} aktivieren?', {
                                'n': i + 1,
                              }),
                            );
                            if (confirmed) {
                              await settings.activateEasySlot(variant, i);
                            }
                          },
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _MainViewCard extends StatelessWidget {
  const _MainViewCard({this.ctrl});
  final Adi2Controller? ctrl;

  @override
  Widget build(BuildContext context) => Material(
    key: const ValueKey('main-view-settings-card'),
    color: Palette.surf,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Palette.line),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Palette.surf2,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.palette_outlined,
                  color: Palette.muted,
                  size: 26,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  tr('Hauptansicht anpassen'),
                  style: (usesDesktopPopups ? dts : ts)(20, weight: 650),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            tr('Farben der Knöpfe in der Hauptansicht wählen'),
            style: (usesDesktopPopups ? dts : ts)(
              14,
              color: Palette.muted,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('main-view-open-editor'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Palette.text,
              side: const BorderSide(color: Palette.line),
            ),
            icon: const Icon(Icons.palette_outlined),
            label: Text(tr('Farben wählen')),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => MainViewColorsEditor(ctrl: ctrl),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// One implementation of every existing control, shared by both presentations.
class _AppSettingControl extends StatelessWidget {
  const _AppSettingControl({required this.setting, this.ctrl, this.np});
  final AppSetting setting;
  final Adi2Controller? ctrl;
  final NowPlaying? np;
  @override
  Widget build(BuildContext context) {
    if (!setting.visibleIn(desktop: usesDesktopPopups)) {
      return const SizedBox.shrink();
    }
    final embeddedWindow =
        ctrl?.embeddedHost == true &&
        DesktopWindowScope.maybeOf(context) != null;
    if (switch (setting) {
      AppSetting.design =>
        !kIsWeb && (!hostHasInterface || ctrl?.embeddedHost != true),
      AppSetting.landscape || AppSetting.compact => !embeddedWindow,
      AppSetting.fps => !usesDesktopPopups && !embeddedWindow,
      AppSetting.volumeKeys => hostHasInterface,
      AppSetting.eqLibrary => !eqLibraryAvailable,
      AppSetting.updates => isPlayStoreBuild,
      _ => false,
    }) {
      return const SizedBox.shrink();
    }
    return switch (setting) {
      AppSetting.about => Panel(
        key: const ValueKey('about-app-card'),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Über die App'),
              style: (usesDesktopPopups ? dts : ts)(
                14,
                weight: 600,
                color: Palette.muted,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Remote for ADI-2',
              style: (usesDesktopPopups ? dts : ts)(22, weight: 650),
            ),
            const SizedBox(height: 4),
            AnalyzerSelfTestEntry(
              ctrl: ctrl,
              child: Text(
                trf('Version {version}', {'version': appVersion}),
                style: (usesDesktopPopups ? dts : ts)(14, color: Palette.muted),
              ),
            ),
            const SizedBox(height: 16),
            if (AppSettings.instance.eqLibraryEnabled) Text(eqLibraryCredit()),
            Text(
              tr('Entwickelt von Markus Rass'),
              style: (usesDesktopPopups ? dts : ts)(14, weight: 600),
            ),
            const SizedBox(height: 4),
            Text(
              '© 2026 Markus Rass',
              style: (usesDesktopPopups ? dts : ts)(14, color: Palette.muted),
            ),
            const SizedBox(height: 12),
            Text(
              trf('Unterstützte Geräte: {models}', {
                'models': supportedModels
                    .map((model) => tr(model.name))
                    .join(', '),
              }),
              style: (usesDesktopPopups ? dts : ts)(
                14,
                color: Palette.muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            const Divider(),
            const SizedBox(height: 12),
            Text(
              tr(
                'RME, ADI-2 und ADI-2 Remote und weitere genannte Produktnamen sind Marken von RME Intelligent Audio Solutions.',
              ),
              style: (usesDesktopPopups ? dts : ts)(
                12,
                color: Palette.muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
            Material(
              type: MaterialType.transparency,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Sicherheit und Haftung')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    showSafetyNotice(context, requireAcceptance: false),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Marken und Rechtliches')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showDesignPage<void>(
                  context: context,
                  builder: (_) => const _TrademarksPage(),
                ),
              ),
            ),
          ],
        ),
      ),
      AppSetting.analyzerColor => const AnalyzerColorSetting(),
      AppSetting.analyzerClipHold => const AnalyzerClipHoldSetting(),
      AppSetting.analyzerRange => const AnalyzerRangeSetting(),
      AppSetting.appearance => ListenableBuilder(
        listenable: Listenable.merge([AppSettings.instance, ?ctrl]),
        builder: (context, _) => AppSettings.instance.easyMode
            ? _EasyModeCard(ctrl: ctrl)
            : _MainViewCard(ctrl: ctrl),
      ),
      AppSetting.autoFullscreen => designSwitchListTile(
        title: Text(tr('EQ-Graph im Querformat automatisch im Vollbild')),
        subtitle: Text(
          tr('Gilt auch für den Analyzer und die Signalpläne der Basic Modes.'),
        ),
        value: AppSettings.instance.autoFullscreenEq,
        onChanged: AppSettings.instance.setAutoFullscreenEq,
      ),
      AppSetting.autoOutput => designSwitchListTile(
        title: Text(tr('Automatisch zum aktiven Ausgang wechseln')),
        subtitle: Text(
          tr(
            'Z. B. beim Einstecken eines Kopfhörers. '
            'Derzeit beim ADI-2 DAC.',
          ),
        ),
        value: AppSettings.instance.autoSwitchOutput,
        onChanged: AppSettings.instance.setAutoSwitchOutput,
      ),
      AppSetting.compact => designSwitchListTile(
        key: const ValueKey('linux-compact-setting'),
        title: Text(tr('Kompakt')),
        subtitle: Text(
          tr('Bedienung wie am Smartphone, auch im breiten Fenster.'),
        ),
        value: AppSettings.instance.linuxCompact,
        onChanged: AppSettings.instance.setLinuxCompact,
      ),
      AppSetting.design =>
        kIsWeb
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: BrowserInterfaceSetting(
                  ctrl: ctrl,
                  onSwitch: () {
                    if (ModalRoute.of(context) is DialogRoute) {
                      Navigator.pop(context);
                    }
                  },
                ),
              )
            : designSwitchListTile(
                key: const ValueKey('desktop-design-setting'),
                title: Text(tr('Desktop Design')),
                subtitle: Text(tr('Ausgeschaltet: Kompakt')),
                value: AppSettings.instance.desktopDesign,
                onChanged: (value) {
                  ctrl?.stopAllVolumeRamps();
                  if (usesDesktopPopups &&
                      ModalRoute.of(context) is DialogRoute) {
                    Navigator.pop(context);
                  }
                  AppSettings.instance.setDesktopDesign(value);
                },
              ),
      AppSetting.eqLibrary => designSwitchListTile(
        title: Text(tr('EQ-Bibliothek (oratory1990)')),
        subtitle: Text(
          tr(
            'Vorbereitete EQ-Presets für viele Kopfhörer von oratory1990, angepasst an die 5 Bänder + Bass/Treble des ADI-2. Quelle: oratory1990.',
          ),
        ),
        value: AppSettings.instance.eqLibraryEnabled,
        onChanged: AppSettings.instance.setEqLibraryEnabled,
      ),
      AppSetting.fps => ListTile(
        key: const ValueKey('linux-analyzer-fps-setting'),
        title: Text(tr('Analyzer-Bildrate')),
        trailing: usesDesktopPopups
            ? SizedBox(
                width: 130,
                child: DesktopDropdown<int>(
                  value: AppSettings.instance.linuxAnalyzerFps,
                  items: [
                    for (final fps in [30, 60])
                      DesktopChoiceItem(fps, '$fps fps'),
                  ],
                  onChanged: AppSettings.instance.setLinuxAnalyzerFps,
                ),
              )
            : DropdownButton<int>(
                value: AppSettings.instance.linuxAnalyzerFps,
                items: [
                  for (final fps in [30, 60])
                    DropdownMenuItem(value: fps, child: Text('$fps fps')),
                ],
                onChanged: (value) {
                  if (value != null) {
                    AppSettings.instance.setLinuxAnalyzerFps(value);
                  }
                },
              ),
      ),
      AppSetting.header => HeaderContentPicker(
        value: AppSettings.instance.headerContent,
        onChanged: AppSettings.instance.setHeaderContent,
      ),
      AppSetting.landscape => designSwitchListTile(
        key: const ValueKey('linux-landscape-extra-setting'),
        title: Text(tr('Zusatzbereich im Querformat anzeigen')),
        subtitle: Text(
          tr('Ausgeschaltet: Nur Gerät mit EQ und Status in der Navigation.'),
        ),
        value: AppSettings.instance.linuxLandscapeExtra,
        onChanged: AppSettings.instance.setLinuxLandscapeExtra,
      ),
      AppSetting.language =>
        usesDesktopPopups
            ? DesktopDropdown<AppLanguage>(
                value: AppLang.instance.language,
                items: [
                  for (final l in AppLanguage.values)
                    DesktopChoiceItem(l, l.label),
                ],
                onChanged: AppLang.instance.set,
              )
            : Panel(
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    children: [
                      for (final l in AppLanguage.values)
                        ListTile(
                          title: Text(l.label),
                          trailing: AppLang.instance.language == l
                              ? const Icon(Icons.check, color: Palette.amber)
                              : null,
                          onTap: () => AppLang.instance.set(l),
                        ),
                    ],
                  ),
                ),
              ),
      AppSetting.privacy => ListTile(
        title: Text(tr('Datenschutz')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showDesignPage<void>(
          context: context,
          builder: (_) => const PrivacyPage(),
        ),
      ),
      AppSetting.setup => ListTile(
        title: Text(tr('Einrichtung erneut starten')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          final player = np ?? NowPlaying();
          if (np == null) await player.start();
          if (!context.mounted) {
            if (np == null) player.dispose();
            return;
          }
          await showDesignPage<void>(
            context: context,
            builder: (context) => SetupWizard(
              ctrl: ctrl,
              np: player,
              onDone: () => Navigator.pop(context),
            ),
          );
          if (np == null) player.dispose();
        },
      ),
      AppSetting.updates => const Panel(
        child: Material(
          type: MaterialType.transparency,
          child: UpdateSettings(),
        ),
      ),
      AppSetting.volumeKeys => designSwitchListTile(
        title: Text(tr('Lautstärketasten steuern den ADI-2')),
        subtitle: Text(tr('Nur solange die App im Vordergrund ist.')),
        value: AppSettings.instance.volumeKeys,
        onChanged: AppSettings.instance.setVolumeKeys,
      ),
      _ => const SizedBox.shrink(),
    };
  }
}
