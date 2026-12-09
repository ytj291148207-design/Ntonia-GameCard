#!/usr/bin/env bash
# Build both packages from source on macOS (Apple ld64 is required for arm64e):
#   dist/CCLightTime_<ver>_rootless.deb  -> /var/jb/Library/ControlCenter/Bundles
#   dist/CCLightTime_<ver>_roothide.deb  -> /Library/ControlCenter/Bundles (inside jbroot)
set -euo pipefail
cd "$(dirname "$0")"

export THEOS="${THEOS:-$HOME/theos}"
export PATH="$THEOS/bin:$PATH"
test -f "$THEOS/makefiles/common.mk" || { echo "Theos not found at $THEOS" >&2; exit 1; }

VER="$(awk '/^Version:/{print $2}' control)"
test -n "$VER"

make clean || true
make package FINALPACKAGE=1

ROOTLESS="$(ls build/*.deb | head -1)"
test -n "$ROOTLESS"
mkdir -p dist
cp -f "$ROOTLESS" "dist/CCLightTime_${VER}_rootless.deb"
python3 ci/verify-package.py "dist/CCLightTime_${VER}_rootless.deb" rootless

chmod +x roothide-repack.sh
./roothide-repack.sh "dist/CCLightTime_${VER}_rootless.deb" "dist/CCLightTime_${VER}_roothide.deb"
python3 ci/verify-package.py "dist/CCLightTime_${VER}_roothide.deb" roothide

shasum -a 256 dist/*.deb | tee dist/SHA256SUMS.txt
