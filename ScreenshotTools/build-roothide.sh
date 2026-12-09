#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$ROOT/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/payload/Library/MobileSubstrate/DynamicLibraries"
cp -a "$ROOT/.theos/obj/ScreenshotTools.dylib" "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
cp -a "$ROOT/ScreenshotTools.plist" "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.plist"
mkdir -p "$WORK/payload/DEBIAN"
cp "$ROOT/control" "$WORK/payload/DEBIAN/control"
chmod 0755 "$WORK/payload/DEBIAN"
chmod 0644 "$WORK/payload/DEBIAN/control" "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.plist"
chmod 0755 "$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version: (.*)$/Version: $1+roothide/m; s/^Depends:.*$/Depends: mobilesubstrate, firmware (>= 15.0), firmware (<< 17.4)/m' "$WORK/payload/DEBIAN/control"
DYLIB="$WORK/payload/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
deps="$(otool -L "$DYLIB" | tail -n +2 | awk '{print $1}' || true)"
printf '%s\n' "$deps" | while IFS= read -r dep; do
  [ -n "$dep" ] || continue
  case "$dep" in
    *[Ss]ubstrate*) install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/libsubstrate.dylib" "$DYLIB" ;;
  esac
done
if otool -L "$DYLIB" | tail -n +2 | grep -i substrate | grep -vF '@loader_path/.jbroot/usr/lib/libsubstrate.dylib'; then
  echo 'unresolved substrate dependency'; exit 1
fi
LDID="${THEOS:-$HOME/theos}/bin/ldid"
"$LDID" -S "$DYLIB"
mkdir -p "$ROOT/dist"
dpkg-deb -Zlzma --root-owner-group -b "$WORK/payload" "$ROOT/dist/ScreenshotTools_RootHide.deb"
dpkg-deb -f "$ROOT/dist/ScreenshotTools_RootHide.deb" Package Version Architecture Depends
