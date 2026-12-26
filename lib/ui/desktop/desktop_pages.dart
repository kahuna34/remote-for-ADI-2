part of '../home_page.dart';

Widget _desktopInputs(
  BuildContext context,
  Adi2Controller c,
  VoidCallback? onEq,
  AnalyzerController? analyzer,
) {
  final v = c.variant!;
  if (!v.hasInput) return const SizedBox.shrink();
  final analog = inputParams(v)
      .where((d) => c.value(Adi2Addr.input, d.index) != null)
      .toList();
  final riaa = analog.where((d) => d.index == 11 || d.index == 12).toList();
  Widget tile(ParamDef d) => ParamTile(
    ctrl: c,
    address: Adi2Addr.input,
    def: d,
    desktop: true,
    desktopCompact: true,
    formatOverride: v == Adi2Variant.pro4ex && d.index == 1
        ? (raw) => tr(exInputRef[(raw + 6).clamp(0, 10)])
        : null,
  );
  return DesktopPageFrame(
    key: const ValueKey('desktop-inputs-page'),
    title: null,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 48,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 56,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 3,
                      child: SingleChildScrollView(
                        key: const ValueKey('desktop-input-settings-scroll'),
                        child: DesktopCard(
                          key: const ValueKey('desktop-input-settings'),
                          title: tr('Analog In'),
                          compact: true,
                          child: Column(
                            children: [
                              for (final d in analog)
                                if (!v.isPro4 || !riaa.contains(d)) tile(d),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (v.isPro4 && riaa.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Expanded(
                        child: RiaaSection(
                          ctrl: c,
                          desktop: true,
                          fillPanel: true,
                          children: [for (final r in riaa) tile(r)],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (analyzer != null) ...[
                const SizedBox(width: 10),
                SizedBox(
                  width: 220,
                  child: _DesktopInputLevels(ctrl: c, controller: analyzer),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 52,
          child: EqPage(
            key: const ValueKey('desktop-input-eq'),
            ctrl: c,
            channelAddr: Adi2Addr.input,
            title: tr('Eingang'),
            embedded: true,
            desktop: true,
          ),
        ),
      ],
    ),
  );
}

Widget _desktopDevice(Adi2Controller c, AnalyzerController? analyzer) {
  final defs = deviceParams(
    c.variant!,
    ess: c.hasEss,
  ).where((d) => c.value(Adi2Addr.device, d.index) != null).toList();
  const headerIndices = {6, DevIdx.clockSource};
  final groups = <(String, Set<int>)>[
    (tr('Betrieb'), {2, 25, 37, DevIdx.loadVolumeWithSetup}),
    (tr('Ausgänge'), {1, 8, 9, 10, 11, 12}),
    (tr('Digital'), {7, DevIdx.sampleRate, 40, 41, 42, 43}),
    (tr('DSD'), {3, 4, 5}),
    (tr('Display'), {32, 33, 34, 35, 36}),
    (tr('Tasten neu belegen'), remapKeyIndices),
  ];
  final grouped = [
    for (var n = 0; n < groups.length; n++)
      defs
          .where(
            (d) =>
                !headerIndices.contains(d.index) &&
                (groups[n].$2.contains(d.index) ||
                    n == 0 && !groups.any((g) => g.$2.contains(d.index))),
          )
          .toList(),
  ];
  Widget tile(ParamDef d, {bool header = false}) => ParamTile(
    ctrl: c,
    address: Adi2Addr.device,
    def: d,
    desktop: true,
    desktopCompact: true,
    desktopHeader: header,
  );
  // „Tasten neu belegen“ steht in der Karte „Betrieb“ als eigene Spalte;
  // die Karte ist dafür doppelt so breit.
  final remap = groups.length - 1;
  final withRemap = grouped[remap].isNotEmpty;
  Widget tiles(List<ParamDef> params) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [for (final d in params) tile(d)],
  );
  Widget group(int n) => DesktopCard(
    key: ValueKey('desktop-device-group-$n'),
    title: groups[n].$1,
    compact: true,
    child: n == 0 && withRemap
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: tiles(grouped[0])),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  key: const ValueKey('desktop-device-remap-keys'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        groups[remap].$1,
                        style: dts(12, weight: 600, color: Palette.muted),
                      ),
                    ),
                    tiles(grouped[remap]),
                  ],
                ),
              ),
            ],
          )
        : tiles(grouped[n]),
  );

  final hasLoopback = outputsFor(c.variant!)
      .any((o) => c.value(o.address, OutIdx.loopback) != null);
  int span(int n) => n == 0 && withRemap ? 2 : 1;
  // Reihen mit vier Spalten; alle Karten einer Reihe sind gleich hoch.
  // Der Loopback-Bereich belegt in der ersten Reihe zwei Spalten.
  final heights = [
    for (var n = 0; n < grouped.length; n++)
      n == remap
          ? 0
          : n == 0 && withRemap
          ? 48 + 36 * math.max(grouped[0].length, grouped[remap].length + 1)
          : grouped[n].isEmpty
          ? 0
          : 48 + 36 * grouped[n].length,
  ];
  final ordered =
      [
        for (var n = 0; n < heights.length; n++)
          if (heights[n] > 0) n,
      ]..sort((a, b) {
        // Betrieb (mit Tasten) zuerst, sonst nach Höhe.
        if (span(a) != span(b)) return span(b) - span(a);
        final byHeight = heights[b].compareTo(heights[a]);
        return byHeight == 0 ? a.compareTo(b) : byHeight;
      });
  final rows = <List<int>>[];
  var free = 0;
  for (final n in ordered) {
    if (rows.isEmpty || free < span(n)) {
      rows.add([]);
      free = rows.length == 1 && hasLoopback ? 2 : 4;
    }
    rows.last.add(n);
    free -= span(n);
  }

  // Festes Raster aus vier Spalten: alle Kanten liegen in jeder Reihe gleich.
  Widget row(int index) {
    final cells = rows[index];
    final loopback = hasLoopback && index == 0;
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 12.0;
        final cell = (box.maxWidth - 3 * gap) / 4;
        double width(int span) => span * cell + (span - 1) * gap;
        return IntrinsicHeight(
          key: ValueKey('desktop-device-row-$index'),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (loopback) ...[
                SizedBox(
                  width: width(2),
                  child: LoopbackSection(
                    ctrl: c,
                    analyzer: analyzer,
                    desktop: true,
                    desktopCompact: true,
                  ),
                ),
                const SizedBox(width: gap),
              ],
              for (var i = 0; i < cells.length; i++) ...[
                if (i > 0) const SizedBox(width: gap),
                SizedBox(width: width(span(cells[i])), child: group(cells[i])),
              ],
            ],
          ),
        );
      },
    );
  }

  return DesktopPageFrame(
    key: const ValueKey('desktop-device-page'),
    title: tr('Geräteeinstellungen'),
    actions: Row(
      key: const ValueKey('desktop-device-header-controls'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final d in defs.where((d) => headerIndices.contains(d.index)))
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: SizedBox(width: 250, child: tile(d, header: true)),
          ),
      ],
    ),
    child: SingleChildScrollView(
      key: const ValueKey('desktop-device-scroll'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            row(i),
          ],
        ],
      ),
    ),
  );
}

