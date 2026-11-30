#!/usr/bin/env bash
set -euo pipefail
src="${1:?usage: roothide-repack.sh rootless.deb out.deb}"
dst="${2:?usage: roothide-repack.sh rootless.deb out.deb}"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
dpkg-deb -R "$src" "$root"
if [ -d "$root/var/jb" ]; then
  cp -a "$root/var/jb/." "$root/"
  rm -rf "$root/var"
fi
bundle="$root/Library/ControlCenter/Bundles/CCLightTimeModule.bundle"
test -x "$bundle/CCLightTimeModule"
# Single user-replaceable source asset: Resources/icon@3x.png (120x120 RGBA).
# Theos can stage resources under the bundle root or Resources/; if not, copy
# the tracked source file explicitly. Avoid a case-only source duplicate named
# Icon@3x.png, which disappears in the runner's default case-insensitive clone.
icon_source="$bundle/icon@3x.png"
if [ ! -s "$icon_source" ] && [ -s "$bundle/Resources/icon@3x.png" ]; then
  icon_source="$bundle/Resources/icon@3x.png"
fi
if [ ! -s "$icon_source" ]; then
  script_dir="$(cd "$(dirname "$0")" && pwd)"
  icon_source="$script_dir/Resources/icon@3x.png"
fi
test -s "$icon_source" || { echo "missing Resources/icon@3x.png in source or built bundle" >&2; exit 1; }
if [ "$icon_source" != "$bundle/icon@3x.png" ]; then cp -f "$icon_source" "$bundle/icon@3x.png"; fi
# Produce the Settings icon alias; keep only the lower-case icon@3x source
# because macOS build volumes are case-insensitive (Icon@3x conflicts with it).
cp -f "$bundle/icon@3x.png" "$bundle/SettingsIcon@3x.png"
for pair in 'Icon.png:40' 'Icon@2x.png:80' 'SettingsIcon@2x.png:80'; do
  name="${pair%%:*}"
  size="${pair##*:}"
  sips -z "$size" "$size" "$bundle/icon@3x.png" --out "$bundle/$name" >/dev/null
done
chmod -R a+rX,u+w "$root"
chmod 0755 "$bundle/CCLightTimeModule"
# RootHide dylib IDs must not retain the rootless /var/jb install name.
install_name_tool -id '@loader_path/.jbroot/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/CCLightTimeModule' "$bundle/CCLightTimeModule"
"${THEOS:-$HOME/theos}/bin/ldid" -S "$bundle/CCLightTimeModule"
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version:.*$/Version: 0.1.8+roothide/m' "$root/DEBIAN/control"
mkdir -p "$(dirname "$dst")"
dpkg-deb -Zlzma --root-owner-group -b "$root" "$dst" || dpkg-deb -Zgzip --root-owner-group -b "$root" "$dst"
printf '%s\n' '--- Package metadata ---'
dpkg-deb -f "$dst" Package Version Architecture Depends
printf '%s\n' '--- Module architectures ---'
lipo -info "$bundle/CCLightTimeModule"
lipo "$bundle/CCLightTimeModule" -verify_arch arm64 arm64e
otool -hv "$bundle/CCLightTimeModule"
otool -D "$bundle/CCLightTimeModule"
printf '%s\n' '--- arm64e chained-fixup check ---'
otool -arch arm64e -l "$bundle/CCLightTimeModule" | grep 'LC_DYLD_CHAINED_FIXUPS'
printf '%s\n' '--- Package entries ---'
dpkg-deb -c "$dst"
