part of '../setups_page.dart';

extension _DesktopEqWorkspace on _SetupsPageState {
  String _desktopFavoriteKey(AppEqPreset preset) {
    String values(Map<int, int> data) {
      final keys = data.keys.toList()..sort();
      return keys.map((key) => '$key:${data[key]}').join(',');
    }

    // Existing files have no persistent IDs. Include their sound data so two
    // different presets with the same name can be favorited independently.
    return 'app|${preset.name}|${preset.dual}|${values(preset.left)}|${values(preset.right)}';
  }

  void _desktopCapture() {
    _editor.loadAppPreset(
      AppEqPreset(
        name: (c.eqValue(_target + 1, EqIdx2.presetSelect) ?? 0) >= 2
            ? c.presetName(
                (c.eqValue(_target + 1, EqIdx2.presetSelect)! - 2).clamp(0, 19),
              )
            : tr('EQ'),
        dual:
            c.valueOr(
              _target,
              _target == Adi2Addr.input ? 8 : OutIdx.dualEq,
              0,
            ) !=
            0,
        left: {for (var i = 3; i <= 26; i++) i: ?c.eqValue(_target + 1, i)},
        right: {for (var i = 3; i <= 19; i++) i: ?c.eqValue(_target + 2, i)},
      ),
    );
  }

  Future<void> _desktopLoadDevicePreset() async {
    final target = _target;
    final select = _slot + 2;
    final history = c.eqHistory(target);
    if (history.busy || !await confirmDesktopEqPresetLoad(context, history)) {
      return;
    }
    if (!mounted ||
        c.hostReconnecting ||
        target != _target ||
        history != c.eqHistory(target)) {
      return;
    }
    await _run(() => history.load(() => c.loadEqPreset(target + 1, select)));
  }

  Future<void> _desktopStoreSlot() async {
    final slot = _slot;
    final target = _target;
    final name = await _nameDialog(
      trf('Preset {n} überschreiben?', {'n': slot + 1}),
      c.presetName(slot),
      device: true,
      store: true,
    );
    if (name == null || !mounted || c.hostReconnecting) return;
    await c.storeEqPreset(
      target + 1,
      target + 2,
      slot,
      name,
      c.valueOr(target, target == Adi2Addr.input ? 8 : OutIdx.dualEq, 0) != 0,
    );
    c.eqHistory(target).markSaved();
  }

  String _desktopSlotName(int slot) {
    if (c.names[slot + 1]?.trim().isNotEmpty == true) return c.presetName(slot);
    final name = _preset(slot)?.name;
    return name == null || name.isEmpty ? c.presetName(slot) : name;
  }

  Future<void> _desktopRenameSlot(int slot) async {
    final preset = _preset(slot);
    if (preset == null || preset.empty) return;
    final name = await _nameDialog(
      tr('Umbenennen'),
      _desktopSlotName(slot),
      device: true,
    );
    if (name == null || !mounted || c.hostReconnecting || name == preset.name) {
      return;
    }
    // Rename the stored preset, preserving its data and the live EQ. The list
    // keeps reading the controller's names, including external device changes.
    await c.storeEqPresetData(
      slot,
      preset.left,
      preset.right,
      preset.dual,
      name,
    );
  }

  Future<void> _desktopLibraryDetail(EqLibraryEntry entry) async {
    final preset = await showDesignPage<AppEqPreset>(
      context: context,
      builder: (_) => EqLibraryDetailPage(entry: entry),
    );
    final items = await EqLibrary.load();
    if (!mounted) return;
    _desktopRefresh(() => _items = items);
    if (preset != null && !c.hostReconnecting) {
      _desktopSelectedPreset = preset;
      _loadAppPreset(preset);
    }
  }

