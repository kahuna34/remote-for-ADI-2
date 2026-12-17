# Remote for ADI-2 1.4.0

Version **1.4.0 (12)** · December 17, 2026

## New

- Control several ADI-2 devices on one host, with a device chooser, remembered selection and a window per device. Switch devices from the header or open them through the menu bar or tray; app and browser choose a device after pairing.
- Browser access through **Pair client… → Browser**, with short IP and adi2-host.local addresses, a 6-digit pairing code and a QR code. HTTP on the local network is unencrypted; HTTPS is optional under **Advanced**. Use the IP if an Android browser cannot resolve .local.
- Automatic desktop layout from 1000 px browser width and mobile layout below, with **Automatic / Desktop / Phone** selection.
- Debian package for Linux Mint / Ubuntu, installed with apt and started from the menu.

## Improved

- Analyzer sources show USB pairs and their assignments, for example **5/6 · Phones 3/4 post**.
- On Pro models, Phones 1/2 follows Line Out for source, loopback and DA filter. ADAT 3/4 is offered only for Phones 3/4 on supported models.
- ADI-2 DAC: the DA filter is set per output and is never greyed out.
- The host appears in the Dock or taskbar while a window is open.
- The standard Mac host runs on Intel Macs without flickering; a separate Intel download is no longer needed.

## Fixes

- Correct analyzer and level capture when several ADI-2 devices are connected.
- More stable browser connections.
- Reliable reconnection after switching a device off and on.
- Improved device discovery.
- mDNS advertisements stay on the local network.

## Downloads

- [Remote-for-ADI-2-Android-1.4.0.apk](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-Android-1.4.0.apk)
- [Remote-for-ADI-2-Host-macOS-1.4.0.zip](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-Host-macOS-1.4.0.zip)
- [Remote-for-ADI-2-Host-Windows-Setup-1.4.0.exe](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-Host-Windows-Setup-1.4.0.exe)
- [Remote-for-ADI-2-Linux-1.4.0.AppImage](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-Linux-1.4.0.AppImage)
- [Remote-for-ADI-2-Linux-1.4.0.deb](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-Linux-1.4.0.deb)
- [Remote-for-ADI-2-iPhone-1.4.0.ipa](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-iPhone-1.4.0.ipa)
- [Remote-for-ADI-2-iPhone-Xcode-1.4.0.zip](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.0/Remote-for-ADI-2-iPhone-Xcode-1.4.0.zip)
