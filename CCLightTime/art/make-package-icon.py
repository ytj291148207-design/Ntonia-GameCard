#!/usr/bin/env python3
"""Build the store-style package icon from art/icon-master.png.

The glyph itself is the same thin-line "clock + lock" artwork used for the
Control Center tile; this script only dresses it as an app icon so the package
detail page and repo listing match the module.
"""
import pathlib
import sys

from PIL import Image, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
MASTER = ROOT / "art" / "icon-master.png"

SS = 4               # supersampling factor for shapes
SIZE = 512
RADIUS = 0.2237      # iOS squircle-ish corner ratio
TOP = (0x24, 0x3A, 0x52)
BOTTOM = (0x0E, 0x17, 0x21)
GLYPH_RATIO = 0.64   # glyph height relative to canvas


def squircle_mask(size):
    px = size * SS
    m = Image.new("L", (px, px), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle([0, 0, px - 1, px - 1], radius=RADIUS * px, fill=255)
    return m.resize((size, size), Image.LANCZOS)


def gradient(size):
    img = Image.new("RGB", (size, size))
    px = img.load()
    for y in range(size):
        t = y / (size - 1)
        row = tuple(int(round(TOP[i] + (BOTTOM[i] - TOP[i]) * t)) for i in range(3))
        for x in range(size):
            px[x, y] = row
    return img


def main():
    master = Image.open(MASTER).convert("RGBA")
    alpha_master = master.split()[3]
    bbox = alpha_master.getbbox()
    glyph_src = alpha_master.crop(bbox)

    canvas = gradient(SIZE).convert("RGBA")
    canvas.putalpha(squircle_mask(SIZE))

    # faint inner edge so the icon does not melt into dark backgrounds
    edge = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    d = ImageDraw.Draw(edge)
    d.rounded_rectangle([3, 3, SIZE - 4, SIZE - 4], radius=int(RADIUS * SIZE) - 3,
                        outline=(255, 255, 255, 26), width=3)
    canvas = Image.alpha_composite(canvas, edge)

    target = int(round(SIZE * GLYPH_RATIO))
    w = int(round(glyph_src.width * target / glyph_src.height))
    glyph = glyph_src.resize((w, target), Image.LANCZOS)
    glyph = glyph.point([int(round(v ** 0.94)) for v in range(256)])
    # thin strokes vanish when a store downsizes to 60-80 px, so thicken slightly
    glyph = glyph.filter(ImageFilter.MaxFilter(3))

    white = Image.new("RGBA", glyph.size, (255, 255, 255, 255))
    white.putalpha(glyph)

    shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    shadow.paste(Image.new("RGBA", glyph.size, (0, 0, 0, 255)), ((SIZE - w) // 2, (SIZE - target) // 2 + 6),
                 glyph.point([int(v * 0.5) for v in range(256)]))
    shadow = shadow.filter(ImageFilter.GaussianBlur(10))

    canvas = Image.alpha_composite(canvas, shadow)
    canvas.paste(white, ((SIZE - w) // 2, (SIZE - target) // 2), white)

    out = ROOT / "art"
    canvas.save(out / "package-icon-512.png", "PNG", optimize=True)
    canvas.save(out / "CydiaIcon.png", "PNG", optimize=True)
    for s in (256, 128, 64):
        canvas.resize((s, s), Image.LANCZOS).save(out / f"package-icon-{s}.png", "PNG", optimize=True)
    print("wrote", out / "package-icon-512.png")
    return 0


if __name__ == "__main__":
    sys.exit(main())
