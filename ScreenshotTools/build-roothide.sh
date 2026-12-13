#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
while read -r key value; do if [ "$key" = Version: ]; then VERSION="$value"; break; fi; done < "$ROOT/control"
SRC="${1:-$ROOT/dist/ScreenshotTools_${VERSION}_Rootless.deb}"
DST="${2:-$ROOT/dist/ScreenshotTools_${VERSION}_RootHide.deb}"
LDID="${LDID:-${THEOS:-$HOME/theos}/bin/ldid}"
[ -f "$SRC" ] || { echo "missing Rootless DEB: $SRC"; exit 1; }
[ -x "$LDID" ] || { echo "missing ldid"; exit 1; }
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PAYLOAD="$WORK/payload"
dpkg-deb -R "$SRC" "$PAYLOAD"
if [ -d "$PAYLOAD/var/jb" ]; then cp -a "$PAYLOAD/var/jb/." "$PAYLOAD/"; rm -rf "$PAYLOAD/var"; fi
chmod -R a+rX,u+w "$PAYLOAD"; chmod 0755 "$PAYLOAD/DEBIAN"
# Keep one executable-matched filter plist; it targets SpringBoard and ScreenshotServicesService.
DYLIB="$PAYLOAD/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib"
PREFS="$PAYLOAD/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings"
CC="$PAYLOAD/Library/ControlCenter/Bundles/ScreenshotToolsCC.bundle/ScreenshotToolsCC"
[ -f "$DYLIB" ] && [ -f "$PREFS" ] && [ -f "$CC" ] || { echo "missing tweak/settings/Control Center binary"; exit 1; }
rewrite_deps() {
  local bin="$1" dep
  while IFS= read -r dep; do
    [ -n "$dep" ] || continue
    case "$dep" in
      *[Ss]ubstrate*) install_name_tool -change "$dep" '@loader_path/.jbroot/usr/lib/libsubstrate.dylib' "$bin" ;;
      /var/jb/*) install_name_tool -change "$dep" "@loader_path/.jbroot${dep#/var/jb}" "$bin" ;;
      /Library/*) install_name_tool -change "$dep" "@loader_path/.jbroot${dep}" "$bin" ;;
      @rpath/*) install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/${dep#@rpath/}" "$bin" ;;
    esac
  done < <(otool -L "$bin" | tail -n +2 | awk '{print $1}')
}
rewrite_deps "$DYLIB"; rewrite_deps "$PREFS"; rewrite_deps "$CC"
DYLIB_ID="$(otool -D "$DYLIB" | tail -n +2 | head -n 1 || true)"
if [ -n "$DYLIB_ID" ]; then install_name_tool -id '@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib' "$DYLIB"; fi
PREFS_ID="$(otool -D "$PREFS" | tail -n +2 | head -n 1 || true)"
if [ -n "$PREFS_ID" ]; then install_name_tool -id '/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings' "$PREFS"; fi
CC_ID="$(otool -D "$CC" | tail -n +2 | head -n 1 || true)"
if [ -n "$CC_ID" ]; then install_name_tool -id '/Library/ControlCenter/Bundles/ScreenshotToolsCC.bundle/ScreenshotToolsCC' "$CC"; fi
"$LDID" -S "$DYLIB"; "$LDID" -S "$PREFS"; "$LDID" -S "$CC"
python3 - "$PAYLOAD/DEBIAN/control" <<'PY'
import pathlib,re,sys
p=pathlib.Path(sys.argv[1]); s=p.read_text()
s=re.sub(r'(?m)^Architecture:.*$','Architecture: iphoneos-arm64e',s)
s=re.sub(r'(?m)^Version: (\S+).*$',r'Version: \1+roothide',s)
p.write_text(s)
PY
mkdir -p "$(dirname "$DST")"
dpkg-deb -Zgzip --root-owner-group -b "$PAYLOAD" "$DST"
dpkg-deb -f "$DST" Package Version Architecture Depends
