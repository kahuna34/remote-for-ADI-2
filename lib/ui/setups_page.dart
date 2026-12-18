import 'package:flutter/foundation.dart' show kIsWeb;

import 'desktop/desktop_popup.dart';
import 'desktop/desktop_eq_preset_guard.dart';
import '../desktop/host_interface.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../device/adi2_controller.dart';
import '../app_settings.dart';
import '../eq/eq_editor_apply.dart';
import 'eq_preset_library_page.dart';
import '../device/backup.dart';
import '../eq/eq_editor_buffer.dart';
import '../eq/eq_library.dart';
import '../eq/eq_model.dart';
import '../l10n/l10n.dart';
import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';
import 'backup_page.dart' if (dart.library.js_interop) 'backup_page_web.dart';
import 'setup_files_section.dart'
    if (dart.library.js_interop) 'setup_files_section_web.dart';
import 'eq_page.dart';
import 'outputs_page.dart';
import 'export_file.dart' if (dart.library.js_interop) 'export_file_web.dart';
import '../platform/browser_download.dart';
import 'theme.dart';
import 'responsive_layout.dart';
import 'device_setup_section.dart';
import 'desktop/desktop_widgets.dart';
import '../eq/eq_library_feature.dart';
import '../eq/eq_preset_library.dart';

part 'desktop/desktop_eq_workspace.dart';
part 'desktop/desktop_setups.dart';

class SetupsPage extends StatefulWidget {
  const SetupsPage({
    super.key,
    required this.ctrl,
    this.desktopEq = false,
    this.desktopSetups = false,
    this.initialTarget,
  });
  final bool desktopEq, desktopSetups;
  final int? initialTarget;
  final Adi2Controller ctrl;

  @override
  State<SetupsPage> createState() => _SetupsPageState();
}

