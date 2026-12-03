#!/usr/bin/env python3
"""Derive every bundle icon rendition from art/icon-master.png.

art/icon-master.png is the 120x120 white "clock + lock" glyph on transparency
that the module artwork is based on.

Two families:
  * solid   — Settings list / package manager icons: opaque light-mist base
              (white -> pale blue-grey) with navy line art and a hairline edge,
              so the Settings app can never pad them into a black disc.
  * outline — Control Center tile glyph: transparent canvas, monochrome white,
              tinted by the system.

STROKE_RATIO thickens the strokes by `size * STROKE_RATIO` pixels using a
distance-field dilation, which keeps curves round (no square artefacts) and
never lets thin details collapse.
"""
import pathlib

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt

ROOT = pathlib.Path(__file__).resolve().parent.parent
MASTER = ROOT / "art" / "icon-master.png"
RES = ROOT / "Resources"
ART = ROOT / "art"

STROKE_RATIO = 0.012          # ~1.45x the original stroke width
SOLID_TOP, SOLID_BOT = (255, 255, 255), (206, 217, 232)
SOLID_FG, SOLID_EDGE = (23, 50, 79), (150, 167, 190)
GLYPH_SIZE = 0.70             # glyph occupies 70% of a solid icon

_master_alpha = Image.open(MASTER).convert("RGBA").split()[3]


def _gradient(size, top, bottom):
    strip = Image.new("RGB", (1, size))
    draw = ImageDraw.Draw(strip)
    for y in range(size):
        t = y / (size - 1)
        draw.point((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return strip.resize((size, size), Image.BICUBIC)


def thick_alpha(edge, extra):
    """Square alpha of edge `edge` px with the strokes grown by `extra` px."""
    if extra <= 0.02:
        return _master_alpha.resize((edge, edge), Image.LANCZOS)
    up = 4
    n = edge * up
    alpha = np.asarray(_master_alpha.resize((n, n), Image.LANCZOS), dtype=np.float32) / 255.0
    outside = distance_transform_edt(~(alpha > 0.5))
    grown = np.clip(extra * up + 0.5 - outside, 0.0, 1.0)
    merged = np.maximum(alpha, grown)
    return Image.fromarray((merged * 255).astype(np.uint8)).resize((edge, edge), Image.LANCZOS)


def solid_icon(size):
    radius = max(1, int(round(size * 0.2237)))
    image = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, size - 1, size - 1], radius=radius, fill=255)
    image.paste(_gradient(size, SOLID_TOP, SOLID_BOT), (0, 0), mask)
    if size >= 48:
        width = max(1, int(round(size * 0.010)))
        edge = Image.new("L", (size, size), 0)
        ImageDraw.Draw(edge).rounded_rectangle(
            [width, width, size - 1 - width, size - 1 - width],
            radius=max(1, radius - width), outline=255, width=width)
        stroke = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        stroke.paste(Image.new("RGB", (size, size), SOLID_EDGE), (0, 0), edge)
        stroke.putalpha(edge.point(lambda v: int(v * 0.85)))
        image = Image.alpha_composite(image, stroke)
    inner = int(size * GLYPH_SIZE)
    alpha = thick_alpha(inner, inner * STROKE_RATIO)
    glyph = Image.new("RGBA", (inner, inner), (0, 0, 0, 0))
    glyph.paste(Image.new("RGB", (inner, inner), SOLID_FG), (0, 0), alpha)
    glyph.putalpha(alpha)
    image.alpha_composite(glyph, ((size - inner) // 2,) * 2)
    return image


def outline_glyph(size):
    alpha = thick_alpha(size, size * STROKE_RATIO)
    image = Image.new("RGBA", (size, size), (255, 255, 255, 0))
    image.putalpha(alpha)
    return image


SOLID = (
    (RES / "SettingsIcon.png", 29), (RES / "SettingsIcon@2x.png", 58), (RES / "SettingsIcon@3x.png", 87),
    (RES / "Icon.png", 29), (RES / "Icon@2x.png", 58), (RES / "icon@3x.png", 120),
    (ART / "package-icon-512.png", 512), (ART / "package-icon-256.png", 256),
    (ART / "package-icon-128.png", 128), (ART / "package-icon-64.png", 64),
    (ART / "CydiaIcon.png", 512),
)
OUTLINE = (
    (RES / "CCModuleGlyph.png", 35), (RES / "CCModuleGlyph@2x.png", 70), (RES / "CCModuleGlyph@3x.png", 105),
)


def main():
    master = Image.open(MASTER).convert("RGBA")
    if master.width != master.height:
        raise SystemExit("icon-master.png must be square")
    for path, size in SOLID:
        solid_icon(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} solid")
    for path, size in OUTLINE:
        outline_glyph(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} outline")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
