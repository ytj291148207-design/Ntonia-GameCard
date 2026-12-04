#!/usr/bin/env python3
"""Derive every bundle icon rendition from two masters.

Artwork sources
  * art/icon-master.png     — navy (#1F3E62) "clock + lock" line art on
                              transparency, used for the package icon and the
                              Control Center module-list icon. Rendered as an
                              opaque light-mist square (white → #D8E2F2) with
                              NO corner radius, i.e. a true square / 正四边形.
                              Sileo and the Settings list apply their own mask.
  * art/cc-glyph-master.png — the same line art as a white, transparent glyph
                              for the Control Center tile. Already cleaned:
                              even clearance around the lock, trimmed minute
                              hand, no airbrush haze.

Families
  * square — package manager / Sileo artwork and the module-list icon.
  * glyph  — Control Center tile: transparent canvas, monochrome white, tinted
             by the system.
"""
import pathlib

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt

ROOT = pathlib.Path(__file__).resolve().parent.parent
MASTER = ROOT / "art" / "icon-master.png"
GLYPH_MASTER = ROOT / "art" / "cc-glyph-master.png"
RES = ROOT / "Resources"
ART = ROOT / "art"

STROKE_RATIO = 0.006          # tiny optical boost, compensates downscale thinning
BASE_TOP, BASE_BOT = (255, 255, 255), (216, 226, 242)
INK, EDGE = (31, 62, 98), (201, 212, 228)
SQUARE_INK = 0.77             # package icon: ink box vs. square edge
LIST_INK = 0.70               # Settings list clips to a circle; 0.70 fits inside
LIST_INK_SMALL = 0.72
SQUARE_RADIUS = 0.0           # 正四边形：no rounded corners


def _trim(im):
    arr = np.asarray(im.split()[-1])
    ys, xs = np.where(arr > 8)
    return im.crop((int(xs.min()), int(ys.min()),
                    int(xs.max()) + 1, int(ys.max()) + 1))


_MASTER = _trim(Image.open(MASTER).convert("RGBA"))
_GLYPH = _trim(Image.open(GLYPH_MASTER).convert("RGBA"))


def _dilate(alpha, extra):
    """Grow strokes of `alpha` outward by `extra` px (sub-pixel aware)."""
    if extra <= 0.02:
        return alpha
    up = 4
    w, h = alpha.size
    arr = np.asarray(alpha.resize((w * up, h * up), Image.LANCZOS), dtype=np.float32) / 255.0
    outside = distance_transform_edt(~(arr > 0.5))
    grown = np.clip(extra * up + 0.5 - outside, 0.0, 1.0)
    merged = np.maximum(arr, grown)
    return Image.fromarray((merged * 255).astype(np.uint8)).resize((w, h), Image.LANCZOS)


def _graphic(src, canvas, ink_px, stroke_ratio=0.0):
    """Place `src` centred on a canvas, its long edge = ink_px, optionally thickened."""
    w, h = src.size
    scale = ink_px / max(w, h)
    nw, nh = max(1, int(round(w * scale))), max(1, int(round(h * scale)))
    base = Image.new("L", (canvas, canvas), 0)
    base.paste(src.split()[-1].resize((nw, nh), Image.LANCZOS),
               ((canvas - nw) // 2, (canvas - nh) // 2))
    if stroke_ratio:
        base = _dilate(base, max(nw, nh) * stroke_ratio)
    return base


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
    width = max(1, int(round(size * 0.005)))
    box = [0, 0, size - 1, size - 1]
    ring = Image.new("L", (size, size), 0)
    ImageDraw.Draw(ring).rectangle(box, outline=255, width=width)
    stroke = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    stroke.paste(Image.new("RGB", (size, size), EDGE), (0, 0), ring)
    stroke.putalpha(ring)
    return Image.alpha_composite(canvas, stroke)


def square_icon(size, ratio=SQUARE_INK):
    # No hairline border: the uploaded art has clean edges and the user asked
    # for a shadow-free square, so the gradient base goes right to the edge.
    canvas = _base(size)
    alpha = _graphic(_MASTER, size, size * ratio, STROKE_RATIO)
    glyph = Image.new("RGBA", (size, size), INK + (0,))
    glyph.putalpha(alpha)
    return Image.alpha_composite(canvas, glyph)


def cc_glyph(size, ink_ratio=0.952, gamma=1.0):
    alpha = _graphic(_GLYPH, size, size * ink_ratio)
    if gamma != 1.0:
        arr = np.asarray(alpha, dtype=np.float32) / 255.0
        alpha = Image.fromarray(((arr ** gamma) * 255).round().astype(np.uint8))
    out = Image.new("RGBA", (size, size), (255, 255, 255, 0))
    out.putalpha(alpha)
    return out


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
    (RES / "CCModuleGlyph.png", 35, 0.86, 0.88),
    (RES / "CCModuleGlyph@2x.png", 70, 0.918, 0.97),
    (RES / "CCModuleGlyph@3x.png", 105, 0.93, 1.0),
)


def main():
    master = Image.open(MASTER).convert("RGBA")
    # The trimmed master may be a few pixels off square; _graphic() scales by
    # the long edge and centres, so only reject badly stretched artwork.
    if abs(master.width - master.height) > max(master.size) * 0.05:
        raise SystemExit("icon-master.png must be square (or near-square)")
    for path, size in SQUARE:
        square_icon(size).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} square")
    for path, size in LIST:
        ratio = LIST_INK if size >= 48 else LIST_INK_SMALL
        square_icon(size, ratio).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} square")
    for path, size, ink, gamma in GLYPH:
        cc_glyph(size, ink, gamma).save(path, "PNG", optimize=True)
        print(f"{path.name}: {size}x{size} glyph")
        if size == 105:
            # Keep the shipped @3x and the checked-in source byte-identical.
            (ART / "cc-glyph-source.png").write_bytes(path.read_bytes())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
