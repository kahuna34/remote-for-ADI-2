# Remote for ADI-2 1.4.3

Version **1.4.3 (15)** · December 26, 2026

This release mainly improves Linux. The Android, iPhone, Mac and Windows versions have no visible changes.

## Improved

- Linux, ADI-2 DAC: with source USB, the analyzer releases the DAC while nothing is playing. Programs that address the DAC directly through ALSA get the sample rate they ask for; the analyzer then follows it.
- Linux: a single unanswered query to the audio system no longer interrupts the analyzer. The reason for an interruption is written to the host log.

## Known limitation

- Linux: if a player changes the sample rate between two tracks with almost no pause (less than about 0.2 s), or if source SPDIF is selected, the running analyzer can still hold the previous rate.

## Downloads

- [Remote-for-ADI-2-Android-1.4.3.apk](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-Android-1.4.3.apk)
- [Remote-for-ADI-2-Host-macOS-1.4.3.zip](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-Host-macOS-1.4.3.zip)
- [Remote-for-ADI-2-Host-Windows-Setup-1.4.3.exe](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-Host-Windows-Setup-1.4.3.exe)
- [Remote-for-ADI-2-Linux-1.4.3.AppImage](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-Linux-1.4.3.AppImage)
- [Remote-for-ADI-2-Linux-1.4.3.deb](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-Linux-1.4.3.deb)
- [Remote-for-ADI-2-iPhone-1.4.3.ipa](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-iPhone-1.4.3.ipa)
- [Remote-for-ADI-2-iPhone-Xcode-1.4.3.zip](https://github.com/kahuna34/remote-for-ADI-2/releases/download/v1.4.3/Remote-for-ADI-2-iPhone-Xcode-1.4.3.zip)
