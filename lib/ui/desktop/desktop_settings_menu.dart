part of '../home_page.dart';

Future<void> _showDesktopSettings(
  BuildContext context,
  Adi2Controller ctrl,
  AnalyzerController analyzer,
  VoidCallback onAllSettings,
) {
  final anchor = desktopPopupAnchor(context);
  final host = DesktopHostActions.maybeOf(context);
  final onPair = host?.onPair;
  return showDesktopPopup<void>(
    context: context,
    anchor: anchor,
    width: 760,
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([AppSettings.instance, AppLang.instance]),
      builder: (ctx, _) => Column(
        key: const ValueKey('desktop-settings-popover'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('App-Einstellungen'), style: dts(16, weight: 600)),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: DesktopSettingsGroup(
                  title: tr('Darstellung'),
                  children: [
                    DesktopDesignSwitch(
                      ctrl: ctrl,
                      onSwitch: () => Navigator.pop(ctx),
                    ),
                    const SizedBox(height: 12),
                    Text(tr('Sprache'), style: dts(12)),
                    const SizedBox(height: 8),
                    DesktopDropdown<AppLanguage>(
                      value: AppLang.instance.language,
                      items: [
                        for (final l in AppLanguage.values)
                          DesktopChoiceItem(l, l.label),
                      ],
                      onChanged: AppLang.instance.set,
                    ),
                    LinuxAudioSettings(host: ctrl.host),
                    if (!kIsWeb) ...[
                      const SizedBox(height: 16),
                      Text(tr('Analyzer-Bildrate'), style: dts(12)),
                      const SizedBox(height: 8),
                      DesktopDropdown<int>(
                        key: const ValueKey('desktop-analyzer-fps'),
                        value: AppSettings.instance.linuxAnalyzerFps,
                        items: [
                          for (final fps in [30, 60])
                            DesktopChoiceItem(fps, '$fps fps'),
                        ],
                        onChanged: AppSettings.instance.setLinuxAnalyzerFps,
                      ),
                    ],
                    ListTile(
                      dense: true,
                      title: Text(tr('Analyzer-Einstellungen')),
                      leading: const Icon(Icons.tune, size: 18),
                      onTap: () {
                        Navigator.pop(ctx);
                        showAnalyzerSettings(
                          context,
                          analyzer,
                          ctrl,
                          desktopAnchor: anchor,
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: DesktopSettingsGroup(
                  title: kIsWeb ? tr('Über die App') : tr('Host'),
                  children: [
                    if (!kIsWeb) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: DesktopAutostartSetting(),
                        ),
                      ),
                      ListTile(
                        dense: true,
                        title: Text(tr('Updates')),
                        leading: const Icon(
                          Icons.system_update_outlined,
                          size: 18,
                        ),
                        onTap: () => showDesktopPopup<void>(
                          context: ctx,
                          builder: (_) => DesktopSettingsGroup(
                            title: tr('Updates'),
                            children: const [UpdateSettings()],
                          ),
                        ),
                      ),
                      ListTile(
                        dense: true,
                        title: Text(tr('Client koppeln…')),
                        leading: const Icon(Icons.devices, size: 18),
                        onTap: onPair == null
                            ? null
                            : () {
                                Navigator.pop(ctx);
                                onPair();
                              },
                      ),
                      const Divider(),
                    ],
                    ListTile(
                      dense: true,
                      title: Text(tr('Über die App')),
                      subtitle: Text(
                        trf('Version {version}', {'version': appVersion}),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(),
          ListTile(
            key: const ValueKey('desktop-all-settings'),
            dense: true,
            title: Text(tr('Alle Einstellungen…')),
            trailing: const Icon(Icons.chevron_right, size: 18),
            onTap: () {
              ctrl.stopAllVolumeRamps();
              Navigator.pop(ctx);
              onAllSettings();
            },
          ),
        ],
      ),
    ),
  );
}