Widget _desktopStatus(BuildContext context, Adi2Controller c) {
  final s = c.status;
  final v = c.variant!;
  final actions = DesktopHostActions.maybeOf(context);
  final defs = deviceParams(v, ess: c.hasEss);
  String? value(int index) {
    final def = defs.where((d) => d.index == index).firstOrNull;
    final raw = c.value(Adi2Addr.device, index);
    return def == null || raw == null ? null : def.format(raw);
  }

  final output =
      outputsFor(v).where((o) => o.address == c.selectedOutput).firstOrNull ??
      outputsFor(v).first;
  final warnings = <String>[
    if (s != null) ...[
      if (s.dcDetectLine) tr('DC erkannt Line'),
      if (s.dcDetectPhones) tr('DC erkannt Phones'),
      if (s.dcErrorPhones1) tr('DC-Fehler Phones 1'),
      if (!v.isDac && s.dcErrorPhones2) tr('DC-Fehler Phones 2'),
      if (s.overCurrentPhones1) tr('Überstrom Phones 1'),
      if (!v.isDac && s.overCurrentPhones2) tr('Überstrom Phones 2'),
    ],
  ];
  Widget card(
    String title,
    List<Widget> children, {
    Key? key,
    Widget? trailing,
  }) => DesktopCard(
    key: key,
    title: title,
    compact: true,
    trailing: trailing,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
  final usb = desktopInputStates(c).firstWhere((row) => row.id == 'usb');
  return DesktopPageFrame(
    key: const ValueKey('desktop-status-page'),
    title: tr('Status'),
    child: DesktopDenseInfo(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinuxAudioSettings(host: c.host, statusOnly: true),
          // Alle Karten einer Reihe gleich hoch (höchster Inhalt).
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: card(
                    tr('Gerät'),
                    [
                      DesktopInfoRow(tr('Modell'), c.deviceLabel),
                      if (!kIsWeb && c.deviceSerial != null)
                        DesktopInfoRow(tr('Seriennummer'), c.deviceSerial!),
                      if (v.isDac || s != null || value(6) != null)
                        DesktopInfoRow(
                          tr('Basic Mode'),
                          v.isDac
                              ? 'DAC'
                              : s == null
                              ? value(6)!
                              : const [
                                      'Auto',
                                      'AD/DA',
                                      'USB',
                                      'Preamp',
                                      'Dig Thru',
                                      'DAC',
                                    ].elementAtOrNull(s.deviceMode) ??
                                    value(6) ??
                                    '—',
                        ),
                      if (c.adConverter case final converter?)
                        DesktopInfoRow(tr('AD-Wandler'), converter),
                      if (c.daConverter case final converter?)
                        DesktopInfoRow(tr('DA-Wandler'), converter),
                      if (s != null)
                        DesktopInfoRow(
                          tr('Stromversorgung'),
                          s.powerFail ? tr('Warnung') : tr('OK'),
                          color: s.powerFail ? Palette.red : Palette.green,
                        ),
                      if (s != null)
                        Tooltip(
                          key: const ValueKey('desktop-status-warnings'),
                          // Keep every reported warning available without a tall
                          // label taking space away from the output cards.
                          message: warnings.isEmpty
                              ? tr('OK')
                              : warnings.join('\n'),
                          child: DesktopInfoRow(
                            tr('Schutz & Warnungen'),
                            warnings.isEmpty ? tr('OK') : tr('Warnung'),
                            color: warnings.isEmpty
                                ? Palette.green
                                : Palette.red,
                          ),
                        ),
                    ],
                    trailing: IconButton(
                      tooltip: tr('Lautstärkeschutz'),
                      constraints: const BoxConstraints.tightFor(
                        width: 24,
                        height: 24,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.shield_outlined, size: 16),
                      onPressed: () => showProtection(context, c, output),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: card(tr('Clock / Sync'), [
                    if (s != null)
                      DesktopInfoRow(tr('Clock'), tr(s.clockSourceName)),
                    if (value(DevIdx.sampleRate) case final rate?)
                      DesktopInfoRow(tr('Sample Rate'), rate),
                    if (s == null)
                      Text(
                        tr('Warte auf Status …'),
                        style: dts(11, color: Palette.muted),
                      ),
                  ]),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: card(tr('USB / Host'), [
                    // Device sample rate is already in Clock/Sync; USB has no lock telemetry.
                    if (usb.selected)
                      DesktopInfoRow(
                        tr('USB-Wiedergabe'),
                        tr('Aktiv'),
                        color: Palette.amber,
                      ),
                    if (c.usbClockWarning)
                      Text(
                        tr('USB stumm: Clock nicht intern'),
                        style: dts(10, color: Palette.amber),
                      ),
                    if (!kIsWeb && c.usesLocalHost && actions?.version != null)
                      DesktopInfoRow(tr('Host-Version'), actions!.version!),
                    if (!kIsWeb && actions != null && c.usesLocalHost) ...[
                      DesktopInfoRow(
                        tr('Verbundene Clients'),
                        '${actions.clientCount}',
                      ),
                      for (final client in actions.clients)
                        DesktopInfoRow(client.name, client.type ?? '—'),
                    ],
                  ], key: const ValueKey('desktop-status-input-usb')),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: Column(
              key: const ValueKey('desktop-channel-status'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Eingänge'), style: dts(14, weight: 600)),
                const SizedBox(height: 6),
                _desktopInputStatus(c),
                const SizedBox(height: 10),
                Text(tr('Ausgänge'), style: dts(14, weight: 600)),
                const SizedBox(height: 6),
                // Nur so hoch wie der Inhalt, alle Ausgänge gleich hoch.
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, o) in outputsFor(v).indexed) ...[
                        if (i > 0) const SizedBox(width: 10),
                        Expanded(
                          child: _OutputStatus(ctrl: c, out: o, desktop: true),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _desktopOutputStatus(
  Adi2Controller c,
  OutputInfo o,
  List<(String, String)> rows,
  List<String> dsp,
) {
  final s = c.status;
  final a = o.address;
  final firstPhones = a == Adi2Addr.ph12;
  final dc = o.phones
      ? s?.dcDetectPhones == true ||
            (firstPhones
                ? s?.dcErrorPhones1 == true
                : s?.dcErrorPhones2 == true)
      : s?.dcDetectLine == true;
  final over =
      o.phones &&
      (firstPhones
          ? s?.overCurrentPhones1 == true
          : s?.overCurrentPhones2 == true);
  final inactive =
      !c.variant!.isDac && firstPhones && c.valueOr(Adi2Addr.device, 8, 0) == 0;
  final mute = c.valueOr(a, OutIdx.mute, 0) != 0;
  final auto = c.autoMuted(a);
  final states = <String>[
    if (s == null) tr('Warte auf Status …'),
    if (dc) tr('DC-Schutz'),
    if (over) tr('Überstrom'),
    if (s?.powerFail == true) tr('Stromversorgung'),
    if (inactive) tr('Inaktiv'),
    if (auto) tr('Auto-Mute'),
    if (mute) tr('Stumm'),
  ];
  final warning = dc || over || s?.powerFail == true;
  return DesktopCard(
    title: o.name,
    compact: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DesktopInfoRow(
          tr('Output State'),
          states.isEmpty ? tr('Aktiv') : states.join(' · '),
          color: warning || mute || auto
              ? Palette.red
              : inactive || s == null
              ? Palette.muted
              : Palette.green,
        ),
        for (final row in rows) DesktopInfoRow(row.$1, row.$2),
        if (s != null)
          DesktopInfoRow(
            tr('Format'),
            (o.phones ? s.dsdPhones : s.dsdLine) ? 'DSD' : 'PCM',
          ),
        if (c.outputDaFilterValue(a) != null)
          DesktopInfoRow(tr('DA-Filter'), c.formatOutputDaFilter(a)),

        if (c.valueOr(a, OutIdx.lockVolume, 0) != 0)
          DesktopInfoRow(tr('Lock'), tr('An')),
        if (c.valueOr(a, OutIdx.dim, 0) != 0)
          DesktopInfoRow(tr('Dim'), tr('An')),
        // DSP-Funktionen immer als unterste Zeile; aktive rechtsbündig.
        DesktopInfoRow(
          tr('DSP-Funktionen'),
          '–',
          key: ValueKey('desktop-dsp-row-$a'),
          valueWidget: dsp.isEmpty
              ? null
              : Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final label in dsp)
                      Container(
                        key: ValueKey('desktop-dsp-$a-$label'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(color: Palette.line),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.check,
                              size: 14,
                              color: Palette.green,
                            ),
                            const SizedBox(width: 5),
                            Text(label, style: dts(11)),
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

Widget _desktopInputStatus(Adi2Controller c) => IntrinsicHeight(
  child: Row(
    key: const ValueKey('desktop-status-inputs'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final row in desktopInputStates(c)) ...[
        if (row.id != 'usb') const SizedBox(width: 10),
        Expanded(
          child: DesktopCard(
            key: ValueKey(
              row.id == 'usb'
                  ? 'desktop-status-usb-input'
                  : 'desktop-status-input-${row.id}',
            ),
            title: tr(row.source),
            compact: true,
            trailing: row.selected
                ? Icon(
                    Icons.check,
                    size: 14,
                    color: Palette.amber,
                    semanticLabel: tr('Aktiv'),
                  )
                : null,
            child: Column(
              children: [
                DesktopInfoRow(
                  tr('Sample Rate'),
                  row.rate ?? '—',
                  color: row.selected ? Palette.amber : null,
                ),
                if (row.id == 'usb') ...[
                  // Das Gerät meldet für USB nur PCM/DSD, keine Bit-Tiefe.
                  DesktopInfoRow(
                    tr('Format'),
                    c.status == null
                        ? '—'
                        : c.status!.dsdUsb
                        ? 'DSD'
                        : 'PCM',
                  ),
                  if (!c.viaHost)
                    DesktopInfoRow(
                      tr('Verbindung'),
                      c.state == ConnState.connected
                          ? tr('Verbunden')
                          : tr('Nicht verbunden'),
                      color: c.state == ConnState.connected
                          ? Palette.green
                          : Palette.red,
                    ),
                ] else ...[
                  DesktopInfoRow(
                    tr('Lock'),
                    row.lock == null ? '—' : tr(row.lock!),
                  ),
                  if (row.bits case final bits?)
                    DesktopInfoRow(tr('Bit'), bits),
                ],
                if (row.recordPair case final pair?)
                  DesktopInfoRow(tr('USB-Aufnahmepaar'), usbRecordPair(pair)),
                if (row.id == 'analog' && c.value(Adi2Addr.input, 7) != null)
                  if (inputParams(c.variant!)
                          .where((d) => d.index == 7)
                          .firstOrNull
                      case final def?)
                    DesktopInfoRow(
                      tr('AD-Filter'),
                      def.format(c.value(Adi2Addr.input, 7)!),
                    ),
              ],
            ),
          ),
        ),
      ],
    ],
  ),
);
