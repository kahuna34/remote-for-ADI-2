# Host auf dem Mac installieren

**Version: 1.4.0 (12)**

[English](../host-mac.md) · [Zurück zu den Downloads](../../README.de.md#download)

**Datei:** `Remote-for-ADI-2-Host-macOS-1.4.0.zip` aus dem [Downloadbereich](../../README.de.md#download).
**Voraussetzung:** Mac, an dem der ADI-2 per USB hängt; für WLAN-Steuerung beide Geräte im selben Netzwerk.

Remote for ADI-2 Host bietet eine eigene Oberfläche zur Bedienung des ADI-2 am Computer und ermöglicht die Steuerung per WLAN vom Smartphone, Tablet oder einem anderen Computer. Für die direkte USB-Verbindung zum Smartphone genügt die App.

## 1. Installieren

1. Die Datei entpacken und **Remote for ADI-2 Host** in **Programme** ziehen.
2. Starten. Das Programm ist nicht von Apple signiert, deshalb blockiert macOS den ersten Start: **Systemeinstellungen → Datenschutz & Sicherheit** öffnen und **Trotzdem öffnen** wählen.
3. Das Symbol erscheint in der Menüleiste.

## Oberfläche

Beim normalen Start öffnet sich die Oberfläche. Die Kopfzeile bietet **Desktop**, **Nur Gerät** und **Kompakt** sowie eigene Analyzer- und Player-Fenster. Details: [Benutzerhandbuch](../../BENUTZERHANDBUCH.md#desktop-ansichten-und-fenster).

Das Schließen des Fensters lässt den Host im Hintergrund weiterlaufen. Ein Linksklick auf das Symbol öffnet die Oberfläche, ein Rechtsklick das Menü. Ein erneuter Programmstart holt die laufende Oberfläche nach vorn. Autostart über das Symbolmenü startet nur im Hintergrund. **Beenden** im Menü beendet den Host.

Beim ersten Analyzer-Start den Mikrofon-Zugriff für **Remote for ADI-2 Host** erlauben. Er wird für die USB-Aufnahme des ADI-2 benötigt. Bei Ablehnung unter **Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon** erlauben und im Analyzer **Erneut versuchen** wählen.

## 2. Smartphone oder Tablet koppeln

1. Im Host-Menü **Client koppeln…** wählen.
2. In der App **Über Host verbinden** wählen und den QR-Code scannen oder den Code eingeben.
3. Bis zu vier Smartphones oder Tablets können gleichzeitig verbunden sein; jedes einmal koppeln.

Details: [Benutzerhandbuch](../../BENUTZERHANDBUCH.md#steuerung-über-einen-computer-host).

## Mehrere ADI-2 an einem Host

Mehrere ADI-2 können gleichzeitig an einem Host angeschlossen sein. Das Startfenster **Gerät wählen** bietet **Auswahl merken**. Jedes Gerät kann ein eigenes Fenster haben. Im Geräte-Klappmenü der Kopfzeile wechseln Sie das Gerät oder wählen **In neuem Fenster öffnen…**; die Geräte sind auch über Menüleiste oder Tray-Menü erreichbar. App und Browser lassen nach dem Koppeln das zu steuernde Gerät wählen.

Bei offenem Fenster erscheint der Host auch im Dock oder in der Taskleiste. Nach dem Schließen läuft er über Menüleiste oder Tray weiter.

## Browser-Zugang

Am Host **Client koppeln… → Browser** wählen. Das Fenster zeigt kurze Adressen mit der IP-Adresse des Hosts und **adi2-host.local**, einen 6-stelligen Code und einen QR-Code. Die Adresse im Browser öffnen oder den QR-Code scannen, dann den Code eingeben und nach dem Koppeln den ADI-2 wählen.

Ab **1000 px Breite** erscheint die Desktop-Oberfläche, darunter die Handy-Oberfläche. Mit **Automatisch / Desktop / Handy** lässt sich die Darstellung umstellen. Die Verbindung läuft per **HTTP (unverschlüsselt) im lokalen Netz**; optionales **HTTPS** steht unter **Erweitert** bereit. Ein vertrauenswürdiges lokales Netz verwenden. Einige Android-Browser lösen **.local**-Namen nicht auf; dann die angezeigte IP-Adresse verwenden.

## Überarbeitete Regler

Analyzer-Quellen zeigen das USB-Paar mit seiner Belegung, etwa **5/6 · Phones 3/4 post**. Bei Pro-Modellen folgt **Phones 1/2** dem **Line Out** bei Quelle, Loopback und DA-Filter. **ADAT 3/4** steht bei unterstützten Modellen nur für **Phones 3/4** bereit. Der Reiter **Eingang** fasst die unterstützten Phono-Regler im Bereich **RIAA** zusammen; der Bereich **Limit** am Lautstärkefader öffnet den Lautstärkeschutz.

## Anderen Computer steuern

Auf dem anderen Rechner Remote for ADI-2 Host (Mac/Windows) oder Remote for ADI-2 (Linux) starten, den ADI-2 per USB anschließen und **MIDI Control → ON** einschalten. Beide Rechner müssen im selben Netzwerk sein.

Dort **Client koppeln…** im Symbolmenü öffnen. Auf dem steuernden Rechner über **HOST** bzw. **CLIENT** die Seite **Über Host verbinden** öffnen, den anderen Rechner wählen und dessen Code eingeben. **HOST** ist grün für diesen Rechner; **CLIENT** ist blau bei Verbindung mit einem anderen Host. Die aktive Verbindung ist markiert. **Dieser Rechner** wechselt zurück zum eigenen ADI-2.

## Intel-Mac

Seit Version 1.4.0 läuft der normale Mac-Host auch auf Intel-Macs ohne Flackern.

## Updates

Der Host meldet neue Versionen (abschaltbar). Die neue Version genauso installieren und die alte App in Programme ersetzen. Kopplungen und Einstellungen bleiben erhalten.

## Mit iPhone

AltServer von AltStore kann auf demselben Mac neben dem Host laufen, siehe [iPhone mit AltStore](iphone-altstore.md).
