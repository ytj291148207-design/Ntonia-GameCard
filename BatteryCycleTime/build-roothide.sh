#!/usr/bin/env bash
set -euo pipefail
src="${1:?usage: build-roothide.sh <rootless.deb> <out.deb>}"
dst="${2:?usage: build-roothide.sh <rootless.deb> <out.deb>}"
ldid="${THEOS:-$HOME/theos}/bin/ldid"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
root="$work/root"
dpkg-deb -R "$src" "$root"
if [ -d "$root/var/jb" ]; then mkdir -p "$root/Library"; cp -a "$root/var/jb/." "$root/"; rm -rf "$root/var"; fi
chmod -R a+rX,u+w "$root"
ctl="$root/DEBIAN/control"
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version:\s*(\S+).*$/Version: $1+roothide/m' "$ctl"
bin="$root/Library/MobileSubstrate/DynamicLibraries/BatteryCycleTime.dylib"
[ -f "$bin" ] || { echo "Missing tweak payload: $bin"; exit 1; }
chmod 0755 "$bin"
# Rewrite rootless substrate/rpath references for RootHide's .jbroot layout.
ownid="$(otool -D "$bin" | tail -n +2 | head -n 1 || true)"
deps="$(otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep -v -x -F "$ownid" || true)"
while IFS= read -r dep; do
  [ -n "$dep" ] || continue
  case "$dep" in
    *[Ss]ubstrate*) install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/libsubstrate.dylib" "$bin" ;;
    /var/jb/*) install_name_tool -change "$dep" "@loader_path/.jbroot${dep#/var/jb}" "$bin" ;;
    @rpath/*) install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/${dep#@rpath/}" "$bin" ;;
  esac
done <<< "$deps"
cur="$(otool -D "$bin" | tail -n +2 | head -n 1 || true)"
if [ -n "$cur" ]; then install_name_tool -id "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/BatteryCycleTime.dylib" "$bin"; fi
"$ldid" -S "$bin"
echo "--- linked libraries ---"
otool -L "$bin"
if otool -L "$bin" | grep -F '/var/jb/'; then echo 'Unrewritten /var/jb dependency'; exit 1; fi
dpkg-deb -Zlzma --root-owner-group -b "$root" "$dst" || dpkg-deb -Zgzip --root-owner-group -b "$root" "$dst"
echo '--- RootHide metadata ---'
dpkg-deb -f "$dst" Package Version Architecture
echo '--- payload ---'
dpkg-deb -c "$dst"
