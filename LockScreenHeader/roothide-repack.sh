#!/usr/bin/env bash
set -euo pipefail
src="${1:?usage: roothide-repack.sh rootless.deb output.deb}"
dst="${2:?usage: roothide-repack.sh rootless.deb output.deb}"
ldid="${THEOS:-$HOME/theos}/bin/ldid"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
root="$work/root"
dpkg-deb -R "$src" "$root"
if [ -d "$root/var/jb" ]; then
  cp -a "$root/var/jb/." "$root/"
  rm -rf "$root/var"
fi
chmod -R a+rX,u+w "$root"
chmod 0755 "$root/DEBIAN"
DYLIB="$root/Library/MobileSubstrate/DynamicLibraries/LockScreenHeader.dylib"
PREFS="$root/Library/PreferenceBundles/LockScreenHeaderSettings.bundle/LockScreenHeaderSettings"
rewrite_deps() {
  local bin="$1" ownid dep
  [ -f "$bin" ] || return 0
  ownid="$(otool -D "$bin" | tail -n +2 | head -n 1 || true)"
  while IFS= read -r dep; do
    [ -n "$dep" ] || continue
    case "$dep" in
      *[Ss]ubstrate*) install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/libsubstrate.dylib" "$bin" ;;
      /var/jb/*) install_name_tool -change "$dep" "@loader_path/.jbroot${dep#/var/jb}" "$bin" ;;
      @rpath/*) install_name_tool -change "$dep" "@loader_path/.jbroot/usr/lib/${dep#@rpath/}" "$bin" ;;
    esac
  done < <(otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep -v -x -F "$ownid" || true)
}
rewrite_deps "$DYLIB"
rewrite_deps "$PREFS"
if [ -f "$DYLIB" ]; then
  chmod 0755 "$DYLIB"
  install_name_tool -id '@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/LockScreenHeader.dylib' "$DYLIB"
  "$ldid" -S "$DYLIB"
fi
if [ -f "$PREFS" ]; then
  chmod 0755 "$PREFS"
  install_name_tool -id '/Library/PreferenceBundles/LockScreenHeaderSettings.bundle/LockScreenHeaderSettings' "$PREFS"
  "$ldid" -S "$PREFS"
fi
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version:\s*(\S+).*$/Version: $1+roothide/m' "$root/DEBIAN/control"
dpkg-deb -Zxz --root-owner-group -b "$root" "$dst"
dpkg-deb -I "$dst"
