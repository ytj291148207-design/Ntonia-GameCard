#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# Stage the standard RootHide rootless payload, then move /var/jb to the package root.
mkdir -p "$WORK/rootless/var/jb/Library/MobileSubstrate/DynamicLibraries" "$WORK/rootless/var/jb/Library/PreferenceLoader/Preferences" "$WORK/rootless/var/jb/Library/PreferenceBundles" "$WORK/rootless/DEBIAN"
cp -a "$ROOT/.theos/obj/ScreenshotTools.dylib" "$WORK/rootless/var/jb/Library/MobileSubstrate/DynamicLibraries/"
cp "$ROOT/ScreenshotTools.plist" "$WORK/rootless/var/jb/Library/MobileSubstrate/DynamicLibraries/"
cp "$ROOT/layout/Library/PreferenceLoader/Preferences/ScreenshotTools.plist" "$WORK/rootless/var/jb/Library/PreferenceLoader/Preferences/"
cp -a "$ROOT/.theos/obj/ScreenshotToolsSettings.bundle" "$WORK/rootless/var/jb/Library/PreferenceBundles/"
cp "$ROOT/Settings/Info.plist" "$WORK/rootless/var/jb/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/Info.plist"
cp "$ROOT/control" "$WORK/rootless/DEBIAN/control"
dpkg-deb -Zxz --root-owner-group -b "$WORK/rootless" "$WORK/rootless.deb"
dpkg-deb -R "$WORK/rootless.deb" "$WORK/payload"
cp -a "$WORK/payload/var/jb/." "$WORK/payload/"
rm -rf "$WORK/payload/var"

chmod 0755 "$WORK/payload/DEBIAN"
# RootHide layout and package architecture are prepared below. SpringBoard filter loading has not been device-validated.
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version: (.*)$/Version: $1+roothide/m; s/^Description: (.*)$/Description: $1 (SpringBoard overlay filter unverified)/m; s/^Depends:.*$/Depends: mobilesubstrate, preferenceloader, firmware (>= 15.0), firmware (<< 17.4)/m' "$WORK/payload/DEBIAN/control"
DYLIB="$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
PREFS="$WORK/payload/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings"
LDID="${THEOS:-$HOME/theos}/bin/ldid"
for bin in "$DYLIB" "$PREFS"; do
  [ -f "$bin" ] || { echo "missing $bin"; exit 1; }
  "$LDID" -S "$bin"
done
mkdir -p "$ROOT/dist"
dpkg-deb -Zxz --root-owner-group -b "$WORK/payload" "$ROOT/dist/ScreenshotTools_RootHide.deb"
dpkg-deb -f "$ROOT/dist/ScreenshotTools_RootHide.deb" Package Version Architecture Depends
