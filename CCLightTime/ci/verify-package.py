#!/usr/bin/env python3
"""Validate a CCLightTime DEB (rootless or RootHide) and its loadable CC module.

Usage:
    python3 ci/verify-package.py <package.deb> [rootless|roothide]

The scheme is inferred from the DEB Architecture when omitted:
    iphoneos-arm64  -> rootless (/var/jb prefix)
    iphoneos-arm64e -> RootHide (no /var/jb prefix)
"""
import hashlib
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

VERSIONS = {"rootless": "0.1.28", "roothide": "0.1.28+roothide.1"}
ARCHS = {"rootless": "iphoneos-arm64", "roothide": "iphoneos-arm64e"}
ROOT_PARTS = {"rootless": ("var", "jb", "Library", "ControlCenter", "Bundles"),
              "roothide": ("Library", "ControlCenter", "Bundles")}
PREFIX_PARTS = {"rootless": ("var", "jb"), "roothide": ()}
CPU_ARM64 = 0x0100000C
MH_DYLIB = 6
LC_CODE_SIGNATURE = 0x1D
LC_DYLD_CHAINED_FIXUPS = 0x80000034
FAT = {b"\xca\xfe\xba\xbe": (">", False), b"\xbe\xba\xfe\xca": ("<", False),
       b"\xca\xfe\xba\xbf": (">", True), b"\xbf\xba\xfe\xca": ("<", True)}
THIN = {b"\xce\xfa\xed\xfe": ("<", 28), b"\xfe\xed\xfa\xce": (">", 28),
        b"\xcf\xfa\xed\xfe": ("<", 32), b"\xfe\xed\xfa\xcf": (">", 32)}
FILES = {"Info.plist", "CCLightTimeModule", "CCModuleGlyph.png", "CCModuleGlyph@2x.png", "CCModuleGlyph@3x.png", "Icon.png", "Icon@2x.png", "SettingsIcon.png", "SettingsIcon@2x.png", "SettingsIcon@3x.png"}


class Invalid(ValueError):
    pass


def require(ok, message):
    if not ok:
        raise Invalid(message)


def check_png(path, expected_size):
    data = path.read_bytes()
    require(data.startswith(b"\x89PNG\r\n\x1a\n"), f"{path.name}: not PNG")
    pos, saw_alpha, ended = 8, False, False
    width = height = None
    while pos + 12 <= len(data):
        n = struct.unpack_from(">I", data, pos)[0]
        end = pos + 12 + n
        require(end <= len(data), f"{path.name}: truncated chunk")
        kind = data[pos + 4:pos + 8]
        chunk = data[pos + 4:pos + 8 + n]
        crc = struct.unpack_from(">I", data, pos + 8 + n)[0]
        require(zlib.crc32(chunk) & 0xffffffff == crc, f"{path.name}: bad PNG checksum")
        if pos == 8:
            require(kind == b"IHDR" and n == 13, f"{path.name}: invalid IHDR")
            width, height, depth, color = struct.unpack_from(">IIBB", data, pos + 8)
            require(depth > 0 and color in (0, 2, 3, 4, 6), f"{path.name}: invalid PNG color")
            saw_alpha = color in (4, 6)
        elif kind == b"tRNS":
            saw_alpha = True
        elif kind == b"IEND":
            require(n == 0, f"{path.name}: invalid IEND")
            ended = True
            pos = end
            break
        pos = end
    require(ended and pos == len(data), f"{path.name}: incomplete PNG")
    require((width, height) == tuple(expected_size), f"{path.name}: expected {expected_size[0]}x{expected_size[1]}")
    require(saw_alpha, f"{path.name}: transparency is required")


