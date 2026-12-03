#!/usr/bin/env python3
"""Derive every bundle icon rendition.

Two artwork sources:

  * art/icon-master.png    — the "clock + lock" line art used for the package
                             icon and the Control Center module-list icon.
                             Rendered as an opaque "light mist" square (palette E:
                             white → #CED9E8 gradient, #17324F ink) with NO corner
                             radius, i.e. a true square / 正四边形. Sileo and the
                             Settings list apply their own mask on top.
  * art/cc-glyph-source.png — the semi-transparent white glyph that ships as the
                             Control Center tile artwork (105×105 master, taken
                             verbatim; only high-quality downscales for @2x/@1x).

Families:
  * square — package manager / Sileo artwork and the module-list icon. Opaque
             light-mist base, sharp 90° corners, hairline edge.
  * glyph  — Control Center tile: transparent canvas, monochrome white, tinted
             by the system. The supplied 105 px master is used as-is so the
             @3x rendition stays pixel-identical to the approved image.
"""
import pathlib
import shutil

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt

ROOT = pathlib.Path(__file__).resolve().parent.parent
MASTER = ROOT / "art" / "icon-master.png"
CC_GLYPH = ROOT / "art" / "cc-glyph-source.png"
RES = ROOT / "Resources"
ART = ROOT / "art"

STROKE_RATIO = 0.012          # ~1.45x the original stroke width
BASE_TOP, BASE_BOT = (255, 255, 255), (206, 217, 232)
INK, EDGE = (23, 50, 79), (176, 190, 209)
SQUARE_INK = 0.70             # ink box vs. square edge
SQUARE_RADIUS = 0.0           # 正四边形：no rounded corners


def _trimmed(alpha):
    """Crop the transparent margin so the artwork hugs its own ink box."""
    arr = np.asarray(alpha)
    ys, xs = np.where(arr > 8)
    return alpha.crop((int(xs.min()), int(ys.min()),
                       int(xs.max()) + 1, int(ys.max()) + 1))


_MASTER = Image.open(MASTER).convert("RGBA").split()[3]
_TRIMMED = _trimmed(_MASTER)


def _dilate(alpha, extra):
    """Grow the strokes of `alpha` outward by `extra` px (sub-pixel aware)."""
    if extra <= 0.02:
        return alpha
    up = 4
    n = alpha.width * up
    arr = np.asarray(alpha.resize((n, n), Image.LANCZOS), dtype=np.float32) / 255.0
    outside = distance_transform_edt(~(arr > 0.5))
    grown = np.clip(extra * up + 0.5 - outside, 0.0, 1.0)
    merged = np.maximum(arr, grown)
    return Image.fromarray((merged * 255).astype(np.uint8)).resize(
        (alpha.width, alpha.width), Image.LANCZOS)


def _ink_alpha(canvas, ratio):
    """`canvas`-sized alpha: artwork fitted to `ratio` of the canvas, thickened."""
    target = int(round(canvas * ratio))
    w, h = _TRIMMED.size
    scale = target / max(w, h) / (1 + 2 * STROKE_RATIO)
    nw, nh = max(1, int(round(w * scale))), max(1, int(round(h * scale)))
    base = Image.new("L", (canvas, canvas), 0)
    base.paste(_TRIMMED.resize((nw, nh), Image.LANCZOS),
               ((canvas - nw) // 2, (canvas - nh) // 2))
    return _dilate(base, max(nw, nh) * STROKE_RATIO)


def _gradient(size):
    strip = Image.new("RGB", (1, size))
    draw = ImageDraw.Draw(strip)
    for y in range(size):
        t = y / (size - 1)
        draw.point((0, y), tuple(int(BASE_TOP[i] + (BASE_BOT[i] - BASE_TOP[i]) * t)
                                 for i in range(3)))
    return strip.resize((size, size), Image.BICUBIC)


def _base(size):
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    radius = max(0, int(round(size * SQUARE_RADIUS)))
    if radius:
        draw.rounded_rectangle([0, 0, size - 1, size - 1], radius=radius, fill=255)
    else:
        draw.rectangle([0, 0, size - 1, size - 1], fill=255)
    canvas.paste(_gradient(size), (0, 0), mask)
    return canvas


def _edge_stroke(canvas):
    """Hairline outline so a near-white base still reads on a white page."""
    size = canvas.width
    width = max(1, int(round(size * 0.006)))
    # Full-bleed: the hairline sits on the canvas edge, no transparent margin.
    box = [0, 0, size - 1, size - 1]
    ring = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(ring)
    draw.rectangle(box, outline=255, width=width)
    stroke = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    stroke.paste(Image.new("RGB", (size, size), EDGE), (0, 0), ring)
    stroke.putalpha(ring)
    return Image.alpha_composite(canvas, stroke)


def square_icon(size):
    canvas = _base(size)
    if size >= 48:
        canvas = _edge_stroke(canvas)
    alpha = _ink_alpha(size, SQUARE_INK)
    glyph = Image.new("RGBA", (size, size), INK + (0,))
    glyph.putalpha(alpha)
    return Image.alpha_composite(canvas, glyph)


_CC_SOURCE = Image.open(CC_GLYPH).convert("RGBA")


def cc_glyph(size):
    """Supplied semi-transparent tile glyph, resampled only when unavoidable."""
    if size == _CC_SOURCE.width:
        return _CC_SOURCE.copy()
    return _CC_SOURCE.resize((size, size), Image.LANCZOS)


SQUARE = (
    (ART / "package-icon-512.png", 512), (ART / "package-icon-256.png", 256),
    (ART / "package-icon-128.png", 128), (ART / "package-icon-64.png", 64),
    (ART / "CydiaIcon.png", 512),
    # Sileo reads the Icon: URL from control; keep a stable, square 512 copy.
    (ART / "package-icon-store.png", 512),
    (ART / "package-icon-sileo.png", 512),
)
LIST = (
    (RES / "SettingsIcon.png", 29), (RES / "SettingsIcon@2x.png", 58),
    (RES / "SettingsIcon@3x.png", 87),
    (RES / "Icon.png", 29), (RES / "Icon@2x.png", 58), (RES / "icon@3x.png", 120),
)
GLYPH = (
    (RES / "CCModuleGlyph.png", 35), (RES / "CCModuleGlyph@2x.png", 70),
    (RES / "CCModuleGlyph@3x.png", 105),
)


def main():
    master = Image.open(MASTER).convert("RGBA")
    if master.width != master.height:
        raise SystemExit("icon-master.png must be square")
    if _CC_SOURCE.width != _CC_SOURCE.height:
        raise SystemExit("cc-glyph-source.png must be square")
    for path, size in SQUARE:
        square_icon(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} square")
    for path, size in LIST:
        square_icon(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} square")
    for path, size in GLYPH:
        if size == _CC_SOURCE.width:
            # Ship the approved @3x file byte-for-byte, no PNG re-encode.
            shutil.copyfile(CC_GLYPH, path)
        else:
            cc_glyph(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} glyph")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
