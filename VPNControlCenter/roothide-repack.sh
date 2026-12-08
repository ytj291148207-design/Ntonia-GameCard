#!/usr/bin/env bash
set -euo pipefail

src="${1:?usage: roothide-repack.sh rootless.deb output.deb}"
dst="${2:?usage: roothide-repack.sh rootless.deb output.deb}"
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT

dpkg-deb -R "$src" "$ROOT"
if [ -d "$ROOT/var/jb" ]; then
  cp -a "$ROOT/var/jb/." "$ROOT/"
  rm -rf "$ROOT/var"
fi

VER="$(dpkg-deb -f "$src" Version)"
BUNDLE="$ROOT/Library/ControlCenter/Bundles/BetterCCVPN.bundle"
BIN="$BUNDLE/BetterCCVPN"
test -x "$BIN"

RES="$(cd "$(dirname "$0")/Resources" && pwd)"
for icon in Icon.png Icon@2x.png Icon@3x.png IconSquare.png \
            SettingsIcon.png SettingsIcon@2x.png SettingsIcon@3x.png; do
  test -s "$RES/$icon"
  cp -f "$RES/$icon" "$BUNDLE/$icon"
done

chmod -R a+rX,u+w "$ROOT"
chmod 0755 "$BIN"
install_name_tool -id '@loader_path/.jbroot/Library/ControlCenter/Bundles/BetterCCVPN.bundle/BetterCCVPN' "$BIN"

LDID="${THEOS:-$HOME/theos}/bin/ldid"
[ -x "$LDID" ] || LDID="$(command -v ldid)"
test -n "$LDID"
"$LDID" -S "$BIN"

perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m' "$ROOT/DEBIAN/control"
# Rootless/RootHide share release version; Architecture and payload distinguish the scheme.
perl -0pi -e "s/^Version:.*\$/Version: ${VER}/m" "$ROOT/DEBIAN/control"

mkdir -p "$(dirname "$dst")"
dpkg-deb -Zlzma --root-owner-group -b "$ROOT" "$dst" || \
  dpkg-deb -Zgzip --root-owner-group -b "$ROOT" "$dst"

dpkg-deb -f "$dst" Package Version Architecture Depends
lipo -info "$BIN"
lipo "$BIN" -verify_arch arm64 arm64e
otool -D "$BIN"
dpkg-deb -c "$dst"
