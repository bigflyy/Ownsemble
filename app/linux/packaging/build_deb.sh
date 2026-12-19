#!/usr/bin/env bash
# Builds ownsemble_VERSION_ARCH.deb from the Linux release bundle (plan 23 C6).
#
# The bundle goes to /opt/ownsemble, with the command /usr/bin/ownsemble, a
# menu entry and an icon. Depends lists the system libraries the bundle's
# binaries link (read by dpkg-shlibdeps: GTK, WebKitGTK 4.1, libsecret,
# AppIndicator, ...) plus libmpv2, which media_kit opens at run time and so
# no binary names, and what the karaoke videos run (plan 23 C4f): ffmpeg, and
# fonts-noto-core for the bold Noto Sans of the lines. The package installs on the Ubuntu release it was built on
# and on newer ones.
#
# Usage: build_deb.sh [BUNDLE_DIR] [OUT_DIR]
#   BUNDLE_DIR  default app/build/linux/x64/release/bundle
#   OUT_DIR     default app/build/linux/x64/release
# Prints the path of the .deb it wrote.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
app="$(cd "$here/../.." && pwd)"
bundle="$(realpath "${1:-$app/build/linux/x64/release/bundle}")"
out="$(realpath "${2:-$app/build/linux/x64/release}")"

[ -x "$bundle/ownsemble" ] || { echo "no release bundle at $bundle" >&2; exit 1; }
for tool in dpkg-deb dpkg-shlibdeps; do
  command -v "$tool" > /dev/null || { echo "$tool is missing (apt install dpkg-dev)" >&2; exit 1; }
done

# 0.1.7+8 in pubspec.yaml -> 0.1.7: the release name, as on the other systems.
version="$(sed -n 's/^version: *\([0-9][0-9.]*\).*/\1/p' "$app/pubspec.yaml")"
[ -n "$version" ] || { echo "no version in pubspec.yaml" >&2; exit 1; }
arch="$(dpkg --print-architecture)"
package="ownsemble"
deb="$out/${package}_${version}_${arch}.deb"

mkdir -p "$out"
work="$(mktemp -d "$out/deb-work.XXXXXX")"
trap 'rm -rf "$work"' EXIT
root="$work/root"

# The bundle as it is: the binary finds lib/ and data/ beside its real path,
# also when started through the /usr/bin link.
mkdir -p "$root/opt" "$root/usr/bin"
cp -a "$bundle" "$root/opt/$package"
ln -s "/opt/$package/ownsemble" "$root/usr/bin/ownsemble"

# The ID matches the runner's APPLICATION_ID, so GNOME groups the window
# under this entry.
mkdir -p "$root/usr/share/applications" \
  "$root/usr/share/icons/hicolor/192x192/apps" \
  "$root/usr/share/doc/$package"
cat > "$root/usr/share/applications/dev.ownsemble.ownsemble.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=Ownsemble
Comment=Your music library and player
Exec=/opt/ownsemble/ownsemble
Icon=dev.ownsemble.ownsemble
Terminal=false
Categories=AudioVideo;Audio;Player;
StartupWMClass=dev.ownsemble.ownsemble
EOF
cp "$bundle/data/app_icon.png" \
  "$root/usr/share/icons/hicolor/192x192/apps/dev.ownsemble.ownsemble.png"
cp "$here/copyright" "$root/usr/share/doc/$package/copyright"
cp "$app/windows/licences/libsodium-LICENSE.txt" \
  "$root/usr/share/doc/$package/libsodium-LICENSE.txt"

# System libraries the binaries link. The bundle's own lib/ is searched
# first, so its libraries (Flutter, sodium, sqlite3, plugins) count as part
# of this package, not as dependencies.
mkdir -p "$work/debian"
printf 'Source: %s\n\nPackage: %s\nArchitecture: any\n' "$package" "$package" \
  > "$work/debian/control"
mapfile -t elfs < <(find "$root/opt/$package" -type f \
  \( -name ownsemble -o -name '*.so' -o -name '*.so.*' \) | sort)
# Its warnings (private libraries without versions, $ORIGIN in RPATH) are
# expected here; they are shown only when it fails.
if ! shlibs="$(cd "$work" && dpkg-shlibdeps -O -l"$root/opt/$package/lib" \
  "${elfs[@]}" 2> "$work/shlibdeps.log")"; then
  cat "$work/shlibdeps.log" >&2
  exit 1
fi
depends="$(printf '%s\n' "$shlibs" | sed -n 's/^shlibs:Depends=//p')"
[ -n "$depends" ] || { echo "dpkg-shlibdeps found no dependencies" >&2; exit 1; }
depends="$depends, libmpv2, ffmpeg, fonts-noto-core"

# Plain permissions whatever the builder's umask: no group-writable files.
find "$root" -type d -exec chmod 755 {} +
find "$root" -type f -exec chmod go-w {} +

size_kb="$(du -sk --exclude=DEBIAN "$root" | cut -f1)"
mkdir -p "$root/DEBIAN"
cat > "$root/DEBIAN/control" << EOF
Package: $package
Version: $version
Architecture: $arch
Maintainer: bigflyy <141838834+bigflyy@users.noreply.github.com>
Installed-Size: $size_kb
Depends: $depends
Recommends: gnome-keyring
Section: sound
Priority: optional
Homepage: https://github.com/bigflyy/Ownsemble
Description: Personal, local-first music library and player
 Ownsemble keeps your music library on your own computer and plays it,
 with VK as the first source. The VK login is kept in the desktop's
 keyring (Secret Service).
EOF

rm -f "$deb"
dpkg-deb --root-owner-group --build "$root" "$deb" > /dev/null
echo "$deb"
