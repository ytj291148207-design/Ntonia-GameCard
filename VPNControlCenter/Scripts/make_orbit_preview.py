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
TCX = TILE / 2
TCY = TILE / 2
GLYPH = 345.6 * SS
ORBIT = GLYPH * 0.272
GLOBE = GLYPH * 0.209
TAIL_WIDTH = GLYPH * 0.038
DOT = GLYPH * 0.049
HALO = int(GLYPH * 0.154)
REST = -0.84
SPAN = 2.20

INK = (16, 26, 44)
ACCENT = (40, 120, 255)
BRIGHT = (140, 199, 255)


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
    """on_t: 0=未连接，1=已连接。

    未连接：ControlCenterUIKit 的原生深色 platter；
    已连接：和“方向旋转锁”一样换成透白玻璃底。
    """
    tile = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    radius = int(TILE * 0.275)

    plate = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    pd = ImageDraw.Draw(plate)
    top = lerp((26, 40, 56), (253, 254, 255), on_t)
    bottom = lerp((18, 30, 44), (246, 250, 255), on_t)
    plate = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    grad = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    gd = ImageDraw.Draw(grad)
    for y in range(TILE):
        f = y / (TILE - 1)
        c = tuple(int(round(top[i] + (bottom[i] - top[i]) * f)) for i in range(3))
        gd.line([(0, y), (TILE, y)], fill=c + (int(228 + 17 * on_t),))
    mask = Image.new("L", (TILE, TILE), 0)
    ImageDraw.Draw(mask).rounded_rectangle((2, 2, TILE - 3, TILE - 3),
                                           radius=radius, fill=255)
    plate.paste(grad, (0, 0), mask)

    pd = ImageDraw.Draw(plate)
    border = lerp((255, 255, 255, 30), (10, 108, 255, 40), on_t)
    pd.rounded_rectangle((2, 2, TILE - 3, TILE - 3), radius=radius,
                         outline=tuple(int(v) for v in border), width=2)
    tile = Image.alpha_composite(tile, plate)

    glyph = Image.new("RGBA", (TILE, TILE), (0, 0, 0, 0))
    d = ImageDraw.Draw(glyph)

    # 地球：未连接白色 → 已连接饱和蓝（白底上要够深）
    globe = lerp((255, 255, 255), (10, 102, 250), on_t)
    gw = max(2, int(round(GLYPH * 0.028)))
    d.ellipse((TCX - GLOBE, TCY - GLOBE, TCX + GLOBE, TCY + GLOBE),
              fill=globe + (int(26 * on_t),), outline=globe + (255,), width=gw)
    mw = GLOBE * 0.86
    d.ellipse((TCX - mw / 2, TCY - GLOBE, TCX + mw / 2, TCY + GLOBE),
              outline=globe + (255,), width=gw)
    eh = GLOBE * 0.76
    d.ellipse((TCX - GLOBE, TCY - eh / 2, TCX + GLOBE, TCY + eh / 2),
              outline=globe + (255,), width=gw)

    # B 方案：外圈细环常驻，未连接白 0.36 → 已连接蓝 0.52
    ring = globe
    ring_a = int(255 * (0.36 + 0.16 * on_t))
    tw = max(1, int(round(GLYPH * 0.0115)))
    d.ellipse((TCX - ORBIT, TCY - ORBIT, TCX + ORBIT, TCY + ORBIT),
              outline=ring + (ring_a,), width=tw)
    return Image.alpha_composite(tile, glyph)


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
                a = 158 * (1 - dist / 0.42) ** 1.4 + 46
            else:
                a = 46 * (1 - (dist - 0.42) / 0.58) ** 2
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
        p0 = (TCX + ORBIT * math.cos(a0), TCY + ORBIT * math.sin(a0))
        p1 = (TCX + ORBIT * math.cos(a1), TCY + ORBIT * math.sin(a1))
        if f1 < 0.18:
            af = 0.30 * (f1 / 0.18)
        elif f1 < 0.62:
            af = 0.30 + 0.55 * (f1 - 0.18) / 0.44
        else:
            af = 0.85 + 0.15 * (f1 - 0.62) / 0.38
        alpha = int(255 * af)
        color = lerp(ACCENT, BRIGHT, f1)
        t0 = TAIL_WIDTH * (f0 ** 0.95)
        t1 = TAIL_WIDTH * (f1 ** 0.95)
        width = max(1, int(round((t0 + t1) / 2)))
        d.line([p0, p1], fill=rgba(color, alpha), width=width)
        r = width / 2
        d.ellipse((p1[0] - r, p1[1] - r, p1[0] + r, p1[1] + r), fill=rgba(color, alpha))

    # 很轻的尾巴柔光
    soft = layer.filter(ImageFilter.GaussianBlur(7))
    soft.putalpha(soft.getchannel("A").point(lambda v: int(v * 0.16)))
    layer = Image.alpha_composite(soft, layer)

    head = (TCX + ORBIT * math.cos(angle), TCY + ORBIT * math.sin(angle))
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
    scale = 1 + 0.72 * (1 - (1 - progress) ** 3)
    alpha = 0.52 * (1 - progress) ** 1.5
    r = (GLOBE + GLYPH * 0.036 * 0.9) * scale
    d.ellipse((TCX - r, TCY - r, TCX + r, TCY + r),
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
            comet_opacity = 1.0
        else:
            # 连上后收起彗星，只留地球 + 细环（B 方案）
            angle = target
            comet_opacity = max(0.0, 1.0 - (t - 3.0) / 0.35)

    tile = tile_base(on_t)
    tile = draw_comet(tile, angle, comet_opacity)
    if 2.2 <= t <= 2.82:
        tile = draw_pulse(tile, (t - 2.2) / 0.62)

    # 阴影
    shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.rounded_rectangle((TILE_X + 8, TILE_Y + 18, TILE_X + TILE + 8, TILE_Y + TILE + 18),
                         radius=int(TILE * 0.275), fill=(0, 0, 0, 130))
    shadow = shadow.filter(ImageFilter.GaussianBlur(26))
    canvas = Image.alpha_composite(canvas, shadow)
    canvas.alpha_composite(tile, (TILE_X, TILE_Y))

    # 字幕
    out = canvas.resize((OUT, OUT), Image.Resampling.LANCZOS)
    d = ImageDraw.Draw(out)
    font = ImageFont.truetype("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", 19, index=0)
    text = "线框地球 · 外圈细环 · 连接中彗星"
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
