import 'desktop/desktop_popup.dart';
import '../desktop/host_interface.dart';

import 'package:flutter/material.dart';

import '../device/adi2_controller.dart';
import '../l10n/l10n.dart';
import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';
import 'param_tile.dart';
import 'theme.dart';
import 'desktop/desktop_widgets.dart';

part 'desktop/desktop_setup_list.dart';

/// Geräte-Setups am Ende der Geräteseite; offline nur der lokale Parameter.
class DeviceSetupSection extends StatefulWidget {
  const DeviceSetupSection({
    super.key,
    required this.ctrl,
    this.compact = false,
    this.desktopList = false,
    this.onManage,
    this.onSelectionChanged,
  });
  final Adi2Controller ctrl;
  final bool compact;
  final bool desktopList;
  final VoidCallback? onManage;
  final ValueChanged<int>? onSelectionChanged;

  @override
  State<DeviceSetupSection> createState() => _DeviceSetupSectionState();
}

class _DeviceSetupSectionState extends State<DeviceSetupSection> {
  int _selected = 1;
  int? _desktopLoadedSlot;
  bool _desktopBusy = false;

  void _desktopRefresh(VoidCallback action) => setState(action);

  void _select(int slot) {
    setState(() => _selected = slot);
    widget.onSelectionChanged?.call(slot);
  }

  Adi2Controller get c => widget.ctrl;

  @override
  void initState() {
    super.initState();
    _selected = c.lastLoadedSetup ?? 1;
  }

  String _name(int n) {
    final name = c.names[0x20 + n];
    return name == null || name.trim().isEmpty
        ? trf('Setup {n}', {'n': n})
        : name;
  }

