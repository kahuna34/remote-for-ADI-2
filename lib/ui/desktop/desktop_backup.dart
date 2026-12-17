part of '../backup_page.dart';

extension _DesktopBackup on _BackupPageState {
  Future<void> _desktopRun(Future<void> Function() action) async {
    if (_desktopBusy || c.hostReconnecting) return;
    _desktopRefresh(() => _desktopBusy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) _msg(tr('Vorgang konnte nicht abgeschlossen werden.'));
    } finally {
      if (mounted) {
        _desktopRefresh(() {
          _desktopBusy = false;
          _progress = null;
        });
      }
    }
  }

  Widget _desktopBackup() {
    final busy = _desktopBusy || _progress != null || c.hostReconnecting;
    return DesktopCard(
      key: const ValueKey('desktop-backup-panel'),
      title: tr('Backup'),
      expand: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Alle Einstellungen und EQ-Presets'),
            style: dts(12, color: Palette.muted),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('desktop-backup-create'),
                onPressed: busy || c.offline
                    ? null
                    : () => _desktopRun(_create),
                icon: const Icon(Icons.save_outlined, size: 18),
                label: Text(tr('Backup sichern')),
              ),
              TextButton.icon(
                onPressed: busy ? null : () => _desktopRun(_import),
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: Text(tr('Importieren')),
              ),
            ],
          ),
          if (_progress != null) LinearProgressIndicator(value: _progress),
          const SizedBox(height: 10),
          // Hervorgehobenes Feld wie die übrigen Bedienelemente.
          Material(
            key: const ValueKey('desktop-backup-with-presets'),
            color: Palette.surf2,
            shape: RoundedRectangleBorder(
              side: const BorderSide(color: Palette.line),
              borderRadius: BorderRadius.circular(6),
            ),
            clipBehavior: Clip.antiAlias,
            child: CheckboxListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 10, right: 4),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              value: _desktopWithPresets,
              onChanged: busy
                  ? null
                  : (on) => _desktopRefresh(
                      () => _desktopWithPresets = on ?? false,
                    ),
              title: Text(
                tr('Auch die EQ-Presets aus dem Backup schreiben'),
                style: dts(12),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(tr('Gespeicherte Backups'), style: dts(13, weight: 600)),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              children: [
                if (_loadFailed)
                  Text(
                    tr('Datei konnte nicht gelesen werden.'),
                    style: dts(12, color: Palette.red),
                  ),
                if (!_loadFailed && _items.isEmpty)
                  Text(tr('Noch keine.'), style: dts(12, color: Palette.muted)),
                for (final (file, backup) in _items)
                  Container(
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: Palette.line)),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_date(backup.created)} · ${backup.label}',
                          style: dts(12),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: busy || c.offline
                                  ? null
                                  : () => _desktopRun(() => _restore(backup)),
                              child: Text(tr('Wiederherstellen')),
                            ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => _desktopRun(() => _share(file)),
                              child: Text(tr('Exportieren')),
                            ),
                            IconButton(
                              tooltip: tr('Löschen'),
                              icon: const Icon(Icons.delete_outline, size: 18),
                              onPressed: busy
                                  ? null
                                  : () => _desktopRun(() => _delete(file)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
