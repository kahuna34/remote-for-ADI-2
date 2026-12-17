part of '../device_setup_section.dart';

extension _DesktopSetupList on _DeviceSetupSectionState {
  Widget _desktopCompactSetups() => Container(
    key: const ValueKey('desktop-device-setups'),
    height: 98,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
    decoration: BoxDecoration(
      color: Palette.surf,
      border: Border.all(color: Palette.line),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      children: [
        SizedBox(
          height: 36,
          child: Row(
            children: [
              SizedBox(
                width: 154,
                child: Tooltip(
                  message:
                      '${_selected.toString().padLeft(2, '0')} · ${_name(_selected)}',
                  child: Text(
                    tr('Geräte-Setups'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: dts(12, weight: 600),
                  ),
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    for (var n = 1; n <= 9; n++) ...[
                      if (n > 1) const SizedBox(width: 5),
                      Expanded(
                        child: Tooltip(
                          message: _desktopLoadedSlot == n
                              ? '${_name(n)} · ${tr('Geladen')}'
                              : _name(n),
                          child: OutlinedButton(
                            key: ValueKey('desktop-setup-$n'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              padding: EdgeInsets.zero,
                              foregroundColor: _selected == n
                                  ? Palette.amber
                                  : Palette.muted,
                              backgroundColor: _selected == n
                                  ? Palette.amber.withValues(alpha: 0.05)
                                  : Colors.transparent,
                              side: BorderSide(
                                color: _selected == n
                                    ? Palette.amber
                                    : Palette.line,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.zero,
                              ),
                            ),
                            onPressed: _desktopBusy || c.hostReconnecting
                                ? null
                                : () => _select(n),
                            child: SizedBox(
                              height: 32,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  Text('$n'.padLeft(2, '0'), style: dts(10)),
                                  if (_desktopLoadedSlot == n)
                                    Positioned(
                                      bottom: 2,
                                      child: Icon(
                                        Icons.circle,
                                        key: ValueKey(
                                          'desktop-setup-loaded-$n',
                                        ),
                                        size: 3,
                                        color: Palette.green,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            for (final action in <(String, String, VoidCallback?)>[
              (
                'load',
                tr('Laden'),
                _desktopBusy ||
                        c.hostReconnecting ||
                        c.offline ||
                        c.setupLoadBlocked
                    ? null
                    : () => _desktopRun(_load),
              ),
              (
                'save',
                tr('Speichern'),
                _desktopBusy || c.hostReconnecting || c.offline
                    ? null
                    : () => _desktopRun(_save),
              ),
              (
                'factory',
                tr('Werkseinstellung'),
                _desktopBusy ||
                        c.hostReconnecting ||
                        c.offline ||
                        c.setupLoadBlocked
                    ? null
                    : () => _desktopRun(_factory),
              ),
              (
                'manage',
                tr('Verwalten'),
                _desktopBusy ? null : widget.onManage,
              ),
            ]) ...[
              if (action.$1 != 'load') const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message:
                      c.setupLoadBlocked &&
                          (action.$1 == 'load' || action.$1 == 'factory')
                      ? tr(
                          'Über den Host gesperrt: Ein Setup oder die Werkseinstellung kann die Lautstärke unbemerkt anheben. Zum Laden per USB verbinden oder am Gerät laden.',
                        )
                      : action.$2,
                  child: OutlinedButton(
                    key: ValueKey('desktop-setup-${action.$1}'),
                    onPressed: action.$3,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      // 36 + 6 + 40 plus padding/border fills the 98 px card.
                      // A wrapped caption must not make just one button taller.
                      minimumSize: const Size(0, 40),
                      visualDensity: VisualDensity.standard,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      side: const BorderSide(color: Palette.line),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                    ),
                    child: Text(
                      action.$2,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: dts(11, narrow: true, height: 1),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    ),
  );

  Future<void> _desktopRun(Future<void> Function() action) async {
    if (_desktopBusy || c.hostReconnecting) return;
    _desktopRefresh(() => _desktopBusy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Vorgang konnte nicht abgeschlossen werden.')),
          ),
        );
      }
    } finally {
      if (mounted) _desktopRefresh(() => _desktopBusy = false);
    }
  }

  Widget _desktopSetupList() => DesktopCard(
    key: const ValueKey('desktop-setups-list'),
    title: tr('Geräte-Setups 1–9'),
    expand: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr('Slot auswählen und Aktion ausführen'),
          style: dts(11, color: Palette.muted),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: Column(
            children: [
              for (var n = 1; n <= 9; n++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Material(
                      color: _selected == n
                          ? Palette.amber.withValues(alpha: .08)
                          : Palette.surf2,
                      shape: const RoundedRectangleBorder(
                        side: BorderSide(color: Palette.line),
                      ),
                      child: InkWell(
                        key: ValueKey('desktop-setup-row-$n'),
                        onTap: _desktopBusy ? null : () => _select(n),
                        onLongPress:
                            _desktopBusy || c.offline && !c.isSetupPrepared(n)
                            ? null
                            : () => _desktopRun(() => _rename(n)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 36,
                                child: Text(
                                  '$n'.padLeft(2, '0'),
                                  style: dts(
                                    14,
                                    color: _selected == n
                                        ? Palette.amber
                                        : Palette.muted,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  _name(n),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: dts(12),
                                ),
                              ),
                              if (_desktopLoadedSlot == n)
                                Text(
                                  tr('Geladen'),
                                  key: ValueKey('desktop-setup-loaded-$n'),
                                  style: dts(11, color: Palette.green),
                                ),
                              if (c.isSetupPrepared(n))
                                Text(
                                  tr('Vorbereitet'),
                                  style: dts(10, color: Palette.amber),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (c.value(Adi2Addr.device, DevIdx.loadVolumeWithSetup) != null)
          SizedBox(
            key: ValueKey(
              'desktop-param-${Adi2Addr.device}-${DevIdx.loadVolumeWithSetup}',
            ),
            height: 52,
            child: Row(
              children: [
                Expanded(
                  child: Text(tr('Lautstärke mit Setup laden'), style: dts(12)),
                ),
                const SizedBox(width: 12),
                DesktopSelection<int>(
                  value: c.valueOr(
                    Adi2Addr.device,
                    DevIdx.loadVolumeWithSetup,
                    0,
                  ),
                  items: [
                    DesktopChoiceItem(0, tr('Aus')),
                    DesktopChoiceItem(1, tr('An')),
                  ],
                  onChanged: _desktopBusy || c.hostReconnecting
                      ? null
                      : (value) => c.set(
                          Adi2Addr.device,
                          DevIdx.loadVolumeWithSetup,
                          value,
                        ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton(
              key: const ValueKey('desktop-setup-load'),
              onPressed:
                  _desktopBusy ||
                      c.hostReconnecting ||
                      (c.offline
                          ? !c.isSetupPrepared(_selected)
                          : c.setupLoadBlocked)
                  ? null
                  : () => _desktopRun(_load),
              child: Text(tr('Laden')),
            ),
            OutlinedButton(
              key: const ValueKey('desktop-setup-save'),
              onPressed: _desktopBusy || c.hostReconnecting
                  ? null
                  : () => _desktopRun(_save),
              child: Text(tr('Speichern')),
            ),
            OutlinedButton(
              key: const ValueKey('desktop-setup-rename'),
              onPressed:
                  _desktopBusy ||
                      c.hostReconnecting ||
                      c.offline && !c.isSetupPrepared(_selected)
                  ? null
                  : () => _desktopRun(() => _rename(_selected)),
              child: Text(tr('Umbenennen')),
            ),
            OutlinedButton(
              key: const ValueKey('desktop-setup-factory'),
              onPressed:
                  _desktopBusy ||
                      c.hostReconnecting ||
                      c.offline ||
                      c.setupLoadBlocked
                  ? null
                  : () => _desktopRun(_factory),
              child: Text(tr('Werkseinstellung')),
            ),
          ],
        ),
        if (c.setupLoadBlocked && !c.offline)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              tr(
                'Über den Host gesperrt: Ein Setup oder die Werkseinstellung kann die Lautstärke unbemerkt anheben. Zum Laden per USB verbinden oder am Gerät laden.',
              ),
              style: dts(11, color: Palette.muted),
            ),
          ),
      ],
    ),
  );
}
