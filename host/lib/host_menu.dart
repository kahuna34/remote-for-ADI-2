// Die bestehende Desktop-API wird auch für die testbare Menübeschreibung genutzt.
// ignore_for_file: deprecated_member_use
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:tray_manager/legacy.dart';

/// Erstellt nur die Menübeschreibung; ruft keine Plattformfunktionen auf.
List<MenuItem> buildHostMenu({
  List<String> clientNames = const [],
  bool linux = false,
  bool browserEnabled = false,
  bool hasInterface = false,
  bool surfaceOpen = false,
  String? rmeDevice,
  List<DesktopHostDevice> midiDevices = const [],
  String? selectedMidiDevice,
  bool switchingDevice = false,
  bool deviceWindows = false,
  bool rememberStartupDevice = false,
  String status = 'Bereit',
  String? error,
  int? port,
  required String version,
  required bool windows,
  required bool autostart,
  required bool updatesEnabled,
  String? availableVersion,
}) {
  final notices = <String>{
    if (error != null && error.isNotEmpty) error,
    if (status.isNotEmpty &&
        status != 'Bereit' &&
        status != 'Clients verbunden')
      tr(status),
    if (port != null && port != 0 && port != hostDefaultPort)
      trf('Port {standard} belegt; Host verwendet Port {port}', {
        'standard': hostDefaultPort,
        'port': port,
      }),
  };
  return [
    if (linux || hasInterface) ...[
      MenuItem(
        key: 'surface',
        label: tr(surfaceOpen ? 'Oberfläche schließen' : 'Oberfläche öffnen'),
      ),
      MenuItem.separator(),
    ],
    // Normale Einträge ohne Schlüssel/Aktion bleiben gut lesbar.
    MenuItem(
      label: trf('Client: {name}', {
        'name': clientNames.isEmpty ? '–' : clientNames.join(', '),
      }),
    ),
    MenuItem(label: trf('RME device: {name}', {'name': rmeDevice ?? '–'})),
    if (midiDevices.length > 1)
      MenuItem.submenu(
        label: tr(deviceWindows ? 'Gerätefenster öffnen' : 'Gerät auswählen'),
        submenu: Menu(
          items: [
            for (final device in midiDevices)
              if (deviceWindows)
                MenuItem(key: 'midi:${device.id}', label: device.label)
              else
                MenuItem.checkbox(
                  key: 'midi:${device.id}',
                  label: device.label,
                  checked: device.id == selectedMidiDevice,
                  disabled: switchingDevice,
                ),
          ],
        ),
      ),
    if (notices.isNotEmpty) MenuItem(label: notices.join(' · ')),
    MenuItem.separator(),
    MenuItem(key: 'pair', label: tr('Client koppeln…')),
    MenuItem(key: 'devices', label: tr('Gekoppelte Geräte…')),
    MenuItem.checkbox(
      key: 'browser',
      label: tr('Browser-Zugang'),
      checked: browserEnabled,
    ),
    MenuItem.checkbox(
      key: 'autostart',
      label: windows ? tr('Mit Windows starten') : tr('Bei Anmeldung starten'),
      checked: autostart,
    ),
    if (hasInterface)
      MenuItem.checkbox(
        key: 'remember-startup-device',
        label: tr('Gerätewahl beim Start merken'),
        checked: rememberStartupDevice,
      ),
    MenuItem.checkbox(
      key: 'updates',
      label: tr('Nach Updates suchen'),
      checked: updatesEnabled,
    ),
    MenuItem.separator(),
    if (availableVersion != null)
      MenuItem(
        key: 'download-update',
        label: trf('Update {version} laden…', {'version': availableVersion}),
      ),
    MenuItem(label: trf('Info: Version {version}', {'version': version})),
    MenuItem(key: 'quit', label: tr('Beenden')),
  ];
}

String hostStatusText(String status, int clientCount) =>
    status == 'Clients verbunden'
    ? clientCount == 1
          ? tr('1 Client verbunden')
          : trf('{n} Clients verbunden', {'n': clientCount})
    : tr(status);
