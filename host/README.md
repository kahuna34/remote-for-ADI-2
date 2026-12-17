# Remote for ADI-2 Host

Flutter-Hintergrundprogramm für Windows und macOS. Der Host verbindet ein gekoppeltes Smartphone im lokalen WLAN mit dem USB-MIDI-Port des ADI-2. Das Tray-Menü bietet Kopplung, Widerruf, Autostart und Beenden.

**Stufe 1 umgesetzt, auf Hardware ungeprüft.**

- [Entwurf und Einschränkungen](../docs/HOST_PLAN.de.md)
- [English](../docs/HOST_PLAN.md)
- [Prüfergebnisse](../reports/HOST_STEUERUNG_BERICHT.de.md)

Im Verzeichnis `host/` mit `flutter pub get --offline` vorbereiten und auf der Zielplattform über `flutter run -d windows` beziehungsweise `flutter run -d macos` starten. Zum Verteilen ist ein Release-Build samt Signierung/Installation erforderlich.

Der Host enthält unter macOS und Windows nun auch die Oberfläche „Remote for
ADI-2“. Ein manueller Start oder Linksklick auf das Tray-/Menüleistensymbol öffnet
sie; Schließen blendet sie aus. Rechtsklick zeigt das Host-Menü. `--autostart`
startet nur im Hintergrund. Analyzer und Player können als eigene Fenster laufen.
Native Fenster-, Einzelinstanz-, Audio- und Autostart-Prüfungen auf den
Zielplattformen stehen für diese Erweiterung noch aus.

Öffentliche Mac-/Windows-Pakete **aus dem Repository-Stamm** bauen:

```sh
dart tools/build_public_host.dart macos
# Auf Windows:
dart tools/build_public_host.dart windows
```

Das Werkzeug benötigt Flutter 3.47.9 und bereits aufgelöste Abhängigkeiten im
Pub-Cache (`flutter pub get` im Stamm und in `host/`). Es verwendet `FLUTTER_ROOT`
oder `flutter` im PATH und baut standardmäßig Release. Weitere Flutter-Buildoptionen
wie `--debug` sind möglich. Fertige Produkte stehen wie bisher unter
`host/build/macos` bzw. `host/build/windows`; diese generierten Verzeichnisse
werden durch den erfolgreichen öffentlichen Build ersetzt.

Dazu wird eine temporäre Quellkopie ohne EQ-Bibliotheksdaten und mit deaktivierter
Bibliotheksfunktion erzeugt. Das ist erforderlich, weil Flutter auch Assets der
App-Pfadabhängigkeit automatisch bündelt. Ein gewöhnlicher Entwicklungsbuild mit
`flutter build` kann deren lokale EQ-Daten enthalten und ist kein öffentliches
Host-Paket. Die ursprünglichen App-/Linux-Quellen, Versionsnummern sowie Programm-
und Downloadnamen bleiben erhalten. Der Windows-Workflow verwendet das Werkzeug.

Bericht: [Mac-/Windows-Oberfläche](../reports/HOST_OBERFLAECHE_MAC_WIN_BERICHT.de.md).


Der optionale **Browser-Zugang** ist standardmäßig aus. Der Schalter im Tray-Menü
oder Kopplungsdialog öffnet HTTPS und WSS auf Port 47322, ausschließlich auf
privaten IPv4-LAN-Adressen. Ausschalten schließt die Listener und alle
Browser-Sitzungen. App-Sitzungen bleiben bestehen.

Im Kopplungsdialog **Browser** wählen, QR-Code öffnen oder **Link kopieren**.
Beim ersten Öffnen die Warnung des Browsers für das selbstsignierte Zertifikat
bestätigen. Der Link enthält einen zufälligen, einmaligen Schlüssel im Fragment
(`#pair=…`), gültig für zwei Minuten. Nach dem Einlösen entfernt die Oberfläche
das Fragment und speichert ihre Kopplung im lokalen Browserspeicher dieses
HTTPS-Ursprungs. Jeder Browser-Tab belegt einen der vier externen Sitzungsplätze.
Browser-Clients erscheinen als „Browser“ und lassen sich wie App-Clients
widerrufen. Challenge/Antwort, HMAC, Sequenzprüfung und Lautstärkeschutz sind
identisch. Analyzer, Player und native Dateisicherungen sind in dieser ersten
Browser-Version ausgeblendet; lokale EQ-Presets werden im Browserspeicher
abgelegt und können als JSON importiert/heruntergeladen werden.

Die eigene zehn Jahre gültige RSA-Identität entsteht erst beim ersten
Einschalten, mit den dann vorhandenen LAN-Adressen und dem Hostnamen als SAN.
Sie bleibt in `Remote for ADI-2 Host/browser` unter Application Support (macOS),
LOCALAPPDATA (Windows) bzw. XDG_DATA_HOME/`~/.local/share` (Linux) erhalten.
Ordner/Schlüssel erhalten Benutzerrechte (Unix 0700/0600, Windows Benutzer-ACL).
macOS/Linux benötigen `openssl`; Windows verwendet PowerShell und den
Windows-Zertifikatanbieter. Es wird keine Vertrauenswurzel installiert.

Die öffentlichen Mac-/Windows-Builds, Linux-Paketskripte und
`tools/verify_build_host.sh` bauen die Web-Oberfläche mit und betten sie als
komprimiertes Asset ein. CanvasKit wird lokal mitgeliefert, ein CDN und ein
Service Worker werden nicht benötigt. Bei einem direkten Entwicklungsbuild
zuerst im Repository-Stamm ausführen:

```sh
dart tools/build_browser.dart
# Danach z. B. in host/: flutter build macos --release
```

Das Werkzeug gibt die unkomprimierte Web-Größe und die eingebettete Bundle-Größe
in Bytes aus. Ohne erzeugtes Bundle bleibt der Browser-Zugang geschlossen und
meldet beim Einschalten einen Fehler. `--check-only` prüft jetzt zusätzlich
`flutter build web`, ohne Installation, Commit oder Push.
