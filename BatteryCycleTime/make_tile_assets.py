#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 4.5 磁贴的太阳 / 月牙两个独立资源：

- TileSun.png（@2x/@3x）：经典亮度太阳（圆形中心 + 8 条三角形尖角射线），
  白色、透明底；图形以画布中心完全对称，旋转时绕自身中心。
- TileMoon.png（@2x/@3x）：白色月牙，形状取自 LogoColor@3x.png 的月牙，
  透明底；裁切时保持「满圆」的圆心在裁切框中心。

两者都裁到紧贴内容（正方形），UIImageView 用 scaleAspectFit 显示，
最终显示尺寸由 BCCPanel.m 里的 frame 决定，与这里的 base 无关。
"""

import math
import os

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "CCResources")

WHITE = (255, 255, 255, 255)


def draw_sun(size):
    """在 size×size 画布上画经典亮度太阳，返回 RGBA（透明底白色图形）。"""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    cx = cy = size / 2.0
    r_core = size * 0.255      # 中心圆半径
    r_outer = size * 0.47      # 射线尖端半径
    spread = math.radians(12.5)  # 每条射线半张角（8 条 × 45° 间隔）
    for i in range(8):
        ang = math.radians(i * 45)
        apex = (cx + r_outer * math.cos(ang), cy + r_outer * math.sin(ang))
        base1 = (cx + r_core * 1.03 * math.cos(ang - spread),
                 cy + r_core * 1.03 * math.sin(ang - spread))
        base2 = (cx + r_core * 1.03 * math.cos(ang + spread),
                 cy + r_core * 1.03 * math.sin(ang + spread))
        d.polygon([apex, base1, base2], fill=WHITE)
    d.ellipse((cx - r_core, cy - r_core, cx + r_core, cy + r_core), fill=WHITE)
    return img


def extract_moon(src):
    """从 LogoColor@3x.png 里抠出月牙（蓝色主导），白色化后返回 RGBA。"""
    color = Image.open(src).convert("RGBA")
    S = color.size[0]
    mask = Image.new("L", color.size, 0)
    cp = color.load()
    mp = mask.load()
    for y in range(S):
        for x in range(S):
            r, g, b, a = cp[x, y]
            if a > 40 and b > 140 and (b - r) > 55:
                mp[x, y] = a
    white = Image.new("RGBA", color.size, WHITE)
    white.putalpha(mask)
    return white


def crop_square(img, pad=1):
    """裁到紧贴内容并补成正方形，中心 = 原内容包围盒中心（太阳/月牙都对称）。"""
    bbox = img.getbbox()
    if bbox is None:
        return img
    l, t, r, b = bbox
    w = r - l
    h = b - t
    side = max(w, h) + pad * 2
    cx = (l + r) / 2.0
    cy = (t + b) / 2.0
    nl = int(round(cx - side / 2.0))
    nt = int(round(cy - side / 2.0))
    nl = max(0, min(nl, img.size[0] - side))
    nt = max(0, min(nt, img.size[1] - side))
    return img.crop((nl, nt, nl + side, nt + side))


def emit(img, stem, base_pt):
    for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
        size = base_pt * scale
        img.resize((size, size), Image.LANCZOS).save(f"{OUT}/{stem}{suffix}.png")
        print(f"{stem}{suffix}.png {size}x{size}")


def main():
    sun = crop_square(draw_sun(384))
    emit(sun, "TileSun", 48)

    moon = crop_square(extract_moon(os.path.join(OUT, "LogoColor@3x.png")))
    emit(moon, "TileMoon", 24)

    # 生成一张 3x 预览（太阳 + 月牙按 38pt 磁贴比例拼一起）方便核对。
    preview = Image.new("RGBA", (288, 288), (0, 0, 0, 0))
    k = 288.0 / 38.0
    sun_view = sun.resize((int(round(20.14 * k)),) * 2, Image.LANCZOS)
    moon_view = moon.resize((int(round(13.3 * k)),) * 2, Image.LANCZOS)
    sun_c = (13.11 * k, 13.11 * k)
    moon_c = (26.6 * k, 26.98 * k)
    preview.alpha_composite(sun_view, (int(sun_c[0] - sun_view.size[0] / 2),
                                       int(sun_c[1] - sun_view.size[1] / 2)))
    preview.alpha_composite(moon_view, (int(moon_c[0] - moon_view.size[0] / 2),
                                        int(moon_c[1] - moon_view.size[1] / 2)))
    preview_path = os.path.join(HERE, "tile_preview_45.png")
    preview.resize((114, 114), Image.LANCZOS).save(preview_path)
    print("preview ->", preview_path)


if __name__ == "__main__":
    main()
