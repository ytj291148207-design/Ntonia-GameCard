#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$ROOT/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/payload/Library/MobileSubstrate/DynamicLibraries"
cp -a "$ROOT/.theos/obj/ScreenshotTools.dylib" "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
cp -a "$ROOT/ScreenshotTools.plist" "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.plist"
mkdir -p "$WORK/payload/Library/PreferenceLoader/Preferences" "$WORK/payload/Library/PreferenceBundles"
cp "$ROOT/layout/Library/PreferenceLoader/Preferences/ScreenshotTools.plist" "$WORK/payload/Library/PreferenceLoader/Preferences/"
cp -a "$ROOT/.theos/obj/ScreenshotToolsSettings.bundle" "$WORK/payload/Library/PreferenceBundles/"
# Theos may synthesize an empty/minimal plist; install the explicit Preferences bundle manifest.
cp "$ROOT/Settings/Info.plist" "$WORK/payload/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/Info.plist"
mkdir -p "$WORK/payload/DEBIAN"
cp "$ROOT/control" "$WORK/payload/DEBIAN/control"
chmod 0755 "$WORK/payload/DEBIAN"
chmod 0644 "$WORK/payload/DEBIAN/control" "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.plist" "$WORK/payload/Library/PreferenceLoader/Preferences/ScreenshotTools.plist"
chmod 0755 "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version: (.*)$/Version: $1+roothide/m; s/^Depends:.*$/Depends: mobilesubstrate, preferenceloader, firmware (>= 15.0), firmware (<< 17.4)/m' "$WORK/payload/DEBIAN/control"
DYLIB="$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
PREFS="$WORK/payload/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings"
PREFS_INFO="$WORK/payload/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/Info.plist"
[ -f "$PREFS_INFO" ] || cp "$ROOT/Settings/Info.plist" "$PREFS_INFO"
LDID="${THEOS:-$HOME/theos}/bin/ldid"
for arch in arm64 arm64e; do
  deps="$(otool -arch "$arch" -L "$DYLIB" | rg -i 'substrate' | awk '{print $1}' || true)"
  while IFS= read -r dep; do
    [ -n "$dep" ] || continue
    install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/libsubstrate.dylib" -arch "$arch" "$DYLIB"
  done <<< "$deps"
done
for arch in arm64 arm64e; do
  unresolved="$(otool -arch "$arch" -L "$DYLIB" | tail -n +2 | rg -i 'substrate' | rg -vF '@loader_path/.jbroot/usr/lib/libsubstrate.dylib' || true)"
  [ -z "$unresolved" ] || { printf 'unresolved %s substrate dependency: %s\\n' "$arch" "$unresolved"; exit 1; }
done
for bin in "$DYLIB" "$PREFS"; do
  [ -f "$bin" ] || { echo "missing bundle executable $bin"; exit 1; }
  chmod 0755 "$bin"
  if [ "$bin" = "$PREFS" ]; then
    install_name_tool -id "/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings" "$bin" || true
  fi
  "$LDID" -S "$bin"
done
mkdir -p "$ROOT/dist"
dpkg-deb -Zxz --root-owner-group -b "$WORK/payload" "$ROOT/dist/ScreenshotTools_RootHide.deb"
dpkg-deb -f "$ROOT/dist/ScreenshotTools_RootHide.deb" Package Version Architecture Depends