def thin(data):
    require(len(data) >= 28 and data[:4] in THIN, "invalid thin Mach-O slice")
    endian, header = THIN[data[:4]]
    require(len(data) >= header, "truncated Mach-O header")
    cpu, subtype, filetype, ncmds, cmdbytes = struct.unpack_from(endian + "iiIII", data, 4)
    require(cpu == CPU_ARM64 and filetype == MH_DYLIB, "slice must be arm64 MH_DYLIB")
    end, commands, signed = header + cmdbytes, set(), False
    require(end <= len(data), "Mach-O load commands exceed slice")
    off = header
    for _ in range(ncmds):
        require(off + 8 <= end, "truncated Mach-O command")
        cmd, size = struct.unpack_from(endian + "II", data, off)
        require(size >= 8 and off + size <= end, "invalid Mach-O command")
        commands.add(cmd)
        if cmd == LC_CODE_SIGNATURE:
            require(size >= 16, "invalid code signature command")
            dataoff, datasize = struct.unpack_from(endian + "II", data, off + 8)
            require(datasize >= 12 and dataoff + datasize <= len(data), "invalid code signature range")
            signed = data[dataoff:dataoff + 4] == b"\xfa\xde\x0c\xc0"
        off += size
    require(off == end and signed, "Mach-O is missing an embedded code signature")
    return subtype & 0xffffff, commands


def check_macho(path):
    data = path.read_bytes()
    require(data[:4] in FAT, "module must be a universal arm64/arm64e Mach-O")
    endian, is64 = FAT[data[:4]]
    n = struct.unpack_from(endian + "I", data, 4)[0]
    record = 32 if is64 else 20
    require(n == 2 and 8 + n * record <= len(data), "expected exactly two Mach-O slices")
    found = {}
    for i in range(n):
        off = 8 + i * record
        if is64:
            cpu, subtype, start, size, align, reserved = struct.unpack_from(endian + "iiQQII", data, off)
        else:
            cpu, subtype, start, size, align = struct.unpack_from(endian + "iiIII", data, off)
        require(cpu == CPU_ARM64 and start + size <= len(data), "invalid fat Mach-O entry")
        actual, commands = thin(data[start:start + size])
        require(actual == (subtype & 0xffffff), "fat and thin CPU subtype mismatch")
        found[actual] = commands
    require(set(found) == {0, 2}, "required arm64 and arm64e slices are absent")
    require(LC_DYLD_CHAINED_FIXUPS in found[2], "arm64e chained fixups are absent")


