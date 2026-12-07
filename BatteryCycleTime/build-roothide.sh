#!/usr/bin/env bash
# 把 rootless 包转成 RootHide 布局：/var/jb 提到根、Architecture 改 iphoneos-arm64e。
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
prefs="$root/Library/PreferenceBundles/BatteryCycleTimeSettings.bundle/BatteryCycleTimeSettings"
plist="$root/Library/PreferenceBundles/BatteryCycleTimeSettings.bundle/Info.plist"
pl="$root/Library/PreferenceLoader/Preferences/BatteryCycleTimeSettings.plist"
cc="$root/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/BatteryCycleTimeCC"
ccplist="$root/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/Info.plist"
[ -f "$bin" ] || { echo "Missing tweak payload: $bin"; exit 1; }
[ -f "$prefs" ] || { echo "Missing settings bundle executable: $prefs"; exit 1; }
[ -f "$plist" ] || { echo "Missing settings bundle Info.plist: $plist"; exit 1; }
[ -f "$pl" ] || { echo "Missing PreferenceLoader entry: $pl"; exit 1; }
[ -f "$cc" ] || { echo "Missing control center module: $cc"; exit 1; }
[ -f "$ccplist" ] || { echo "Missing control center Info.plist: $ccplist"; exit 1; }
chmod 0755 "$bin" "$prefs" "$cc"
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
prefscur="$(otool -D "$prefs" | tail -n +2 | head -n 1 || true)"
if [ -n "$prefscur" ]; then install_name_tool -id "/Library/PreferenceBundles/BatteryCycleTimeSettings.bundle/BatteryCycleTimeSettings" "$prefs"; fi
cccur="$(otool -D "$cc" | tail -n +2 | head -n 1 || true)"
if [ -n "$cccur" ]; then install_name_tool -id "/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/BatteryCycleTimeCC" "$cc"; fi
"$ldid" -S "$bin"
"$ldid" -S "$prefs"
"$ldid" -S "$cc"

# arm64e 必须是 versioned/PAC ABI（cpusubtype 0x80000002）。
# Linux 上的 clang 13 只能生成 0x02，那种包装进 arm64e 设备会让 objc_msgSend
# 拿到未签名的 isa，SpringBoard 直接 SIGBUS。只有 macOS Xcode 构建才带 PAC。
python3 - "$bin" <<'PY'
import struct, sys
path = sys.argv[1]
d = open(path, 'rb').read()
if d[:4] != b'\xca\xfe\xba\xbe':
    sys.exit(0)
count = struct.unpack_from('>I', d, 4)[0]
ok = False
have_arm64e = False
for i in range(count):
    cputype, cpusubtype, off, size, _align = struct.unpack_from('>IIIII', d, 8 + i * 20)
    if cputype == 0x0100000c:
        have_arm64e = True
        if cpusubtype == 0x80000002:
            ok = True
if have_arm64e and not ok:
    sys.stderr.write('ABI CHECK FAILED: arm64e slice is not PAC versioned ABI (0x80000002).\n')
    sys.stderr.write('这个包在 arm64e 设备上会崩进安全模式，请用 GitHub Actions 的产物。\n')
    sys.exit(1)
print('ABI OK: arm64e slice is versioned/PAC ABI' if ok else 'ABI OK: no arm64e slice')
PY

echo "--- linked libraries ---"
otool -L "$bin"
if otool -L "$bin" | grep -F '/var/jb/'; then echo 'Unrewritten /var/jb dependency'; exit 1; fi
dpkg-deb -Zxz --root-owner-group -b "$root" "$dst" || dpkg-deb -Zgzip --root-owner-group -b "$root" "$dst"
echo '--- RootHide metadata ---'
dpkg-deb -f "$dst" Package Version Architecture
echo '--- payload ---'
dpkg-deb -c "$dst"
dpkg-deb -x "$dst" "$work/verify"
test -x "$work/verify/Library/PreferenceBundles/BatteryCycleTimeSettings.bundle/BatteryCycleTimeSettings"
test -f "$work/verify/Library/PreferenceBundles/BatteryCycleTimeSettings.bundle/Info.plist"
test -f "$work/verify/Library/PreferenceLoader/Preferences/BatteryCycleTimeSettings.plist"
test -x "$work/verify/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/BatteryCycleTimeCC"
test -f "$work/verify/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/Info.plist"
test -f "$work/verify/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/Icon.png"
# 设置 → 控制中心 的模块列表只认 SettingsIcon（29pt），少了这一张就只剩文字。
test -f "$work/verify/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/SettingsIcon.png"
test -f "$work/verify/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/SettingsIcon@2x.png"
test -f "$work/verify/Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle/SettingsIcon@3x.png"
echo 'RootHide settings bundle, PreferenceLoader entry and control center module verified'
