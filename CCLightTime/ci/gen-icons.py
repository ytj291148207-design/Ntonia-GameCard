#!/usr/bin/env python3
"""Derive every bundle icon rendition from art/icon-master.png.

art/icon-master.png is the 120x120 white "clock + lock" glyph on transparency
that the module artwork is based on. All renditions are square and share one
definition, so Control Center tile, module list and Settings preview agree.
"""
import pathlib
import sys

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
MASTER = ROOT / "art" / "icon-master.png"
TARGET = ROOT / "Resources"

# name -> pixel edge (square)
RENDITIONS = (
    ("CCModuleGlyph.png", 35),
    ("CCModuleGlyph@2x.png", 70),
    ("CCModuleGlyph@3x.png", 105),
    ("SettingsIcon.png", 29),
    ("SettingsIcon@2x.png", 58),
    ("SettingsIcon@3x.png", 87),
    ("Icon.png", 29),
    ("Icon@2x.png", 58),
    ("icon@3x.png", 120),
)

# Contrast curve on alpha: keeps the thin strokes readable at 29-35 px.
ALPHA_LUT = [int(round((min(max((i / 255.0 - 0.02) / 0.96, 0.0), 1.0) ** 0.92) * 255))
             for i in range(256)]


def render(master, size, cache):
    if size in cache:
        return cache[size]
    if size == master.width:
        image = master.copy()
    else:
        alpha = master.split()[3].resize((size, size), Image.LANCZOS).point(ALPHA_LUT)
        image = Image.new("RGBA", (size, size), (255, 255, 255, 0))
        image.putalpha(alpha)
    cache[size] = image
    return image


def main():
    master = Image.open(MASTER).convert("RGBA")
    if master.width != master.height:
        raise SystemExit("icon-master.png must be square")
    TARGET.mkdir(parents=True, exist_ok=True)
    cache = {}
    for name, size in RENDITIONS:
        render(master, size, cache).save(TARGET / name, "PNG", optimize=True)
        print(f"{name}: {size}x{size}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