  Future<bool> _confirm(
    String title,
    String message,
    String button, {
    bool destructive = false,
    Widget? extra,
    bool Function()? validate,
  }) async =>
      await showDesktopDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: extra == null
              ? Text(message)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [Text(message), const SizedBox(height: 12), extra],
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Abbrechen')),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: Palette.red,
                      foregroundColor: Colors.white,
                    )
                  : null,
              onPressed: () {
                if (validate == null || validate()) Navigator.pop(ctx, true);
              },
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _load({int? slot}) async {
    if (c.hostReconnecting) return;
    final n = slot ?? _selected;
    if (widget.desktopList && c.offline) {
      if (c.isSetupPrepared(n)) await c.loadSetup(n);
      return;
    }
    if (c.offline || c.setupLoadBlocked) return;
    if (c.valueOr(Adi2Addr.device, DevIdx.loadVolumeWithSetup, 0) != 0) {
      if (!await _confirm(
        tr('Setup laden?'),
        tr('Die Lautstärke wird mit dem Setup geladen und kann lauter werden.'),
        tr('Laden'),
      )) {
        return;
      }
    }
    if (mounted && !c.offline && !c.setupLoadBlocked && !c.hostReconnecting) {
      await c.loadSetup(n);
      if (mounted && (widget.compact || widget.desktopList)) {
        _desktopRefresh(() => _desktopLoadedSlot = n);
      }
    }
  }

  Future<void> _save() async {
    if (c.hostReconnecting) return;
    final n = _selected;
    final form = GlobalKey<FormState>();
    var edited = _name(n).characters.take(nameLength).toString();
    final ok = await _confirm(
      trf('{name} überschreiben?', {'name': _name(n)}),
      widget.desktopList && c.offline
          ? tr(
              'Die aktuellen Einstellungen werden als Setup in der App gespeichert.',
            )
          : tr('Die aktuellen Einstellungen werden im Gerät gespeichert.'),
      tr('Speichern'),
      extra: !widget.compact
          ? null
          : Form(
              key: form,
              child: TextFormField(
                initialValue: edited,
                autofocus: true,
                maxLength: nameLength,
                decoration: InputDecoration(labelText: tr('Name')),
                onChanged: (value) => edited = value,
                validator: (value) =>
                    value == null ||
                        String.fromCharCodes(nameBytes(value).take(nameLength))
                            .trim()
                            .isEmpty
                    ? tr('Bitte einen Namen eingeben.')
                    : null,
              ),
            ),
      validate: !widget.compact ? null : () => form.currentState!.validate(),
    );
    if (ok &&
        mounted &&
        !c.hostReconnecting &&
        (!c.offline || widget.desktopList)) {
      await c.saveSetup(n);
      if (widget.compact &&
          !c.offline &&
          !c.hostReconnecting &&
          edited.trim() != _name(n)) {
        await c.renameSetup(n, edited.trim());
      }
    }
  }

  Future<void> _factory() async {
    if (c.hostReconnecting || c.offline || c.setupLoadBlocked) return;
    final ok = await _confirm(
      tr('Werkseinstellung laden?'),
      tr(
        'Alle aktuellen Einstellungen des Geräts werden auf Werkseinstellung gesetzt.',
      ),
      tr('Werkseinstellung'),
      destructive: true,
    );
    if (ok &&
        mounted &&
        !c.offline &&
        !c.setupLoadBlocked &&
        !c.hostReconnecting) {
      c.loadFactory();
      if (widget.compact || widget.desktopList) {
        _desktopRefresh(() => _desktopLoadedSlot = null);
      }
    }
  }

  Future<void> _rename(int n) async {
    final form = GlobalKey<FormState>();
    var edited = _name(n).characters.take(nameLength).toString();
    final name = await showDesktopDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Umbenennen')),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: edited,
            autofocus: true,
            maxLength: nameLength,
            decoration: InputDecoration(labelText: tr('Name')),
            onChanged: (value) => edited = value,
            validator: (value) =>
                value == null ||
                    String.fromCharCodes(nameBytes(value).take(nameLength))
                        .trim()
                        .isEmpty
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
                Navigator.pop(ctx, edited.trim());
              }
            },
            child: Text(tr('Speichern')),
          ),
        ],
      ),
    );
    if (name != null && mounted && (!c.offline || widget.desktopList)) {
      await c.renameSetup(n, name);
    }
  }

  Widget _compact() => _desktopCompactSetups();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => widget.desktopList
        ? _desktopSetupList()
        : widget.compact
        ? _compact()
        : Panel(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Material(
              color: Colors.transparent,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Setup'), style: ts(16, weight: 600)),
                  const SizedBox(height: 8),
                  ParamTile(
                    ctrl: c,
                    address: Adi2Addr.device,
                    def: deviceParams(
                      c.variant!,
                    ).firstWhere((d) => d.index == DevIdx.loadVolumeWithSetup),
                  ),
                  if (!c.offline) ...[
                    const SizedBox(height: 8),
                    GridView.count(
                      crossAxisCount: 3,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      mainAxisExtent: 64,
                      children: [
                        for (var n = 1; n <= 9; n++)
                          Semantics(
                            selected: _selected == n,
                            child: Material(
                              color: _selected == n
                                  ? Palette.amber.withValues(alpha: 0.15)
                                  : Palette.bg,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                                side: BorderSide(
                                  color: _selected == n
                                      ? Palette.amber
                                      : Palette.line,
                                ),
                              ),
                              child: InkWell(
                                key: ValueKey('device-setup-$n'),
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => _select(n),
                                onLongPress: () => _rename(n),
                                onSecondaryTap: hostHasInterface
                                    ? () => _rename(n)
                                    : null,
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: Text(
                                      _name(n),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: ts(
                                        14,
                                        weight: 600,
                                        color: _selected == n
                                            ? Palette.amber
                                            : Palette.text,
                                      ),
                                    ),
                                  ),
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
                        TextButton(
                          onPressed: c.setupLoadBlocked ? null : _load,
                          child: Text(tr('Laden')),
                        ),
                        TextButton(
                          onPressed: _save,
                          child: Text(tr('Speichern')),
                        ),
                        TextButton(
                          onPressed: c.setupLoadBlocked ? null : _factory,
                          child: Text(tr('Werkseinstellung')),
                        ),
                      ],
                    ),
                    if (c.setupLoadBlocked)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          tr(
                            'Über den Host gesperrt: Ein Setup oder die Werkseinstellung kann die Lautstärke unbemerkt anheben. Zum Laden per USB verbinden oder am Gerät laden.',
                          ),
                          style: ts(12, color: Palette.muted),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
  );
}
