part of '../setups_page.dart';

extension _DesktopSetups on _SetupsPageState {
  Widget _desktopSetups() => DesktopPageFrame(
    key: const ValueKey('desktop-setups-page'),
    title: kIsWeb ? tr('Setups') : tr('Setups & Backup'),
    actions: c.offline || kIsWeb
        ? null
        : TextButton(
            onPressed: _busy || c.hostReconnecting
                ? null
                : () => _run(_transfer),
            child: Text(tr('Offline-Einstellungen übertragen')),
          ),
    child: Column(
      children: [
        if (_transferProgress != null)
          LinearProgressIndicator(value: _transferProgress),
        Expanded(
          child: AbsorbPointer(
            absorbing: _busy || c.hostReconnecting,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: DeviceSetupSection(
                    ctrl: c,
                    desktopList: true,
                    onSelectionChanged: (slot) =>
                        _desktopRefresh(() => _setupSlot = slot),
                  ),
                ),
                if (!kIsWeb) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: SetupFilesSection(
                      ctrl: c,
                      desktop: true,
                      suggestedName: _setupName(_setupSlot),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: BackupPage(ctrl: c, desktop: true)),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
