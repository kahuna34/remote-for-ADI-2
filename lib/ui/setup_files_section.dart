import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../device/adi2_controller.dart';
import '../device/setup_file.dart';
import '../l10n/l10n.dart';
import 'desktop/desktop_popup.dart';
import 'desktop/desktop_widgets.dart';
import 'export_file.dart';
import 'theme.dart';

class SetupFilesSection extends StatefulWidget {
  const SetupFilesSection({
    super.key,
    required this.ctrl,
    required this.suggestedName,
    this.desktop = false,
  });
  final Adi2Controller ctrl;
  final String suggestedName;
  final bool desktop;

  @override
  State<SetupFilesSection> createState() => _SetupFilesSectionState();
}

class _SetupFilesSectionState extends State<SetupFilesSection> {
  List<(File, Adi2SetupFile)> _items = [];
  bool _busy = false;
  String? _error;
  Adi2SetupFile? _loaded;
  int _slot = 1;
  int _generation = 0;
  Adi2Controller get c => widget.ctrl;
  bool get _connected =>
      !c.offline && !c.hostReconnecting && c.state == ConnState.connected;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(SetupFilesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ctrl != c || _itemsVariant != c.variant?.name) {
      _loaded = null;
      _items = [];
      _reload();
    }
  }

  String? _itemsVariant;
  String? _dir;

  Future<void> _chooseDirectory() async {
    final path = await FilePicker.getDirectoryPath(
      dialogTitle: tr('Ablageort für Setup-Dateien'),
      initialDirectory: _dir,
    );
    if (path == null || !mounted) return;
    await SetupFileStore.setDirectory(path);
    await _reload();
    _message(
      tr('Ablageort geändert. Vorhandene Setup-Dateien wurden kopiert.'),
    );
  }

  Future<void> _openDirectory() async {
    final dir = await SetupFileStore.directory();
    await launchUrl(Uri.directory(dir.path));
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    final variant = c.variant?.name;
    _itemsVariant = variant;
    if (variant == null) return;
    try {
      final items = await SetupFileStore.list(variant);
      final dir = widget.desktop
          ? (await SetupFileStore.directory()).path
          : null;
      if (mounted && generation == _generation) {
        setState(() {
          _items = items;
          _dir = dir;
        });
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _error = tr('Datei konnte nicht gelesen werden.'));
      }
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on FormatException catch (e) {
      _message(e.message);
    } on StateError catch (e) {
      _message(e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = tr('Vorgang konnte nicht abgeschlossen werden.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDesktopDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Abbrechen')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _create() async {
    final variant = c.variant?.name;
    final form = GlobalKey<FormState>();
    var name = widget.suggestedName;
    final edited = await showDesktopDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Aktuellen Zustand als Setup-Datei speichern')),
        content: Form(
          key: form,
          child: TextFormField(
            key: const ValueKey('setup-file-name'),
            initialValue: name,
            autofocus: true,
            decoration: InputDecoration(labelText: tr('Name')),
            onChanged: (value) => name = value,
            validator: (value) => value == null || value.trim().isEmpty
                ? tr('Bitte einen Namen eingeben.')
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Abbrechen')),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(ctx, name.trim());
              }
            },
            child: Text(tr('Speichern')),
          ),
        ],
      ),
    );
    if (edited == null || !mounted || !_connected) return;
    if (c.variant?.name != variant) return;
    final file = await c.createSetupFile(edited);
    if (file == null) {
      _message(tr('Zum Wiederherstellen das Gerät anschließen.'));
      return;
    }
    await SetupFileStore.save(file);
    await _reload();
    _message(tr('Setup-Datei gespeichert.'));
  }

  Future<void> _import() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (files.isEmpty || !mounted) return;
    final setup = Adi2SetupFile.decode(
      await files.first.xFile.readAsString(),
      expectedVariant: c.variant?.name,
    );
    setup.requireVariant(c.variant?.name);
    await SetupFileStore.save(setup);
    await _reload();
    _message(tr('Setup-Datei importiert.'));
  }

  Future<void> _export(File file, Adi2SetupFile setup) async {
    final saved = await exportFile(
      context,
      file,
      fileName: setup.fileName.replaceFirst(
        RegExp(r'_\d+\.adi2setup'),
        '.adi2setup',
      ),
      subject: setup.name,
    );
    if (saved) _message(tr('Setup-Datei exportiert.'));
  }

  Future<void> _load(Adi2SetupFile setup) async {
    setup.requireVariant(c.variant?.name);
    if (!await _confirm(
      tr('Setup-Datei ins Gerät laden?'),
      tr(
        'Die aktuellen Einstellungen werden ersetzt. Lautstärken werden nur abgesenkt.',
      ),
      tr('Ins Gerät laden'),
    )) {
      return;
    }
    if (!mounted) return;
    await c.restoreSetupFile(setup);
    if (mounted) setState(() => _loaded = setup);
    _message(tr('Setup-Datei geladen.'));
  }

  Future<void> _storeSlot() async {
    final slot = _slot;
    final loaded = _loaded;
    if (loaded == null) return;
    if (!await _confirm(
      trf('Setup {n} überschreiben?', {'n': slot}),
      tr('Die aktuellen Einstellungen werden im Gerät gespeichert.'),
      tr('Speichern'),
    )) {
      return;
    }
    if (!mounted || !_connected) return;
    loaded.requireVariant(c.variant?.name);
    await c.saveSetup(slot);
  }

  Widget _body() {
    final style = widget.desktop ? dts : ts;
    final list = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_items.isEmpty)
          Text(
            tr('Noch keine Setup-Dateien gespeichert.'),
            style: style(12, color: Palette.muted),
          ),
        for (final (file, setup) in _items)
          ListTile(
            dense: widget.desktop,
            contentPadding: EdgeInsets.zero,
            title: Text(
              setup.name,
              style: style(13),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${setup.created.toLocal()}'.split('.').first,
              style: style(11, color: Palette.muted),
            ),
            trailing: PopupMenuButton<String>(
              enabled: !_busy,
              onSelected: (action) => _run(() async {
                switch (action) {
                  case 'load':
                    await _load(setup);
                  case 'export':
                    await _export(file, setup);
                  case 'delete':
                    if (await _confirm(
                      trf('{name} löschen?', {'name': setup.name}),
                      tr('Die Datei wird aus der App entfernt.'),
                      tr('Löschen'),
                    )) {
                      await file.delete();
                      await _reload();
                    }
                }
              }),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'load',
                  enabled: _connected,
                  child: Text(tr('Ins Gerät laden')),
                ),
                PopupMenuItem(value: 'export', child: Text(tr('Exportieren'))),
                PopupMenuItem(value: 'delete', child: Text(tr('Löschen'))),
              ],
            ),
          ),
      ],
    );
    return Column(
      mainAxisSize: widget.desktop ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton(
          key: const ValueKey('setup-file-create'),
          onPressed: _busy || !_connected ? null : () => _run(_create),
          child: Text(
            tr('Aktuellen Zustand als Setup-Datei speichern'),
            style: style(12),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: TextButton.icon(
                key: const ValueKey('setup-file-import'),
                onPressed: _busy ? null : () => _run(_import),
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: Text(tr('Importieren'), style: style(12)),
              ),
            ),
            IconButton(
              tooltip: tr(
                'Setups am Gerät lassen sich nicht direkt auslesen. Setup am Gerät laden, dann hier speichern.',
              ),
              icon: const Icon(Icons.info_outline, size: 18),
              onPressed: () => _confirm(
                tr('Setup-Dateien'),
                tr(
                  'Setups am Gerät lassen sich nicht direkt auslesen. Setup am Gerät laden, dann hier speichern.',
                ),
                tr('OK'),
              ),
            ),
          ],
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Text(_error!, style: style(12, color: Palette.red)),
        if (widget.desktop)
          Expanded(child: SingleChildScrollView(child: list))
        else
          list,
        if (widget.desktop && _dir != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              key: const ValueKey('setup-file-directory'),
              children: [
                Expanded(
                  child: Tooltip(
                    message: _dir!,
                    child: Text(
                      '${tr('Ablageort')}: $_dir',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style(11, color: Palette.muted),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('setup-file-directory-change'),
                  tooltip: tr('Ablageort ändern'),
                  icon: const Icon(
                    Icons.drive_folder_upload_outlined,
                    size: 18,
                  ),
                  onPressed: _busy ? null : () => _run(_chooseDirectory),
                ),
                IconButton(
                  key: const ValueKey('setup-file-directory-open'),
                  tooltip: tr('Ordner öffnen'),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  onPressed: () => _openDirectory(),
                ),
              ],
            ),
          ),
        if (_loaded != null)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<int>(
                value: _slot,
                items: [
                  for (var n = 1; n <= 9; n++)
                    DropdownMenuItem(
                      value: n,
                      child: Text(trf('Setup {n}', {'n': n}), style: style(12)),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _slot = value!),
              ),
              TextButton(
                key: const ValueKey('setup-file-store-slot'),
                onPressed: _busy || !_connected ? null : () => _run(_storeSlot),
                child: Text(
                  trf('Als Gerät-Setup {n} speichern', {'n': _slot}),
                  style: style(12),
                ),
              ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => widget.desktop
        ? DesktopCard(
            key: const ValueKey('setup-files'),
            title: tr('Setup-Dateien'),
            expand: true,
            child: _body(),
          )
        : Panel(
            key: const ValueKey('setup-files'),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr('Setup-Dateien'), style: ts(16, weight: 600)),
                  const SizedBox(height: 8),
                  _body(),
                ],
              ),
            ),
          ),
  );
}
