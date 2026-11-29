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
# Single user-replaceable source asset: icon@3x.png (120x120 RGBA).
# Keep both 3x display names as symlinks so replacing the source in-place also
# updates the CC tile and Settings → Control Center add-list icon.
for icon in Icon@3x.png SettingsIcon@3x.png; do
  rm -f "$bundle/$icon"
  ln -s icon@3x.png "$bundle/$icon"
done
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
perl -0pi -e 's/^Architecture:.*$/Architecture: iphoneos-arm64e/m; s/^Version:.*$/Version: 0.1.7+roothide/m' "$root/DEBIAN/control"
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