class _SetupsPageState extends State<SetupsPage> {
  // Schmale Knöpfe: Laden/Speichern passen auch bei großer Schrift neben
  // den Setup-Namen.
  static final _compactButton = TextButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    minimumSize: const Size(48, 40),
  );

  final _editor = EqEditorBuffer();
  EqEditorBuffer? _clipboard;
  final Map<int, String> _slotNames = {};
  List<AppEqPreset> _items = [];
  int? _selectedTarget;
  bool _busy = false;
  bool _listen = false;
  bool _enableLibraryBt = false;
  bool _right = false;
  bool _includeBassTreble = true;
  int _band = 0;
  String _desktopTab = 'device';
  AppEqPreset? _desktopSelectedPreset;

  void _desktopRefresh(VoidCallback action) => setState(action);
  String _desktopQuery = '';
  Future<List<EqLibraryEntry>>? _desktopLibrary;
  int _slot = 0;
  int _setupSlot = 1;
  double? _readProgress;
  double? _transferProgress;

  Adi2Controller get c => widget.ctrl;
  int get _target {
    final target = widget.desktopEq && _selectedTarget != Adi2Addr.input
        ? c.selectedOutput ?? Adi2Addr.line
        : _selectedTarget ?? c.selectedOutput ?? Adi2Addr.line;
    return widget.desktopEq &&
            target == Adi2Addr.input &&
            c.variant?.hasInput != true
        ? Adi2Addr.line
        : target;
  }

  int get _eqAddress =>
      _editor.dual && _right ? Adi2Addr.presetEqR : Adi2Addr.presetEqL;

  @override
  void initState() {
    super.initState();
    _setupSlot = c.lastLoadedSetup ?? 1;
    _selectedTarget = widget.initialTarget ?? _target;
    if (widget.desktopSetups) return;
    _run(() async {
      _items = await EqLibrary.load();
      if (!mounted) return;
      if (!c.offline && c.eqPresets?.length != 20) await _reload();
    });
  }

  void _msg(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      _msg(tr('Vorgang konnte nicht abgeschlossen werden.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // Both designs share the preview state, target and controller write path.
  Widget _listenControl(String targetName, {bool desktop = false}) => SizedBox(
    width: double.infinity,
    child: Semantics(
      toggled: _listen,
      child: OutlinedButton.icon(
        key: const ValueKey('eq-listen'),
        onPressed:
            _busy ||
                (desktop && c.hostReconnecting) ||
                (desktop &&
                    !_listen &&
                    (_desktopTab == 'device'
                        ? _desktopSlotPreset() == null
                        : _desktopSelectedPreset == null))
            ? null
            : () {
                if (desktop && !_listen && _desktopTab == 'device') {
                  final preset = _desktopSlotPreset()!;
                  _editor.loadAppPreset(preset);
                  _enableLibraryBt = false;
                }
                setState(() => _listen = !_listen);
                _sendEditor();
              },
        style: OutlinedButton.styleFrom(
          backgroundColor: _listen ? Palette.amber : Palette.bg,
          foregroundColor: _listen ? Palette.bg : Palette.text,
          side: BorderSide(color: _listen ? Palette.amber : Palette.line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(desktop ? 0 : 10),
          ),
          textStyle: (desktop ? dts : ts)(14, weight: 600),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        ),
        icon: Icon(
          _listen ? Icons.headphones : Icons.headphones_outlined,
          size: 18,
        ),
        label: Text(
          _listen
              ? trf('Anhören auf {output}', {'output': targetName})
              : trf('Auf {output} anhören', {'output': targetName}),
          textAlign: TextAlign.center,
        ),
      ),
    ),
  );

  void _sendEditor() {
    if (!_listen) return;
    applyEqEditor(c, _target, _editor, enableBassTreble: _enableLibraryBt);
  }

  void _write(int address, int index, int raw) {
    setState(() => _editor.set(address, index, raw));
    if (_listen) {
      c.setEq(
        address == Adi2Addr.presetEqL ? _target + 1 : _target + 2,
        index,
        _editor.value(address, index)!,
      );
    }
  }

  Future<void> _loadAppPreset(AppEqPreset preset, {bool apply = false}) async {
    final history = widget.desktopEq ? c.eqHistory(_target) : null;
    if (history != null && (apply || _listen)) {
      if (history.busy || !await confirmDesktopEqPresetLoad(context, history)) {
        return;
      }
      if (!mounted || c.hostReconnecting || history != c.eqHistory(_target)) {
        return;
      }
    }
    setState(() {
      _enableLibraryBt = preset.left[20] == 1;
      _editor.loadAppPreset(preset);
      _right = false;
    });
    if (widget.desktopEq && apply) {
      applyEqEditor(c, _target, _editor, enableBassTreble: _enableLibraryBt);
    } else {
      _sendEditor();
    }
    _msg(trf('{name} geladen', {'name': preset.name}));
  }

  EqPresetData? _preset(int slot) =>
      c.eqPresets?.where((p) => p.number == slot).firstOrNull ??
      (c.offline
          ? EqPresetData(number: slot, name: '', empty: true, dual: false)
          : null);
  String _slotName(int slot) =>
      _slotNames[slot] ??
      (_preset(slot)?.name.isNotEmpty == true
          ? _preset(slot)!.name
          : c.presetName(slot));

  Future<void> _selectSlot(int slot) async {
    final history = widget.desktopEq && _listen ? c.eqHistory(_target) : null;
    if (history != null) {
      if (history.busy || !await confirmDesktopEqPresetLoad(context, history)) {
        return;
      }
      if (!mounted || c.hostReconnecting || history != c.eqHistory(_target)) {
        return;
      }
    }
    final preset = _preset(slot);
    setState(() {
      _slot = slot;
      _enableLibraryBt = false;
      if (preset != null) {
        _editor.loadDevicePreset(preset);
        _editor.name = _slotNames[slot] ?? _editor.name;
        _right = false;
      }
    });
    if (preset == null) {
      _msg(tr('Nicht eingelesen'));
    } else {
      _sendEditor();
    }
  }

  Future<void> _reload() async {
    if (c.offline) return;
    setState(() => _readProgress = 0);
    try {
      await c.readEqPresets(
        progress: (value) {
          if (mounted) setState(() => _readProgress = value);
        },
      );
      if (mounted) setState(_slotNames.clear);
    } finally {
      if (mounted) setState(() => _readProgress = null);
    }
  }

  Future<String?> _nameDialog(
    String title,
    String name, {
    bool device = false,
    bool store = false,
  }) async {
    final form = GlobalKey<FormState>();
    var editedName = device
        ? name.characters.take(nameLength).toString()
        : name;
    return showDesktopDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: editedName,
                  autofocus: true,
                  maxLength: device ? nameLength : null,
                  decoration: InputDecoration(labelText: tr('Name')),
                  onChanged: (value) => editedName = value,
                  validator: (value) => value == null || value.trim().isEmpty
                      ? tr('Bitte einen Namen eingeben.')
                      : null,
                ),
                if (store)
                  Text(
                    c.offline
                        ? tr('Das Preset in der App wird überschrieben.')
                        : tr('Das Preset im Gerät wird überschrieben.'),
                    style: ts(13, color: Palette.muted),
                  ),
              ],
            ),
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
                Navigator.pop(ctx, editedName.trim());
              }
            },
            child: Text(tr('Speichern')),
          ),
        ],
      ),
    );
  }

  Future<void> _renameSlot(int slot) async {
    final name = await _nameDialog(
      tr('Umbenennen'),
      _slotName(slot),
      device: true,
    );
    if (name == null || !mounted) return;
    setState(() {
      _slotNames[slot] = name;
      if (_slot == slot) _editor.name = name;
    });
  }

  Future<void> _store() async {
    final slot = _slot;
    final name = await _nameDialog(
      trf('Preset {n} überschreiben?', {'n': slot + 1}),
      _slotNames[slot] ??
          (_editor.name.isEmpty ? _slotName(slot) : _editor.name),
      device: true,
      store: true,
    );
    if (name == null) return;
    final wasOffline = c.offline;
    await c.storeEqPresetData(
      slot,
      _editor.left,
      _editor.right,
      _editor.dual,
      name,
    );
    if (!mounted) return;
    setState(() {
      _slotNames[slot] = c.names[slot + 1] ?? name;
      _editor.name = _slotNames[slot]!;
    });
    _msg(
      wasOffline
          ? trf('In der App gespeichert als Preset {n}', {'n': slot + 1})
          : trf('Gespeichert als Preset {n}', {'n': slot + 1}),
    );
  }

  Future<void> _clear() async {
    if (!await _confirm(
      tr('Editor leeren?'),
      tr(
        'Alle Bänder im Editor werden auf Werkseinstellungen und 0 dB gestellt.',
      ),
      tr('Clear'),
    )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _editor.clear();
      _right = false;
    });
    _sendEditor();
  }

  Future<void> _saveItems(List<AppEqPreset> items) async {
    await EqLibrary.save(items);
    _items = items;
  }

  Future<void> _saveEditor({bool markCurrentSaved = false}) async {
    final history = markCurrentSaved ? c.eqHistory(_target) : null;
    final saved = history?.read();
    final name = await _nameDialog(
      tr('In App-Bibliothek speichern'),
      _editor.name.isEmpty ? tr('EQ') : _editor.name,
    );
    if (name == null) return;
    await _saveItems([..._items, _editor.toAppPreset(name: name)]);
    history?.markSaved(saved);
    if (mounted) setState(() => _editor.name = name);
  }

  Future<void> _import() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      if (files.isEmpty) return;
      final preset = AppEqPreset.decode(await files.first.xFile.readAsString());
      await _saveItems([..._items, preset]);
      if (mounted) _loadAppPreset(preset);
    } catch (_) {
      _msg(tr('Datei ist kein EQ-Preset.'));
    }
  }

  Future<void> _share(AppEqPreset preset) async {
    if (kIsWeb) {
      downloadJson(preset.encode(), 'EQ.adi2eq.json');
      return;
    }
    final file = await EqLibrary.exportFile(preset);
    if (!mounted) return;
    final saved = await exportFile(
      context,
      file,
      fileName: file.uri.pathSegments.last,
      subject: preset.name,
    );
    if (saved) _msg(tr('EQ-Preset exportiert.'));
  }

  Future<void> _appAction(String action, AppEqPreset preset) async {
    switch (action) {
      case 'rename':
        final name = await _nameDialog(tr('Umbenennen'), preset.name);
        if (name == null) return;
        await _saveItems([
          for (final item in _items)
            if (identical(item, preset))
              AppEqPreset(
                name: name,
                dual: item.dual,
                left: item.left,
                right: item.right,
              )
            else
              item,
        ]);
        final favoriteKey = _desktopFavoriteKey(preset);
        if (AppSettings.instance.eqFavorites.contains(favoriteKey)) {
          await AppSettings.instance.toggleEqFavorite(favoriteKey);
          await AppSettings.instance.toggleEqFavorite(
            _desktopFavoriteKey(
              AppEqPreset(
                name: name,
                dual: preset.dual,
                left: preset.left,
                right: preset.right,
              ),
            ),
          );
        }
      case 'share':
        await _share(preset);
      case 'delete':
        if (await _confirm(
          trf('{name} löschen?', {'name': preset.name}),
          tr('Die Datei wird aus der App entfernt.'),
          tr('Löschen'),
        )) {
          await _saveItems(_items.where((p) => !identical(p, preset)).toList());
          final favoriteKey = _desktopFavoriteKey(preset);
          if (AppSettings.instance.eqFavorites.contains(favoriteKey)) {
            await AppSettings.instance.toggleEqFavorite(favoriteKey);
          }
        }
    }
  }

  Future<void> _oratoryLibrary() async {
    final preset = await Navigator.push<AppEqPreset>(
      context,
      MaterialPageRoute(builder: (_) => const EqPresetLibraryPage()),
    );
    final items = await EqLibrary.load();
    if (!mounted) return;
    setState(() => _items = items);
    if (preset != null) _loadAppPreset(preset);
  }

  Future<void> _library() async {
    await showDesktopPopup<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, refresh) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * 0.7,
            child: Column(
              children: [
                Text(tr('App-Bibliothek'), style: ts(18, weight: 600)),
                if (AppSettings.instance.eqLibraryEnabled)
                  TextButton(
                    onPressed: () {
                      Navigator.pop(sheetContext);
                      _oratoryLibrary();
                    },
                    child: Text(tr('Bibliothek')),
                  ),
                TextButton.icon(
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(tr('Importieren')),
                  onPressed: () {
                    Navigator.pop(sheetContext);
                    _run(_import);
                  },
                ),
                Expanded(
                  child: ListView(
                    children: [
                      if (_items.isEmpty)
                        ListTile(
                          title: Text(tr('Noch keine EQ-Presets gesichert.')),
                        ),
                      for (final preset in _items)
                        ListTile(
                          title: Text(preset.name),
                          subtitle: Text(
                            preset.dual ? tr('Dual EQ') : tr('EQ'),
                          ),
                          leading: IconButton(
                            tooltip: tr('Laden'),
                            icon: const Icon(Icons.file_download_outlined),
                            onPressed: () {
                              Navigator.pop(sheetContext);
                              _loadAppPreset(preset);
                            },
                          ),
                          onTap: () {
                            Navigator.pop(sheetContext);
                            _loadAppPreset(preset);
                          },
                          trailing: PopupMenuButton<String>(
                            onSelected: (action) async {
                              await _run(() => _appAction(action, preset));
                              if (sheetContext.mounted) refresh(() {});
                            },
                            itemBuilder: (_) => [
                              _menuItem('share', tr('Teilen')),
                              _menuItem('rename', tr('Umbenennen')),
                              _menuItem('delete', tr('Löschen')),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _confirm(String title, String message, String button) async =>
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
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;

  String _setupName(int n) {
    final name = c.names[0x20 + n];
    return name == null || name.isEmpty ? trf('Setup {n}', {'n': n}) : name;
  }

  Future<void> _saveSetup(int n) async {
    final ok = await _confirm(
      trf('{name} überschreiben?', {'name': _setupName(n)}),
      c.offline
          ? tr(
              'Die aktuellen Einstellungen werden als Setup in der App gespeichert.',
            )
          : tr('Die aktuellen Einstellungen werden im Gerät gespeichert.'),
      tr('Speichern'),
    );
    if (ok) await c.saveSetup(n);
  }

  Future<void> _renameSetup(int n) async {
    final name = await _nameDialog(
      tr('Umbenennen'),
      _setupName(n),
      device: true,
    );
    if (name != null) await c.renameSetup(n, name);
  }

  Future<void> _transferInfo() => showDesktopPopup<void>(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.85,
    ),
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Offline-Einstellungen übertragen'),
              style: ts(18, weight: 600),
            ),
            const SizedBox(height: 12),
            for (final text in [
              tr(
                'Was es ist: Im Offline-Modus (Startbildschirm → Ohne Gerät arbeiten → Modell wählen) festgelegte Einstellungen werden je Modell in der App gespeichert.',
              ),
              tr(
                'Was übertragen wird: Einstellungen, vorbereitete EQ-Presets und Setups können einzeln angekreuzt werden. Nur angekreuzte Daten werden ins Gerät gleichen Modells übertragen. Presets und Setups überschreiben die gleichen Nummern im Gerät.',
              ),
              tr(
                'Sicherheit: Lautstärken, auch in vorbereiteten Setups, werden nie lauter als am Gerät übertragen. Die Lautstärkegrenzen der App gelten weiterhin.',
              ),
              tr(
                'Was unverändert bleibt: Nicht angekreuzte Presets und Setups sowie nicht vorbereitete Nummern. Presetwahl, Anzeigewerte (Sample-Rate) und Aktionen (Ausgänge umschalten) werden nicht übertragen.',
              ),
              tr(
                'Tipp: Vorher ein Backup sichern (Setups → Weiteres → Backup sichern / laden).',
              ),
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('•  '),
                    Expanded(child: Text(text)),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Future<void> _transfer() async {
    final variant = c.variant;
    final prepared = await c.readOfflinePreparation();
    if (prepared.isEmpty) {
      _msg(tr('Für dieses Modell gibt es keinen Offline-Stand.'));
      return;
    }
    if (!mounted) return;
    var settings = prepared.settings != null;
    var presets = prepared.presets.isNotEmpty;
    var setups = prepared.setups.isNotEmpty && !c.viaHost;
    final ok = await showDesktopDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(tr('Offline-Einstellungen übertragen?')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr(
                      'Nur angekreuzte Daten werden übertragen. Vorbereitete Presets und Setups überschreiben die gleichen Nummern im Gerät. Lautstärken, auch in Setups, werden nie lauter als am Gerät übertragen.',
                    ),
                  ),
                  if (prepared.settings != null)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Einstellungen')),
                      value: settings,
                      onChanged: (v) => update(() => settings = v!),
                    ),
                  if (prepared.presets.isNotEmpty)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Vorbereitete EQ-Presets')),
                      subtitle: Text(
                        prepared.presets
                            .map(
                              (p) =>
                                  '${p.number + 1}: ${p.name.isEmpty ? trf('Preset {n}', {'n': p.number + 1}) : p.name}',
                            )
                            .join('\n'),
                      ),
                      value: presets,
                      onChanged: (v) => update(() => presets = v!),
                    ),
                  if (prepared.setups.isNotEmpty)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Vorbereitete Setups')),
                      subtitle: Text(
                        [
                          ...prepared.setups.map(
                            (s) =>
                                '${s.number}: ${s.name.isEmpty ? trf('Setup {n}', {'n': s.number}) : s.name}',
                          ),
                          if (c.viaHost)
                            tr(
                              'Über den Host nicht möglich: Ein Setup kann Ref Level und Lautstärke enthalten, die der Host aus Sicherheitsgründen nicht übernimmt. Zum Übertragen per USB verbinden.',
                            ),
                        ].join('\n'),
                      ),
                      value: setups,
                      onChanged: c.viaHost
                          ? null
                          : (v) => update(() => setups = v!),
                    ),
                  Text(
                    tr(
                      'Ein höherer Ref Level kann den Ausgang lauter machen, auch wenn die Lautstärke nicht steigt. Ausgänge vorher leiser stellen oder eine Obergrenze aktivieren.',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Abbrechen')),
            ),
            FilledButton(
              onPressed: settings || presets || setups
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: Text(tr('Übertragen')),
            ),
          ],
        ),
      ),
    );
    if (ok != true || c.offline || !mounted) return;
    if (c.variant != variant) throw StateError(tr('Nicht verbunden'));
    setState(() => _transferProgress = 0);
    try {
      final result = await c.transferPrepared(
        withSettings: settings,
        withPresets: presets,
        withSetups: setups,
        progress: (value) {
          if (mounted) setState(() => _transferProgress = value);
        },
      );
      _msg(
        trf(
          '{presets} Presets, {setups} Setups, {settings} Einstellungen übertragen.',
          {
            'presets': result.presets,
            'setups': result.setups,
            'settings': result.settings,
          },
        ),
      );
    } on StateError catch (e) {
      _msg(e.message);
    } finally {
      if (mounted) setState(() => _transferProgress = null);
    }
  }

  Widget _section(String title, List<Widget> children, {Widget? actions}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Panel(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Material(
            color: Colors.transparent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(title, style: ts(16, weight: 600))),
                    ?actions,
                  ],
                ),
                const SizedBox(height: 8),
                ...children,
              ],
            ),
          ),
        ),
      );

  PopupMenuItem<String> _menuItem(String action, String label) =>
      PopupMenuItem(value: action, child: Text(label));

  Widget _editorPanel(List<(int, String)> targets) {
    final targetName =
        targets.where((t) => t.$1 == _target).firstOrNull?.$2 ?? tr('EQ');
    return _section(
      tr('EQ-Preset-Editor'),
      [
        Row(
          children: [
            for (var i = 0; i < targets.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  selected: targets[i].$1 == _target,
                  child: OutlinedButton(
                    key: ValueKey('eq-target-${targets[i].$1}'),
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() => _selectedTarget = targets[i].$1);
                            _sendEditor();
                          },
                    style: OutlinedButton.styleFrom(
                      backgroundColor: targets[i].$1 == _target
                          ? Palette.surf2
                          : Palette.bg,
                      side: BorderSide(
                        color: targets[i].$1 == _target
                            ? Palette.amber
                            : Palette.line,
                        width: targets[i].$1 == _target ? 1.5 : 1,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 9,
                      ),
                      textStyle: ts(
                        14,
                        weight: targets[i].$1 == _target ? 600 : 500,
                      ),
                      foregroundColor: targets[i].$1 == _target
                          ? Palette.text
                          : Palette.muted,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(targets[i].$2, textAlign: TextAlign.center),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        _listenControl(targetName),
        const SizedBox(height: 8),
        if (AppSettings.instance.eqLibraryEnabled)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _oratoryLibrary,
              icon: const Icon(Icons.library_music_outlined),
              label: Text(tr('Bibliothek')),
            ),
          ),
        EqDualControls(
          dual: _editor.dual,
          right: _right,
          onDualChanged: _busy
              ? null
              : (on) {
                  setState(() {
                    _editor.dual = on;
                    if (!on) _right = false;
                  });
                  _sendEditor();
                },
          onSideChanged: (r) => setState(() => _right = r),
          onClear: _busy ? null : () => _run(_clear),
        ),
        const SizedBox(height: 8),
        EqPlot(
          read: _editor.value,
          write: _write,
          eqAddr: _eqAddress,
          btAddr: Adi2Addr.presetEqL,
          selected: _band,
          enabled: true,
          includeBassTreble: _includeBassTreble,
          onSelect: (band) => setState(() => _band = band),
        ),
        Text(
          _editor.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ts(11, color: Palette.muted),
        ),
        EqBandChips(
          selected: _band,
          onSelect: (band) => setState(() => _band = band),
        ),
        const SizedBox(height: 8),
        EqBandControls(
          band: _band,
          address: eqBands[_band].isBassTreble
              ? Adi2Addr.presetEqL
              : _eqAddress,
          read: _editor.value,
          write: _write,
        ),
        EqCurveControls(
          includeBassTreble: _includeBassTreble,
          onChanged: (on) => setState(() => _includeBassTreble = on),
        ),
      ],
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PopupMenuButton<String>(
            enabled: !_busy,
            onSelected: (action) {
              if (action == 'library') {
                _library();
              } else if (action == 'import') {
                _run(_import);
              } else if (action == 'save') {
                _run(_saveEditor);
              } else if (action == 'share') {
                _run(
                  () => _share(
                    _editor.toAppPreset(
                      name: _editor.name.isEmpty ? tr('EQ') : _editor.name,
                    ),
                  ),
                );
              }
            },
            itemBuilder: (_) => [
              _menuItem('library', tr('Aus App-Bibliothek laden')),
              _menuItem('import', tr('Importieren')),
              _menuItem('save', tr('In App-Bibliothek speichern')),
              _menuItem('share', tr('Teilen')),
            ],
            tooltip: tr('Datei'),
            icon: const Icon(Icons.folder_outlined, size: 20),
            color: Palette.surf,
          ),
        ],
      ),
    );
  }

  Widget _presetsPanel() => _section(tr('EQ-Presets (1–20)'), [
    if (_readProgress != null || c.eqPresetReadProgress != null) ...[
      LinearProgressIndicator(value: c.eqPresetReadProgress ?? _readProgress),
      const SizedBox(height: 8),
      Text(
        tr('EQ-Presets werden eingelesen…'),
        style: ts(13, color: Palette.muted),
      ),
    ],
    GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 6,
      crossAxisSpacing: 8,
      mainAxisExtent: 62,
      children: [
        for (var slot = 0; slot < 20; slot++)
          Material(
            color: _slot == slot ? Palette.surf2 : Palette.bg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(
                color: _slot == slot ? Palette.amber : Palette.line,
              ),
            ),
            child: InkWell(
              key: ValueKey('eq-slot-$slot'),
              borderRadius: BorderRadius.circular(10),
              onTap: _busy ? null : () => _selectSlot(slot),
              onLongPress: _busy ? null : () => _run(() => _renameSlot(slot)),
              onSecondaryTap: hostHasInterface && !_busy
                  ? () => _run(() => _renameSlot(slot))
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    Icon(
                      _slot == slot
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      size: 18,
                      color: _slot == slot ? Palette.amber : Palette.muted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            trf('{n}  {name}', {
                              'n': slot + 1,
                              'name': _slotName(slot),
                            }),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ts(
                              13,
                              weight: 600,
                              color: _slot == slot
                                  ? Palette.amber
                                  : Palette.text,
                            ),
                          ),
                          if (c.isPresetPrepared(slot))
                            Text(
                              tr('Vorbereitet'),
                              style: ts(11, color: Palette.amber),
                            ),
                          if (_preset(slot)?.empty == true)
                            Text(
                              tr('Leer'),
                              style: ts(11, color: Palette.muted),
                            ),
                          if (_preset(slot) == null)
                            Text(
                              tr('Nicht eingelesen'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ts(11, color: Palette.muted),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
    const SizedBox(height: 8),
    Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        TextButton.icon(
          onPressed: _busy ? null : () => _run(_store),
          icon: const Icon(Icons.save_outlined, size: 18),
          label: Text(
            c.offline ? tr('In App speichern') : tr('Ins Gerät speichern'),
          ),
        ),
        if (!c.offline) ...[
          TextButton.icon(
            onPressed: _busy ? null : () => _run(_reload),
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(tr('Neu einlesen')),
          ),
        ],
        TextButton.icon(
          onPressed: _busy
              ? null
              : () => setState(() => _clipboard = _editor.copy()),
          icon: const Icon(Icons.copy, size: 18),
          label: Text(tr('Kopieren')),
        ),
        TextButton.icon(
          onPressed: _busy || _clipboard == null
              ? null
              : () {
                  setState(() {
                    _editor.paste(_clipboard!);
                    _right = false;
                  });
                  _sendEditor();
                },
          icon: const Icon(Icons.paste, size: 18),
          label: Text(tr('Einfügen')),
        ),
      ],
    ),
  ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      c,
      c.selectedOutputChanges,
      AppSettings.instance,
    ]),
    builder: (context, _) {
      if (widget.desktopEq) return _desktopEqWorkspace();
      if (widget.desktopSetups) return _desktopSetups();
      final variant = c.variant;
      if (variant == null) return const SizedBox.shrink();
      final targets = [
        for (final output in outputsFor(variant)) (output.address, output.name),
        if (variant.hasInput) (0, tr('Eingang')),
      ];
      return Column(
        children: [
          if (_transferProgress != null) ...[
            LinearProgressIndicator(value: _transferProgress),
            Text(
              trf('Übertragung: {percent} %', {
                'percent': (_transferProgress! * 100).round(),
              }),
            ),
          ],
          Expanded(
            child: AbsorbPointer(
              absorbing: _busy,
              child: AdaptivePageList(
                splitAt: 1,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  _editorPanel(targets),
                  _presetsPanel(),
                  _section(tr('Geräte-Setups 1–9'), [
                    if (c.viaHost && !c.offline)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          tr(
                            'Über den Host gesperrt: Ein Setup oder die Werkseinstellung kann die Lautstärke unbemerkt anheben. Zum Laden per USB verbinden oder am Gerät laden.',
                          ),
                          style: ts(12, color: Palette.muted),
                        ),
                      ),
                    for (var n = 1; n <= 9; n++)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 0),
                        child: Row(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: tr('Umbenennen'),
                                child: InkWell(
                                  onTap:
                                      _busy ||
                                          (c.offline && !c.isSetupPrepared(n))
                                      ? null
                                      : () => _run(() => _renameSetup(n)),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              _setupName(n),
                                              overflow: TextOverflow.ellipsis,
                                              style: ts(15, weight: 500),
                                            ),
                                          ),
                                          if (!c.offline ||
                                              c.isSetupPrepared(n))
                                            const Padding(
                                              padding: EdgeInsets.only(left: 6),
                                              child: Icon(
                                                Icons.edit_outlined,
                                                size: 16,
                                                color: Palette.muted,
                                              ),
                                            ),
                                        ],
                                      ),
                                      if (c.isSetupPrepared(n))
                                        Text(
                                          tr('Vorbereitet'),
                                          style: ts(11, color: Palette.amber),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  style: _compactButton,
                                  onPressed:
                                      _busy ||
                                          c.viaHost ||
                                          (c.offline && !c.isSetupPrepared(n))
                                      ? null
                                      : () => _run(() async {
                                          await c.loadSetup(n);
                                          if (mounted) {
                                            setState(() => _setupSlot = n);
                                          }
                                        }),
                                  child: Text(tr('Laden')),
                                ),
                                TextButton(
                                  style: _compactButton,
                                  onPressed: _busy
                                      ? null
                                      : () => _run(() => _saveSetup(n)),
                                  child: Text(tr('Speichern')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ]),
                  if (!kIsWeb)
                    SetupFilesSection(
                      ctrl: c,
                      suggestedName: _setupName(_setupSlot),
                    ),
                  _section(tr('Weiteres'), [
                    if (c.offline)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(tr('Offline-Stand auf Werkseinstellung')),
                        onTap: _busy
                            ? null
                            : () async {
                                if (await _confirm(
                                  tr('Offline-Stand zurücksetzen?'),
                                  tr(
                                    'Alle Offline-Einstellungen sowie vorbereitete EQ-Presets und Setups dieses Modells werden gelöscht.',
                                  ),
                                  tr('Zurücksetzen'),
                                )) {
                                  await _run(c.resetOffline);
                                }
                              },
                      )
                    else if (!kIsWeb) ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(tr('Backup sichern / laden')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _busy
                            ? null
                            : () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => BackupPage(ctrl: c),
                                ),
                              ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(tr('Offline-Einstellungen übertragen')),
                        trailing: IconButton(
                          tooltip: tr('Info'),
                          icon: const Icon(Icons.info_outline),
                          onPressed: _busy ? null : _transferInfo,
                        ),
                        onTap: _busy ? null : () => _run(_transfer),
                      ),
                    ],
                  ]),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );
}