def main(deb, scheme=None):
    dpkg = shutil.which("dpkg-deb")
    require(dpkg is not None, "dpkg-deb not found")
    arch = subprocess.check_output([dpkg, "-f", str(deb), "Architecture"], text=True).strip()
    if scheme is None:
        scheme = "roothide" if arch == "iphoneos-arm64e" else "rootless"
    require(scheme in VERSIONS, "scheme must be rootless or roothide")
    require(arch == ARCHS[scheme], f"DEB Architecture mismatch: {arch!r}")

    root = Path(*ROOT_PARTS[scheme]) / "CCLightTimeModule.bundle"
    prefs_dir = Path(*PREFIX_PARTS[scheme]) / "Library/MobileSubstrate/DynamicLibraries"
    prefs_dylib = prefs_dir / "CCLightTimePrefs.dylib"
    prefs_plist = prefs_dir / "CCLightTimePrefs.plist"
    dirs = {root, prefs_dir}
    for base in (root, prefs_dylib):
        for parent in base.parents:
            if parent != Path("."):
                dirs.add(parent)

    expected = {"Package": "com.minis.cclighttime", "Version": VERSIONS[scheme],
                "Architecture": ARCHS[scheme], "Name": "自动锁定cc模块",
                "Section": "Control Center (Modules)"}
    for key, value in expected.items():
        got = subprocess.check_output([dpkg, "-f", str(deb), key], text=True).strip()
        require(got == value, f"DEB {key} mismatch: {got!r}")

    with tempfile.TemporaryDirectory(prefix="cclt-verify-") as tmp:
        dest = Path(tmp)
        subprocess.run([dpkg, "-x", str(deb), str(dest)], check=True)
        got_dirs, got_files = set(), set()
        for base, subdirs, names in os.walk(dest, followlinks=False):
            b = Path(base)
            for name in subdirs:
                p = b / name
                require(not p.is_symlink(), "symlink in package payload")
                got_dirs.add(p.relative_to(dest))
            for name in names:
                p = b / name
                require(not p.is_symlink() and p.is_file(), "non-regular payload file")
                got_files.add(p.relative_to(dest))
        if got_dirs != dirs:
            raise Invalid("unexpected directories in package payload: extra=%s missing=%s"
                          % (sorted(map(str, got_dirs - dirs)), sorted(map(str, dirs - got_dirs))))
        # The rootless build ships the 120 px lowercase icon@3x.png from
        # Resources; roothide-repack.sh drops it to avoid case-insensitive
        # Icon@3x / icon@3x collisions on the device.
        extra = {"icon@3x.png"} if scheme == "rootless" else set()
        expected_files = {root / f for f in FILES | extra} | {prefs_dylib, prefs_plist}
        if got_files != expected_files:
            raise Invalid("unexpected/missing package payload files: extra=%s missing=%s"
                          % (sorted(map(str, got_files - expected_files)), sorted(map(str, expected_files - got_files))))

        bundle = dest / root
        binary = bundle / "CCLightTimeModule"
        require(stat.S_IMODE(binary.stat().st_mode) == 0o755, "module mode must be 0755")
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        for key, value in {"CFBundleExecutable": "CCLightTimeModule", "CFBundlePackageType": "BNDL",
                           "CFBundleShortVersionString": "0.1.28", "CFBundleVersion": "21",
                           "NSPrincipalClass": "STTimeoutModule",
                           "CCSPreferencesRootListController": "CCLightTimePrefsController"}.items():
            require(info.get(key) == value, f"Info.plist {key} mismatch")
        advertised = set(info.get("CFBundleIconFiles", []))
        require(advertised >= {"Icon", "Icon@2x", "SettingsIcon", "SettingsIcon@2x",
                               "SettingsIcon@3x", "CCModuleGlyph", "CCModuleGlyph@2x",
                               "CCModuleGlyph@3x"},
                "Info.plist is missing SettingsIcon scale variants")
        for name, size in (("CCModuleGlyph.png", (35, 35)), ("CCModuleGlyph@2x.png", (70, 70)),
                           ("CCModuleGlyph@3x.png", (105, 105)), ("Icon.png", (29, 29)),
                           ("Icon@2x.png", (58, 58)), ("SettingsIcon.png", (29, 29)),
                           ("SettingsIcon@2x.png", (58, 58)), ("SettingsIcon@3x.png", (87, 87))):
            check_png(bundle / name, size)

        # The approved semi-transparent tile glyph must ship untouched at @3x.
        glyph = Path("art/cc-glyph-source.png")
        if glyph.is_file():
            require(hashlib.sha256((bundle / "CCModuleGlyph@3x.png").read_bytes()).hexdigest()
                    == hashlib.sha256(glyph.read_bytes()).hexdigest(),
                    "CCModuleGlyph@3x.png differs from art/cc-glyph-source.png")

        check_macho(binary)

        # 设置页 dylib：只在 com.apple.Preferences 注入，必须带 arm64/arm64e 与签名。
        require(stat.S_IMODE((dest / prefs_dylib).stat().st_mode) == 0o755, "prefs dylib mode must be 0755")
        check_macho(dest / prefs_dylib)
        require(b"CCLightTimePrefsController" in (dest / prefs_dylib).read_bytes(),
                "prefs dylib does not contain CCLightTimePrefsController")
        filter_info = plistlib.loads((dest / prefs_plist).read_bytes())
        require(filter_info.get("Filter", {}).get("Bundles") == ["com.apple.Preferences"],
                "prefs filter must target com.apple.Preferences")
    print(f"{scheme} DEB verified: package/version, payload, principal class, icons, signed arm64/arm64e MH_DYLIB")


if __name__ == "__main__":
    try:
        if len(sys.argv) not in (2, 3):
            raise Invalid("usage: verify-package.py package.deb [rootless|roothide]")
        main(Path(sys.argv[1]).resolve(), sys.argv[2] if len(sys.argv) == 3 else None)
    except (Invalid, OSError, ValueError, struct.error, subprocess.CalledProcessError) as exc:
        print(f"package verification failed: {exc}", file=sys.stderr)
        sys.exit(1)
