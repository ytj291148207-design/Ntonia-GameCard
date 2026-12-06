#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成轨道动效预览（仅设计预览，不是 App 实际截图）。"""
import math
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = 720
SS = 2
W = OUT * SS
TILE = 480 * SS
TILE_X = (W - TILE) // 2
TILE_Y = 50 * SS
CX = TILE_X + TILE / 2
CY = TILE_Y + TILE / 2
GLYPH = 345.6 * SS
ORBIT = GLYPH * 0.385
GLOBE = GLYPH * 0.205
TAIL_WIDTH = GLYPH * 0.052
DOT = GLYPH * 0.072
HALO = int(GLYPH * 0.32)
REST = -0.84
SPAN = 2.20

INK = (16, 26, 44)
ACCENT = (10, 108, 255)
BRIGHT = (84, 168, 255)


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(len(a)))


def rgba(color, alpha):
    return (color[0], color[1], color[2], int(alpha))


def over(color, alpha, bg=(252, 254, 255)):
    """把半透明色合到浅色底上，得到不透明 RGB；PIL 直接画 RGBA 会覆盖而不是混合。"""
    return tuple(int(round(color[i] * alpha + bg[i] * (1 - alpha))) for i in range(3))


def background():
    y, x = np.mgrid[0:W, 0:W].astype(np.float32) / W
    t = np.clip(0.55 * y + 0.15 * x, 0, 1)[..., None]
    base = np.array([9, 15, 28], dtype=np.float32) + (
        np.array([3, 6, 13], dtype=np.float32) - np.array([9, 15, 28], dtype=np.float32)) * t

    def glow(cx, cy, r, color, strength):
        d = np.sqrt((x - cx) ** 2 + (y - cy) ** 2)
        return np.exp(-(d / r) ** 2)[..., None] * np.array(color, dtype=np.float32) * strength

    base += glow(0.18, 0.10, 0.52, (26, 82, 200), 0.32)
    base += glow(0.92, 0.94, 0.45, (60, 40, 140), 0.22)
    base = np.clip(base, 0, 255).astype(np.uint8)
    img = Image.fromarray(base, "RGB").convert("RGBA")

    # 细颗粒
    rng = np.random.default_rng(7)
    noise = rng.integers(0, 255, (W // 3, W // 3), dtype=np.uint8)
    n = Image.fromarray(noise, "L").resize((W, W), Image.Resampling.BILINEAR)
    grain = Image.new("RGBA", (W, W), (255, 255, 255, 0))
    grain.putalpha(n.point(lambda v: int(v * 0.025)))
    return Image.alpha_composite(img, grain)


def tile_base(on_t):
    """on_t: 0=未连接，1=已连接。返回带透明圆角的 tile。"""
    tile = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    radius = int(TILE * 0.265)

    # 背景渐变
    grad = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    bottom = lerp((241, 245, 251), (234, 243, 255), on_t)
    for i in range(TILE):
        f = i / (TILE - 1)
        c = lerp((255, 255, 255), bottom, f)
        ImageDraw.Draw(grad).line([(0, i), (TILE, i)], fill=c + (255,))
    mask = Image.new("L", (TILE, TILE), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, TILE - 1, TILE - 1), radius=radius, fill=255)
    tile.paste(grad, (0, 0), mask)

    d = ImageDraw.Draw(tile)
    # 边框
    border = over(lerp(INK, ACCENT, on_t), 0.06 + 0.09 * on_t)
    d.rounded_rectangle((1, 1, TILE - 2, TILE - 2), radius=radius, outline=border, width=2)

    # 轨道底环
    track = over(lerp(INK, ACCENT, on_t), 0.08 + 0.04 * on_t)
    tw = max(2, int(round(GLYPH * 0.022)))
    d.ellipse((CX - ORBIT, CY - ORBIT, CX + ORBIT, CY + ORBIT), outline=track, width=tw)

    # 地球
    globe_stroke = over(lerp(INK, ACCENT, on_t), 0.82 + 0.18 * on_t)
    globe_fill = over(ACCENT, 0.085 * on_t)
    gw = max(2, int(round(GLYPH * 0.036)))
    d.ellipse((CX - GLOBE, CY - GLOBE, CX + GLOBE, CY + GLOBE),
              fill=globe_fill, outline=globe_stroke, width=gw)
    mw = GLOBE * 0.86
    d.ellipse((CX - mw / 2, CY - GLOBE, CX + mw / 2, CY + GLOBE),
              outline=globe_stroke, width=gw)
    eh = GLOBE * 0.76
    d.ellipse((CX - GLOBE, CY - eh / 2, CX + GLOBE, CY + eh / 2),
              outline=globe_stroke, width=gw)
    return tile


def halo_image():
    img = Image.new("RGBA", (HALO, HALO), (0, 0, 0, 0))
    px = img.load()
    c = HALO / 2
    for yy in range(HALO):
        for xx in range(HALO):
            dist = math.hypot(xx - c, yy - c) / c
            if dist >= 1:
                continue
            if dist < 0.42:
                a = 190 * (1 - dist / 0.42) ** 1.4 + 54
            else:
                a = 54 * (1 - (dist - 0.42) / 0.58) ** 2
            px[xx, yy] = (BRIGHT[0], BRIGHT[1], BRIGHT[2], int(a))
    return img.filter(ImageFilter.GaussianBlur(2))


HALO_IMG = halo_image()


def draw_comet(tile, angle, opacity):
    layer = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    n = 72
    for i in range(n):
        f0, f1 = i / n, (i + 1) / n
        a0 = angle - SPAN * (1 - f0)
        a1 = angle - SPAN * (1 - f1)
        p0 = (CX + ORBIT * math.cos(a0), CY + ORBIT * math.sin(a0))
        p1 = (CX + ORBIT * math.cos(a1), CY + ORBIT * math.sin(a1))
        alpha = int(255 * (0.06 + 0.94 * (f1 ** 1.25)))
        color = lerp(ACCENT, BRIGHT, f1)
        t0 = TAIL_WIDTH * (f0 ** 1.35)
        t1 = TAIL_WIDTH * (f1 ** 1.35)
        width = max(1, int(round((t0 + t1) / 2)))
        d.line([p0, p1], fill=rgba(color, alpha), width=width)
        r = width / 2
        d.ellipse((p1[0] - r, p1[1] - r, p1[0] + r, p1[1] + r), fill=rgba(color, alpha))

    # 很轻的尾巴柔光
    soft = layer.filter(ImageFilter.GaussianBlur(7))
    soft.putalpha(soft.getchannel("A").point(lambda v: int(v * 0.16)))
    layer = Image.alpha_composite(soft, layer)

    head = (CX + ORBIT * math.cos(angle), CY + ORBIT * math.sin(angle))
    halo_pos = (int(head[0] - HALO / 2), int(head[1] - HALO / 2))
    layer.alpha_composite(HALO_IMG, halo_pos)
    d = ImageDraw.Draw(layer)
    r = DOT / 2
    d.ellipse((head[0] - r, head[1] - r, head[0] + r, head[1] + r), fill=BRIGHT + (255,))
    r2 = DOT * 0.22
    d.ellipse((head[0] - r2, head[1] - r2, head[0] + r2, head[1] + r2), fill=(255, 255, 255, 255))

    if opacity < 1:
        layer.putalpha(layer.getchannel("A").point(lambda v: int(v * opacity)))
    return Image.alpha_composite(tile, layer)


def draw_pulse(tile, progress):
    if progress < 0 or progress > 1:
        return tile
    layer = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    scale = 1 + 0.30 * (1 - (1 - progress) ** 3)
    alpha = 0.55 * (1 - progress) ** 1.5
    r = ORBIT * scale
    d.ellipse((CX - r, CY - r, CX + r, CY + r),
              outline=rgba(BRIGHT, 255 * alpha), width=max(2, int(round(GLYPH * 0.010))))
    return Image.alpha_composite(tile, layer)


def ease_out_cubic(t):
    return 1 - (1 - t) ** 3


def smoothstep(a, b, x):
    t = max(0.0, min(1.0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)


def frame(t, bg):
    rest = REST
    canvas = bg.copy()

    # 时间线
    if t < 1.0:
        on_t, comet_opacity, angle = 0.0, 0.0, rest
    elif t < 2.2:
        on_t, comet_opacity = 0.0, 1.0
        angle = rest + 2 * math.pi * ((t - 1.0) / 1.05)
    else:
        on_t = smoothstep(2.2, 2.5, t)
        start = rest + 2 * math.pi * ((2.2 - 1.0) / 1.05)
        target = rest + 2 * math.pi * math.ceil((start - rest + 0.15) / (2 * math.pi))
        if t < 3.0:
            p = (t - 2.2) / 0.8
            angle = start + (target - start) * ease_out_cubic(min(1.0, p))
        else:
            angle = rest + 2 * math.pi * ((t - 3.0) / 18.0)
        comet_opacity = 1.0

    tile = tile_base(on_t)
    tile = draw_comet(tile, angle, comet_opacity)
    if 2.2 <= t <= 2.92:
        tile = draw_pulse(tile, (t - 2.2) / 0.72)

    # 阴影
    shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.rounded_rectangle((TILE_X + 8, TILE_Y + 18, TILE_X + TILE + 8, TILE_Y + TILE + 18),
                         radius=int(TILE * 0.265), fill=(0, 0, 0, 120))
    shadow = shadow.filter(ImageFilter.GaussianBlur(26))
    canvas = Image.alpha_composite(canvas, shadow)
    canvas.alpha_composite(tile, (TILE_X, TILE_Y))

    # 字幕
    out = canvas.resize((OUT, OUT), Image.Resampling.LANCZOS)
    d = ImageDraw.Draw(out)
    font = ImageFont.truetype("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", 19, index=0)
    text = "彗星拖尾 · 头部柔光 · 成功涟漪"
    box = d.textbbox((0, 0), text, font=font)
    d.text(((OUT - (box[2] - box[0])) / 2, 640), text, font=font, fill=(139, 160, 186, 255))
    return out


def main():
    outdir = "/tmp/orbit_frames"
    os.makedirs(outdir, exist_ok=True)
    bg = background()
    fps = 30
    duration = 6.0
    for i in range(int(fps * duration)):
        frame(i / fps, bg).save(os.path.join(outdir, "%04d.png" % i))
    print("frames", int(fps * duration))


if __name__ == "__main__":
    main()
