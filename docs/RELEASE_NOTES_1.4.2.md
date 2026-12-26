# Remote for ADI-2 1.4.2

Version **1.4.2 (14)** · December 26, 2026

## New

- Desktop: **Toggle** button next to the **Outputs** heading when Toggle is configured on the device.
- Desktop: **Demo Mode** at the bottom left; demo devices appear in the device list and can be exited or removed.
- Linux: **Quit host** at the bottom left. Closing the window only hides the host.
- Starting the host while it is already running brings its window to the front.
- ADI-2 DAC: measure the SPDIF input in the analyzer with **USB (Rec coax)** / **USB (Rec opt.)**. A notice shows when the SPDIF and USB sample rates differ.
- Analyzer and level meters show when the output source is not USB.
- Linux: **USB sample rate** and **Match SPDIF sample rate** in the gear menu. On the ADI-2 DAC only the DAC's rate changes; the PC sample rate stays. Every change asks first, and other programs always take priority.

## Improved

- Mouse wheel on faders: one notch is one step, faster turning accelerates; volume increases per movement are limited.
- EQ undo/redo also works in an unedited value field; Escape releases the field.
- Link Volume is shared through the host between desktop, browser and apps.
- Analyzer and level meters follow the selected device and restart when devices change.
- Faster, more stable device detection; the host interface reconnects after an audio device change.
- The window opens no taller than needed.
- Windows: the analyzer continues by itself after short audio interruptions and USB sample rate changes.
- Balance shows L/R.
- Linux: more robust analyzer capture, clean exit, sharper 1-pixel lines; the .deb package installs the required graphics libraries.

## Fixes

- Sample rates from 88.2 kHz up were displayed incorrectly (for example 96 kHz as "128k").
- ADI-2 DAC: Phones with its own source; the selected source is highlighted.
- Linux: player display stayed empty with some browsers.

## Downloads

- [Remote-for-ADI-2-Android-1.4.2.apk](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-Android-1.4.2.apk)
- [Remote-for-ADI-2-Host-macOS-1.4.2.zip](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-Host-macOS-1.4.2.zip)
- [Remote-for-ADI-2-Host-Windows-Setup-1.4.2.exe](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-Host-Windows-Setup-1.4.2.exe)
- [Remote-for-ADI-2-Linux-1.4.2.AppImage](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-Linux-1.4.2.AppImage)
- [Remote-for-ADI-2-Linux-1.4.2.deb](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-Linux-1.4.2.deb)
- [Remote-for-ADI-2-iPhone-1.4.2.ipa](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-iPhone-1.4.2.ipa)
- [Remote-for-ADI-2-iPhone-Xcode-1.4.2.zip](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.2/Remote-for-ADI-2-iPhone-Xcode-1.4.2.zip)
