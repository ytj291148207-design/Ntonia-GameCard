#!/usr/bin/env python3
"""Derive every bundle icon rendition from art/icon-master.png.

art/icon-master.png is the 120x120 white "clock + lock" glyph on transparency
that the module artwork is based on.

Three families:
  * round   — Settings > Control Center module list. iOS masks that slot with a
              circle, so the base has to *be* a circle (transparent corners); a
              rounded square gets its four corners shaved off there.
  * square  — package manager artwork (Sileo/Cydia apply their own corner
              radius), opaque light-mist base with a hairline edge.
  * outline — Control Center tile glyph: transparent canvas, monochrome white,
              tinted by the system. Artwork is trimmed to its ink box and then
              scaled to GLYPH_FILL of the canvas, otherwise it renders visibly
              smaller than the neighbouring system modules.

STROKE_RATIO thickens every stroke by `ink * STROKE_RATIO` pixels through a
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
BASE_TOP, BASE_BOT = (255, 255, 255), (206, 217, 232)
INK, EDGE = (23, 50, 79), (150, 167, 190)
ROUND_INK = 0.62              # ink box vs. circle diameter
SQUARE_INK = 0.70             # ink box vs. square edge
GLYPH_FILL = 0.92             # CC tile: ink box vs. canvas
SQUARE_RADIUS = 0.2237        # matches the iOS icon grid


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
    """`canvas`-sized alpha: artwork fitted to `ratio` of the canvas, thickened.

    Aspect ratio is preserved (the master is slightly wider than tall), and the
    dilation runs on the full canvas so outer strokes are never clipped flat.
    """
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


def _base(size, round_base):
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    if round_base:
        draw.ellipse([0, 0, size - 1, size - 1], fill=255)
    else:
        radius = max(1, int(round(size * SQUARE_RADIUS)))
        draw.rounded_rectangle([0, 0, size - 1, size - 1], radius=radius, fill=255)
    canvas.paste(_gradient(size), (0, 0), mask)
    return canvas, mask


def _edge_stroke(canvas, round_base):
    """Hairline outline so a near-white base still reads on a white page."""
    size = canvas.width
    width = max(1, int(round(size * 0.014)))
    box = [width, width, size - 1 - width, size - 1 - width]
    ring = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(ring)
    if round_base:
        draw.ellipse(box, outline=255, width=width)
    else:
        radius = max(1, int(round((size - 2 * width) * SQUARE_RADIUS)))
        draw.rounded_rectangle(box, radius=radius, outline=255, width=width)
    stroke = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    stroke.paste(Image.new("RGB", (size, size), EDGE), (0, 0), ring)
    stroke.putalpha(ring)
    return Image.alpha_composite(canvas, stroke)


def round_icon(size):
    canvas, _ = _base(size, round_base=True)
    if size >= 48:
        canvas = _edge_stroke(canvas, True)
    alpha = _ink_alpha(size, ROUND_INK)
    glyph = Image.new("RGBA", (size, size), INK + (0,))
    glyph.putalpha(alpha)
    return Image.alpha_composite(canvas, glyph)


def square_icon(size):
    canvas, _ = _base(size, round_base=False)
    if size >= 48:
        canvas = _edge_stroke(canvas, False)
    alpha = _ink_alpha(size, SQUARE_INK)
    glyph = Image.new("RGBA", (size, size), INK + (0,))
    glyph.putalpha(alpha)
    return Image.alpha_composite(canvas, glyph)


def outline_glyph(size):
    image = Image.new("RGBA", (size, size), (255, 255, 255, 0))
    image.putalpha(_ink_alpha(size, GLYPH_FILL))
    return image


ROUND = (
    (RES / "SettingsIcon.png", 29), (RES / "SettingsIcon@2x.png", 58),
    (RES / "SettingsIcon@3x.png", 87),
    (RES / "Icon.png", 29), (RES / "Icon@2x.png", 58), (RES / "icon@3x.png", 120),
)
SQUARE = (
    (ART / "package-icon-512.png", 512), (ART / "package-icon-256.png", 256),
    (ART / "package-icon-128.png", 128), (ART / "package-icon-64.png", 64),
    (ART / "CydiaIcon.png", 512),
)
OUTLINE = (
    (RES / "CCModuleGlyph.png", 35), (RES / "CCModuleGlyph@2x.png", 70),
    (RES / "CCModuleGlyph@3x.png", 105),
)


def main():
    master = Image.open(MASTER).convert("RGBA")
    if master.width != master.height:
        raise SystemExit("icon-master.png must be square")
    for path, size in ROUND:
        round_icon(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} round")
    for path, size in SQUARE:
        square_icon(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} square")
    for path, size in OUTLINE:
        outline_glyph(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} outline")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
