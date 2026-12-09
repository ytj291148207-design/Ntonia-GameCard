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
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 21' "$bundle/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 0.1.28' "$bundle/Info.plist"
# Copy explicit-density glyph and Settings assets; the square source image stays source-only.
# This avoids case-insensitive Icon@3x/icon@3x alias collisions.
script_dir="$(cd "$(dirname "$0")" && pwd)"
for icon in CCModuleGlyph.png CCModuleGlyph@2x.png CCModuleGlyph@3x.png Icon.png Icon@2x.png SettingsIcon.png SettingsIcon@2x.png SettingsIcon@3x.png; do
  test -s "$script_dir/Resources/$icon" || { echo "missing Resources/$icon" >&2; exit 1; }
  cp -f "$script_dir/Resources/$icon" "$bundle/$icon"
done
# Do not stage the square master art at bundle root as an icon rendition.
rm -f "$bundle/icon@3x.png"
rm -rf "$bundle/Resources"
prefs="$root/Library/MobileSubstrate/DynamicLibraries/CCLightTimePrefs.dylib"
test -f "$prefs"
test -f "$root/Library/MobileSubstrate/DynamicLibraries/CCLightTimePrefs.plist"
chmod -R a+rX,u+w "$root"
chmod 0755 "$bundle/CCLightTimeModule"
chmod 0755 "$prefs"
# RootHide dylib IDs must not retain the rootless /var/jb install name.
install_name_tool -id '@loader_path/.jbroot/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/CCLightTimeModule' "$bundle/CCLightTimeModule"
install_name_tool -id '@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/CCLightTimePrefs.dylib' "$prefs"
LDID="${THEOS:-$HOME/theos}/bin/ldid"
if [ ! -x "$LDID" ]; then LDID="$(command -v ldid)"; fi
test -n "$LDID" || { echo "ldid not found" >&2; exit 1; }
"$LDID" -S "$bundle/CCLightTimeModule"
"$LDID" -S "$prefs"
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version:.*$/Version: 0.1.28+roothide.1/m' "$root/DEBIAN/control"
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
printf '%s\n' '--- Preferences dylib ---'
lipo -info "$prefs"
lipo "$prefs" -verify_arch arm64 arm64e
otool -D "$prefs"
otool -arch arm64e -l "$prefs" | grep 'LC_DYLD_CHAINED_FIXUPS'
printf '%s\n' '--- Package entries ---'
dpkg-deb -c "$dst"
