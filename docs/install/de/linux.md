# Remote for ADI-2 unter Linux installieren

**Version: 1.4.0 (12)**

[English](../linux.md) · [Zurück zu den Downloads](../../README.de.md#download)

**Dateien:** `Remote-for-ADI-2-Linux-1.4.0.AppImage` oder `Remote-for-ADI-2-Linux-1.4.0.deb` aus dem [Downloadbereich](../../README.de.md#download).
**Voraussetzung:** Linux-PC (x86_64), z. B. Linux Mint 22 / Ubuntu 24.04, und ein per USB angeschlossener ADI-2. Für WLAN-Steuerung müssen beide Geräte im selben Netzwerk sein.

Remote for ADI-2 vereint Desktop-Oberfläche und Host in einem Programm.

## Debian-Paket (.deb)

Das Debian-Paket herunterladen und im Downloadordner installieren:

```sh
sudo apt install ./Remote-for-ADI-2-Linux-1.4.0.deb
```

Danach **Remote for ADI-2** über das Menü starten. Alternativ das AppImage wie unten beschrieben verwenden.

## 1. Herunterladen und starten

1. Das AppImage herunterladen und in einem dauerhaften Ordner ablegen, auch für Autostart.
2. Unter **Dateieigenschaften → Zugriffsrechte** das Ausführen als Programm erlauben. Alternativ im Downloadordner ein Terminal öffnen und ausführen:

   ```sh
   chmod +x Remote-for-ADI-2-Linux-1.4.0.AppImage
   ```

3. Das AppImage per Doppelklick starten. Die Oberfläche öffnet sich und ein Symbol erscheint im Tray.

Unter Mint/Ubuntu folgende Laufzeitpakete installieren, falls sie fehlen:

```sh
sudo apt update
sudo apt install pulseaudio-utils libayatana-appindicator3-1 avahi-daemon
```

- **pulseaudio-utils** stellt `pactl`, `parec` und `pacat` für die Analyzer-Aufnahme bereit. Benötigt wird ein funktionierendes PipeWire mit PulseAudio-Kompatibilität oder PulseAudio. `pw-record` aus **pipewire-bin** ist eine alternative Aufnahmequelle; `pactl` bleibt erforderlich.
- **libayatana-appindicator3-1** stellt AppIndicator-Unterstützung für das Tray-Symbol bereit. Die Desktop-Umgebung muss StatusNotifier-/AppIndicator-Symbole unterstützen.
- **avahi-daemon** ermöglicht die Host-Suche im lokalen Netzwerk. Mint/Ubuntu bringt ihn normalerweise mit.
- Meldet das AppImage fehlende FUSE-Unterstützung, unter Mint 22 / Ubuntu 24.04 **libfuse2t64** installieren (`sudo apt install libfuse2t64`). Auf älteren Ubuntu-Versionen heißt das Paket **libfuse2**.

GTK 3, ALSA und eine Desktop-D-Bus-Sitzung müssen verfügbar sein; Mint/Ubuntu bringt sie normalerweise mit. Dateidialoge verwenden **xdg-desktop-portal** und **xdg-desktop-portal-gtk**, die ebenfalls normalerweise vorhanden sind.

## 2. ADI-2 verbinden

1. Den ADI-2 mit einem datenfähigen USB-Kabel anschließen.
2. Am ADI-2 **MIDI Control → ON** einschalten:
   - DAC: **SETUP → Options → Remap Keys / Diag → MIDI Control**
   - ADI-2 Pro / ADI-2/4 Pro: **SETUP → Options → Device Mode / DSD → MIDI Control**
3. Das erkannte Modell in der Oberfläche prüfen. Zum Analyzer-Vergleich mit dem Gerätedisplay Loopback **post FX** auf USB **1/2** wählen. Die Linux-Aufnahme benötigt keine Pegelkalibrierung.

## 3. Oberfläche und Autostart

Die Kopfzeile bietet Desktop, „Nur Gerät“ und Kompakt sowie eigene Analyzer- und Player-Fenster. Die Player-Steuerung benötigt einen **MPRIS**-Player, etwa VLC.

Das Schließen des Fensters lässt das Programm im Tray weiterlaufen. Per Rechtsklick auf das Symbol und **Oberfläche öffnen** zurückkehren. Auch ein erneuter Start des AppImage öffnet die laufende Oberfläche. **Bei Anmeldung starten** im Tray-Menü schaltet Autostart im Hintergrund ohne Fenster ein. **Beenden** beendet das Programm.

## 4. Smartphone koppeln oder anderen Computer steuern

Im Tray-Menü **Client koppeln…** wählen. Am Smartphone **Über Host verbinden** öffnen und den QR-Code scannen oder den Code eingeben. Jedes Gerät einzeln koppeln; bis zu vier Smartphones oder Tablets können gleichzeitig verbunden sein.

Um den ADI-2 an einem anderen Computer zu steuern, dort **Client koppeln…** öffnen. In der Linux-Oberfläche auf **HOST** bzw. **CLIENT** klicken, **Über Host verbinden** öffnen, den anderen Rechner wählen und dessen Code eingeben. **HOST** ist grün für diesen Rechner, **CLIENT** blau für einen anderen Host; die aktive Verbindung ist markiert. **Dieser Rechner** kehrt zum lokalen Host zurück.

Details: [Benutzerhandbuch](../../BENUTZERHANDBUCH.md#linux).

## Mehrere ADI-2 an einem Host

Mehrere ADI-2 können gleichzeitig an einem Host angeschlossen sein. Das Startfenster **Gerät wählen** bietet **Auswahl merken**. Jedes Gerät kann ein eigenes Fenster haben. Im Geräte-Klappmenü der Kopfzeile wechseln Sie das Gerät oder wählen **In neuem Fenster öffnen…**; die Geräte sind auch über Menüleiste oder Tray-Menü erreichbar. App und Browser lassen nach dem Koppeln das zu steuernde Gerät wählen.

Bei offenem Fenster erscheint der Host auch im Dock oder in der Taskleiste. Nach dem Schließen läuft er über Menüleiste oder Tray weiter.

## Browser-Zugang

Am Host **Client koppeln… → Browser** wählen. Das Fenster zeigt kurze Adressen mit der IP-Adresse des Hosts und **adi2-host.local**, einen 6-stelligen Code und einen QR-Code. Die Adresse im Browser öffnen oder den QR-Code scannen, dann den Code eingeben und nach dem Koppeln den ADI-2 wählen.

Ab **1000 px Breite** erscheint die Desktop-Oberfläche, darunter die Handy-Oberfläche. Mit **Automatisch / Desktop / Handy** lässt sich die Darstellung umstellen. Die Verbindung läuft per **HTTP (unverschlüsselt) im lokalen Netz**; optionales **HTTPS** steht unter **Erweitert** bereit. Ein vertrauenswürdiges lokales Netz verwenden. Einige Android-Browser lösen **.local**-Namen nicht auf; dann die angezeigte IP-Adresse verwenden.

## Überarbeitete Regler

Analyzer-Quellen zeigen das USB-Paar mit seiner Belegung, etwa **5/6 · Phones 3/4 post**. Bei Pro-Modellen folgt **Phones 1/2** dem **Line Out** bei Quelle, Loopback und DA-Filter. **ADAT 3/4** steht bei unterstützten Modellen nur für **Phones 3/4** bereit. Der Reiter **Eingang** fasst die unterstützten Phono-Regler im Bereich **RIAA** zusammen; der Bereich **Limit** am Lautstärkefader öffnet den Lautstärkeschutz.

## Updates

Das Programm meldet neue Versionen (abschaltbar). Über das Tray-Menü beenden und das AppImage durch die neue Version ersetzen. Einstellungen und Kopplungen bleiben erhalten. Die neue Datei einmal starten, damit ein eingeschalteter Autostart ihren aktuellen Speicherort verwendet.

Beim Debian-Paket die neue .deb-Datei mit demselben `sudo apt install ./…`-Befehl installieren; Einstellungen und Kopplungen bleiben erhalten.