  Widget _desktopEqWorkspace() {
    final variant = c.variant;
    if (variant == null) return const SizedBox.shrink();
    final targets = [
      for (final output in outputsFor(variant)) (output.address, output.name),
      if (variant.hasInput) (Adi2Addr.input, tr('Eingang')),
    ];
    final target =
        targets.where((t) => t.$1 == _target).firstOrNull ?? targets.first;
    final tabs = <(String, String)>[
      ('device', tr('Gerät 1–20')),
      ('personal', tr('Meine Presets')),
      ('favorites', tr('Favoriten')),
    ];
    final tab = tabs.any((t) => t.$1 == _desktopTab) ? _desktopTab : 'device';
    final selectedPreset = tab == 'device'
        ? _desktopSlotPreset()
        : _desktopSelectedPreset;
    final favorite =
        selectedPreset != null &&
        AppSettings.instance.eqFavorites.contains(
          _desktopFavoriteKey(selectedPreset),
        );
    final page = DesktopPageFrame(
      key: const ValueKey('desktop-eq-page'),
      title: tr('EQ & Presets'),
      compactHeader: true,
      // Segment widths follow the widest single-line label plus padding.
      // SegmentedButton does not forward min/max size to its TextButtons:
      // reduce their intrinsic 40px height to 28px with vertical density too,
      // otherwise the children extend below the constrained header control.
      titleAccessory: SizedBox(
        height: 28,
        child: SegmentedButton<int>(
          key: const ValueKey('desktop-eq-target'),
          showSelectedIcon: false,
          segments: [
            for (final t in targets)
              ButtonSegment(
                value: t.$1,
                label: Text(
                  t.$2,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                ),
              ),
          ],
          selected: {target.$1},
          style: ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(Size(0, 28)),
            maximumSize: const WidgetStatePropertyAll(
              Size(double.infinity, 28),
            ),
            textStyle: WidgetStatePropertyAll(dts(12, height: 1)),
            alignment: Alignment.center,
            visualDensity: const VisualDensity(horizontal: 0, vertical: -3),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 14),
            ),
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? Palette.amber
                  : Palette.muted,
            ),
            backgroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? Palette.surf2
                  : Palette.bg,
            ),
          ),
          onSelectionChanged: _busy || c.hostReconnecting
              ? null
              : (values) {
                  final value = values.single;
                  _desktopRefresh(() {
                    _selectedTarget = value == Adi2Addr.input ? value : null;
                    if (value != Adi2Addr.input) c.selectedOutput = value;
                  });
                  _sendEditor();
                },
        ),
      ),
      child: AbsorbPointer(
        absorbing: _busy || c.hostReconnecting,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 62,
              child: EqPage(
                key: ValueKey(('desktop-eq-editor', target.$1)),
                ctrl: c,
                channelAddr: target.$1,
                title: target.$2,
                embedded: true,
                desktop: true,
                desktopPresets: false,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 38,
              child: DesktopCard(
                title: tr('Presets'),
                expand: true,
                trailing: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _listenControl(target.$2, desktop: true),
                    const SizedBox(height: 10),
                    if (target.$1 != Adi2Addr.input &&
                        c.value(target.$1 + 1, EqIdx2.loadBtWithPreset) !=
                            null) ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: DesktopLoadBtToggle(
                          ctrl: c,
                          leftAddr: target.$1 + 1,
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Row(
                      children: [
                        for (final t in tabs)
                          Expanded(
                            child: TextButton(
                              key: ValueKey('desktop-eq-tab-${t.$1}'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                foregroundColor: tab == t.$1
                                    ? Palette.amber
                                    : Palette.muted,
                                shape: const RoundedRectangleBorder(),
                                side: tab == t.$1
                                    ? const BorderSide(color: Palette.amber)
                                    : BorderSide.none,
                              ),
                              onPressed: () => _desktopRefresh(() {
                                _desktopTab = t.$1;
                                _desktopQuery = '';
                                _desktopSelectedPreset = null;
                              }),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(t.$2, style: dts(11)),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (tab != 'device')
                      TextField(
                        key: ValueKey('desktop-eq-search-$tab'),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search, size: 18),
                          labelText: tr('Suchen'),
                        ),
                        onChanged: (value) => _desktopRefresh(() {
                          _desktopQuery = value;
                          _desktopSelectedPreset = null;
                        }),
                      ),
                    if (_readProgress != null || c.eqPresetReadProgress != null)
                      LinearProgressIndicator(
                        value: _readProgress ?? c.eqPresetReadProgress,
                      ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: switch (tab) {
                        'device' => _desktopDevicePresets(),
                        'personal' => _desktopPersonalPresets(false),
                        'favorites' => _desktopFavorites(),
                        _ => _desktopFavorites(),
                      },
                    ),
                    const Divider(),
                    Wrap(
                      key: const ValueKey('desktop-preset-actions'),
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (tab == 'device') ...[
                          TextButton(
                            key: const ValueKey('desktop-device-preset-load'),
                            onPressed: _desktopLoadDevicePreset,
                            child: Text(tr('Laden')),
                          ),
                          TextButton(
                            key: const ValueKey('desktop-device-preset-save'),
                            onPressed: () => _run(_desktopStoreSlot),
                            child: Text(tr('Speichern')),
                          ),
                          TextButton(
                            key: const ValueKey('desktop-device-preset-rename'),
                            onPressed:
                                _preset(_slot) == null || _preset(_slot)!.empty
                                ? null
                                : () => _run(() => _desktopRenameSlot(_slot)),
                            child: Text(tr('Umbenennen')),
                          ),
                          if (!c.offline)
                            TextButton(
                              onPressed: () => _run(_reload),
                              child: Text(tr('Neu einlesen')),
                            ),
                        ],
                        if (tab != 'device') ...[
                          TextButton(
                            key: const ValueKey('desktop-personal-preset-load'),
                            onPressed: selectedPreset == null
                                ? null
                                : () => _loadAppPreset(
                                    selectedPreset,
                                    apply: true,
                                  ),
                            child: Text(tr('Laden')),
                          ),
                          TextButton(
                            key: const ValueKey(
                              'desktop-personal-preset-rename',
                            ),
                            onPressed: selectedPreset == null
                                ? null
                                : () => _run(
                                    () => _desktopPersonalAction(
                                      'rename',
                                      selectedPreset,
                                    ),
                                  ),
                            child: Text(tr('Umbenennen')),
                          ),
                          TextButton(
                            key: const ValueKey(
                              'desktop-personal-preset-delete',
                            ),
                            onPressed: selectedPreset == null
                                ? null
                                : () => _run(
                                    () => _desktopPersonalAction(
                                      'delete',
                                      selectedPreset,
                                    ),
                                  ),
                            child: Text(tr('Löschen')),
                          ),
                        ],
                        TextButton(
                          key: const ValueKey('desktop-eq-save-favorite'),
                          onPressed:
                              tab == 'device' &&
                                  (_preset(_slot) == null ||
                                      _preset(_slot)!.empty)
                              ? null
                              : () => _run(
                                  () => _desktopSaveFavorite(
                                    deviceSlot: tab == 'device',
                                  ),
                                ),
                          child: Text(
                            favorite
                                ? tr('Aus Favoriten entfernen')
                                : tr('Als Favorit speichern'),
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('desktop-eq-save-personal'),
                          onPressed: () => _run(() async {
                            _desktopCapture();
                            await _saveEditor(markCurrentSaved: true);
                          }),
                          child: Text(tr('In App speichern')),
                        ),
                        TextButton(
                          onPressed: () => _run(_import),
                          child: Text(tr('Importieren')),
                        ),
                        TextButton(
                          onPressed: () => _run(() async {
                            if (selectedPreset != null) {
                              await _share(selectedPreset);
                            } else {
                              _desktopCapture();
                              await _share(_editor.toAppPreset());
                            }
                          }),
                          child: Text(tr('Exportieren')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Focus(
      onKeyEvent: (_, event) =>
          handleDesktopEqHistoryKey(c.eqHistory(_target), event),
      child: page,
    );
  }

  Widget _desktopDevicePresets() {
    final active = c.eqValue(_target + 1, EqIdx2.presetSelect);
    return Column(
      key: const ValueKey('desktop-device-preset-grid'),
      children: [
        for (var row = 0; row < 10; row++)
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var col = 0; col < 2; col++)
                  Expanded(child: _desktopDevicePreset(row + col * 10, active)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _desktopDevicePreset(int slot, int? active) => Padding(
    padding: const EdgeInsets.all(2),
    child: OutlinedButton(
      key: ValueKey('desktop-device-preset-$slot'),
      style: OutlinedButton.styleFrom(
        minimumSize: Size.zero,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide(color: _slot == slot ? Palette.amber : Palette.line),
        backgroundColor: _slot == slot
            ? Palette.amber.withValues(alpha: 0.08)
            : null,
      ),
      onPressed: () => _selectSlot(slot),
      onLongPress: () => _run(() => _desktopRenameSlot(slot)),
      child: Row(
        children: [
          Text(
            '${slot + 1}'.padLeft(2, '0'),
            style: dts(
              12,
              color: active == slot + 2 ? Palette.amber : Palette.muted,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _desktopSlotName(slot),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: dts(12),
            ),
          ),
          if (active == slot + 2)
            Icon(
              Icons.check,
              size: 14,
              color: Palette.amber,
              semanticLabel: tr('Aktiv'),
            ),
        ],
      ),
    ),
  );

  AppEqPreset? _desktopSlotPreset() {
    final data = _preset(_slot);
    if (data == null || data.empty) return null;
    return AppEqPreset(
      name: _desktopSlotName(_slot),
      dual: data.dual,
      left: data.left,
      right: data.right,
    );
  }

  Future<void> _desktopSaveFavorite({bool deviceSlot = false}) async {
    var preset = deviceSlot ? _desktopSlotPreset() : _desktopSelectedPreset;
    if (deviceSlot && preset == null) return;
    if (preset == null) {
      _desktopCapture();
      final name = await _nameDialog(tr('Als Favorit speichern'), _editor.name);
      if (name == null || !mounted) return;
      preset = _editor.toAppPreset(name: name);
    }
    final key = _desktopFavoriteKey(preset);
    if (!_items.any((item) => _desktopFavoriteKey(item) == key)) {
      await _saveItems([..._items, preset]);
    }
    await AppSettings.instance.toggleEqFavorite(key);
  }

  Future<void> _desktopPersonalAction(String action, AppEqPreset preset) async {
    if (action == 'favorite') {
      await AppSettings.instance.toggleEqFavorite(_desktopFavoriteKey(preset));
    } else {
      await _appAction(action, preset);
      if (mounted && (action == 'rename' || action == 'delete')) {
        _desktopRefresh(() => _desktopSelectedPreset = null);
      }
    }
  }

  Widget _desktopPersonalPresets(bool favorites) {
    final items = _items
        .where(
          (p) =>
              p.name.toLowerCase().contains(
                _desktopQuery.trim().toLowerCase(),
              ) &&
              (!favorites ||
                  AppSettings.instance.eqFavorites.contains(
                    _desktopFavoriteKey(p),
                  )),
        )
        .toList();
    return ListView(
      children: [
        if (items.isEmpty)
          ListTile(title: Text(tr('Keine passenden Presets.'), style: dts(12))),
        for (final preset in items) _desktopPersonalRow(preset),
      ],
    );
  }

  Widget _desktopPersonalRow(AppEqPreset preset) {
    final favorite = AppSettings.instance.eqFavorites.contains(
      _desktopFavoriteKey(preset),
    );
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(
        preset.name,
        style: dts(12),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      selected: identical(_desktopSelectedPreset, preset),
      selectedTileColor: Palette.amber.withValues(alpha: 0.08),
      onTap: () {
        _desktopSelectedPreset = preset;
        _loadAppPreset(preset);
      },
      leading: IconButton(
        tooltip: favorite
            ? tr('Aus Favoriten entfernen')
            : tr('Zu Favoriten hinzufügen'),
        icon: Icon(
          favorite ? Icons.star : Icons.star_border,
          color: favorite ? Palette.amber : Palette.muted,
          size: 18,
        ),
        onPressed: () =>
            AppSettings.instance.toggleEqFavorite(_desktopFavoriteKey(preset)),
      ),
      trailing: PopupMenuButton<String>(
        onSelected: (action) =>
            _run(() => _desktopPersonalAction(action, preset)),
        itemBuilder: (_) => [
          _menuItem(
            'favorite',
            favorite
                ? tr('Aus Favoriten entfernen')
                : tr('Als Favorit speichern'),
          ),
          _menuItem('share', tr('Exportieren')),
          _menuItem('rename', tr('Umbenennen')),
          _menuItem('delete', tr('Löschen')),
        ],
      ),
    );
  }

  Widget _desktopFavorites() {
    if (!eqLibraryAvailable) return _desktopPersonalPresets(true);
    return _desktopLibraryPresets(true);
  }

  Widget _desktopLibraryPresets(bool favorites) {
    if (!eqLibraryAvailable) return const SizedBox.shrink();
    _desktopLibrary ??= EqPresetLibrary.load();
    return FutureBuilder<List<EqLibraryEntry>>(
      future: _desktopLibrary,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text(tr('Bibliothek konnte nicht geladen werden.')),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final entries = snapshot.data!
            .where(
              (e) =>
                  e.matches(_desktopQuery) &&
                  (!favorites ||
                      AppSettings.instance.eqFavorites.contains(e.favoriteKey)),
            )
            .toList();
        final personal = favorites
            ? _items
                  .where(
                    (p) =>
                        AppSettings.instance.eqFavorites.contains(
                          _desktopFavoriteKey(p),
                        ) &&
                        p.name.toLowerCase().contains(
                          _desktopQuery.trim().toLowerCase(),
                        ),
                  )
                  .toList()
            : <AppEqPreset>[];
        return ListView(
          children: [
            for (final preset in personal) _desktopPersonalRow(preset),
            if (entries.isEmpty && personal.isEmpty)
              ListTile(
                title: Text(tr('Keine passenden Presets.'), style: dts(12)),
              ),
            for (final entry in entries)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${entry.brand} ${entry.model}',
                  style: dts(12),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${entry.variant} · ${entry.target}',
                  style: dts(10, color: Palette.muted),
                  maxLines: 2,
                ),
                onTap: () => _desktopLibraryDetail(entry),
                leading: IconButton(
                  tooltip:
                      AppSettings.instance.eqFavorites.contains(
                        entry.favoriteKey,
                      )
                      ? tr('Aus Favoriten entfernen')
                      : tr('Zu Favoriten hinzufügen'),
                  icon: Icon(
                    AppSettings.instance.eqFavorites.contains(entry.favoriteKey)
                        ? Icons.star
                        : Icons.star_border,
                    size: 18,
                    color: Palette.amber,
                  ),
                  onPressed: () =>
                      AppSettings.instance.toggleEqFavorite(entry.favoriteKey),
                ),
                trailing: TextButton(
                  onPressed: () => _desktopLibraryDetail(entry),
                  child: Text(tr('Übernehmen'), style: dts(11)),
                ),
              ),
            if (!favorites)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  eqLibraryCredit(),
                  style: dts(10, color: Palette.muted),
                ),
              ),
          ],
        );
      },
    );
  }
}
