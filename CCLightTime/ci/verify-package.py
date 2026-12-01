#!/usr/bin/env python3
"""Validate the exact CCLightTime RootHide DEB and its loadable CC module."""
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

ROOT = Path("Library/ControlCenter/Bundles/CCLightTimeModule.bundle")
VERSION = "0.1.11+roothide.1"
GLYPH3X_SHA256 = "f1537167feeb4caf4d6e6a38a9aea4e5daabc05d0107343fd31ed801d26d1868"
SETTINGSICON3X_SHA256 = "cebf142c6da149daa673679871bf405f0869c5bf7c7fcb45c91da971efb0a2ad"
CPU_ARM64 = 0x0100000C
MH_DYLIB = 6
LC_CODE_SIGNATURE = 0x1D
LC_DYLD_CHAINED_FIXUPS = 0x80000034
FAT = {b"\xca\xfe\xba\xbe": (">", False), b"\xbe\xba\xfe\xca": ("<", False),
       b"\xca\xfe\xba\xbf": (">", True), b"\xbf\xba\xfe\xca": ("<", True)}
THIN = {b"\xce\xfa\xed\xfe": ("<", 28), b"\xfe\xed\xfa\xce": (">", 28),
        b"\xcf\xfa\xed\xfe": ("<", 32), b"\xfe\xed\xfa\xcf": (">", 32)}
FILES = {"Info.plist", "CCLightTimeModule", "CCModuleGlyph.png", "CCModuleGlyph@2x.png", "CCModuleGlyph@3x.png", "Icon.png", "Icon@2x.png", "SettingsIcon.png", "SettingsIcon@2x.png", "SettingsIcon@3x.png"}
DIRS = {Path("Library"), Path("Library/ControlCenter"), Path("Library/ControlCenter/Bundles"), ROOT}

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

def main(deb):
    dpkg = shutil.which("dpkg-deb")
    require(dpkg is not None, "dpkg-deb not found")
    expected = {"Package": "com.minis.cclighttime", "Version": VERSION,
                "Architecture": "iphoneos-arm64e", "Name": "自动锁定cc模块",
                "Section": "Control Center (Modules)"}
    for key, value in expected.items():
        got = subprocess.check_output([dpkg, "-f", str(deb), key], text=True).strip()
        require(got == value, f"DEB {key} mismatch: {got!r}")
    with tempfile.TemporaryDirectory(prefix="cclt-verify-") as tmp:
        dest = Path(tmp)
        subprocess.run([dpkg, "-x", str(deb), str(dest)], check=True)
        dirs, files = set(), set()
        for base, subdirs, names in os.walk(dest, followlinks=False):
            b = Path(base)
            for name in subdirs:
                p = b / name
                require(not p.is_symlink(), "symlink in package payload")
                dirs.add(p.relative_to(dest))
            for name in names:
                p = b / name
                require(not p.is_symlink() and p.is_file(), "non-regular payload file")
                files.add(p.relative_to(dest))
        require(dirs == DIRS, "unexpected directories in package payload")
        require(files == {ROOT / f for f in FILES}, "unexpected/missing package payload files")
        bundle = dest / ROOT
        binary = bundle / "CCLightTimeModule"
        require(stat.S_IMODE(binary.stat().st_mode) == 0o755, "module mode must be 0755")
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        for key, value in {"CFBundleExecutable":"CCLightTimeModule", "CFBundlePackageType":"BNDL",
                           "CFBundleShortVersionString":"0.1.11", "CFBundleVersion":"4",
                           "NSPrincipalClass":"STTimeoutModule"}.items():
            require(info.get(key) == value, f"Info.plist {key} mismatch")
        advertised = set(info.get("CFBundleIconFiles", []))
        require(advertised >= {"Icon", "Icon@2x", "SettingsIcon", "SettingsIcon@2x", "SettingsIcon@3x", "CCModuleGlyph", "CCModuleGlyph@2x", "CCModuleGlyph@3x"},
                "Info.plist is missing SettingsIcon scale variants")
        for name, size in (("CCModuleGlyph.png",(35,48)),("CCModuleGlyph@2x.png",(70,96)),
                           ("CCModuleGlyph@3x.png",(105,144)),("Icon.png",(29,29)),
                           ("Icon@2x.png",(58,58)),("SettingsIcon.png",(29,29)),
                           ("SettingsIcon@2x.png",(58,58)),("SettingsIcon@3x.png",(87,87))):
            check_png(bundle / name, size)
        import hashlib
        require(hashlib.sha256((bundle / "CCModuleGlyph@3x.png").read_bytes()).hexdigest() == GLYPH3X_SHA256,
                "3x CC glyph does not match the alpha template generated from the uploaded image")
        require(hashlib.sha256((bundle / "SettingsIcon@3x.png").read_bytes()).hexdigest() == SETTINGSICON3X_SHA256,
                "3x SettingsIcon does not match the alpha template generated from the uploaded image")
        check_macho(binary)
    print("RootHide DEB verified: package/version, payload, principal class, icons, signed arm64/arm64e MH_DYLIB")

if __name__ == "__main__":
    try:
        if len(sys.argv) != 2:
            raise Invalid("usage: verify-package.py package.deb")
        main(Path(sys.argv[1]).resolve())
    except (Invalid, OSError, ValueError, struct.error, subprocess.CalledProcessError) as exc:
        print(f"package verification failed: {exc}", file=sys.stderr)
        sys.exit(1)
