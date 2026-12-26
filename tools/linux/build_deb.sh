#!/usr/bin/env bash
# Baut Remote-for-ADI-2-Linux-<Version>.deb (Mint 22 / Ubuntu 24.04, amd64).
# Installiert nach /opt/remote-for-adi2, Befehl remote-for-adi2, Startmenü-Eintrag.
# SKIP_BUILD=1 verwendet ein vorhandenes Flutter-Bundle (z. B. nach build_appimage.sh).
set -euo pipefail

if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
  echo 'Build on Linux x86_64 (Linux Mint 22 / Ubuntu 24.04).' >&2
  exit 1
fi
command -v dpkg-deb >/dev/null || { echo 'dpkg-deb not found.' >&2; exit 1; }

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
project="$repo/host"
binary=adi2_host
package=remote-for-adi2
id=de.markus.adi2_remote_host
icon="$repo/assets/images/app_icon.png"
flutter_bin=${FLUTTER:-flutter}
version=$(sed -nE 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' "$repo/pubspec.yaml")
build_number=$(sed -nE 's/^version:.*\+([0-9]+).*/\1/p' "$repo/pubspec.yaml")
[[ -n $version && -n $build_number ]] || { echo 'Version missing in pubspec.yaml.' >&2; exit 1; }

bundle="$project/build/linux/x64/release/bundle"
if [[ ${SKIP_BUILD:-0} != 1 ]]; then
  command -v "$flutter_bin" >/dev/null || { echo 'Flutter not found (set FLUTTER).' >&2; exit 1; }
  dart_bin="$(dirname -- "$(command -v "$flutter_bin")")/dart"
  (cd -- "$repo" && "$dart_bin" tools/build_browser.dart --flutter "$flutter_bin")
  (cd -- "$project" && "$flutter_bin" pub get &&
    "$flutter_bin" build linux --release --target-platform linux-x64 \
      --build-name="$version" --build-number="$build_number")
fi
[[ -x "$bundle/$binary" ]] || { echo "Bundle missing: $bundle/$binary" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/adi2-deb.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
mkdir -p "$root/DEBIAN" "$root/opt/$package" "$root/usr/bin" \
  "$root/usr/share/applications" "$root/usr/share/pixmaps" \
  "$repo/dist"
cp -a "$bundle/." "$root/opt/$package/"
ln -s "/opt/$package/$binary" "$root/usr/bin/$package"
cp -- "$icon" "$root/usr/share/pixmaps/$id.png"
cat > "$root/usr/share/applications/$id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Remote for ADI-2
Comment=Control the ADI-2 over USB MIDI
Comment[de]=ADI-2 per USB-MIDI steuern
Exec=/usr/bin/$package
Icon=$id
Terminal=false
Categories=AudioVideo;Audio;
StartupWMClass=$id
EOF
find "$root/opt" "$root/usr" -type d -exec chmod 755 {} +
find "$root/usr/share" -type f -exec chmod 644 {} +
size=$(du -sk --exclude=DEBIAN "$root" | cut -f1)
cat > "$root/DEBIAN/control" <<EOF
Package: $package
Version: $version
Architecture: amd64
Maintainer: kahuna34 <307049302+kahuna34@users.noreply.github.com>
Installed-Size: $size
Depends: libgtk-3-0t64 | libgtk-3-0, libasound2t64 | libasound2, libegl1, libgles2, libgl1, pulseaudio-utils, libayatana-appindicator3-1
Recommends: avahi-daemon, xdg-desktop-portal-gtk
Section: sound
Priority: optional
Homepage: https://github.com/kahuna34/remote-for-ADI-2
Description: Remote for ADI-2 – control the ADI-2 over USB MIDI
 Desktop interface and host for ADI-2 DAC, ADI-2 Pro and ADI-2/4 Pro.
 Smartphones, tablets and other computers can control the connected
 ADI-2 over Wi-Fi.
EOF
out="$repo/dist/Remote-for-ADI-2-Linux-$version.deb"
dpkg-deb --build --root-owner-group -Zxz "$root" "$out" >/dev/null
echo "Created: $out"
