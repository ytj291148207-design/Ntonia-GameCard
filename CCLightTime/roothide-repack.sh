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
/usr/libexec/PlistBuddy -c 'Print :NSPrincipalClass' "$bundle/Info.plist" | grep -Fx 'STTimeoutModule'
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 3' "$bundle/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 0.1.10' "$bundle/Info.plist"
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
rm -rf "$bundle/Resources"
# Control Center gallery (Settings -> Control Center) aliases: 80x80 (@2x slot)
# and 40x40 (@1x), both downscaled from the single 120x120 icon@3x.png.
# Keep only the lower-case icon@3x.png: macOS build volumes are case-insensitive,
# so an Icon@3x.png alias would overwrite it.
for pair in 'Icon.png:40' 'Icon@2x.png:80' 'SettingsIcon.png:40' 'SettingsIcon@2x.png:80'; do
  name="${pair%%:*}"
  size="${pair##*:}"
  sips -z "$size" "$size" "$bundle/icon@3x.png" --out "$bundle/$name" >/dev/null
done
chmod -R a+rX,u+w "$root"
chmod 0755 "$bundle/CCLightTimeModule"
# RootHide dylib IDs must not retain the rootless /var/jb install name.
install_name_tool -id '@loader_path/.jbroot/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/CCLightTimeModule' "$bundle/CCLightTimeModule"
LDID="${THEOS:-$HOME/theos}/bin/ldid"
if [ ! -x "$LDID" ]; then LDID="$(command -v ldid)"; fi
test -n "$LDID" || { echo "ldid not found" >&2; exit 1; }
"$LDID" -S "$bundle/CCLightTimeModule"
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version:.*$/Version: 0.1.10+roothide.1/m' "$root/DEBIAN/control"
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
