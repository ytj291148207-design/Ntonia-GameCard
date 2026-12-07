#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成控制中心模块图标：深灰圆角底 + 太阳（亮屏）/ 月牙（息屏）。"""

import math
from PIL import Image, ImageDraw

SS = 4                      # 超采样倍数
BASE = 192                  # 输出最高分辨率
S = BASE * SS

BG = (28, 28, 30, 255)      # #1C1C1E
SUN = (255, 179, 64, 255)   # #FFB340
MOON = (92, 124, 250, 255)  # #5C7CFA
WHITE = (255, 255, 255, 255)


def rounded_bg(size, radius):
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=BG)
    return img


def draw_sun(d, cx, cy, r):
    # 八条射线，圆头
    for i in range(8):
        ang = math.radians(i * 45)
        inner = r + 0.075 * S
        outer = r + 0.165 * S
        x1, y1 = cx + math.cos(ang) * inner, cy + math.sin(ang) * inner
        x2, y2 = cx + math.cos(ang) * outer, cy + math.sin(ang) * outer
        d.line((x1, y1, x2, y2), fill=SUN, width=int(0.052 * S))
        # 圆头
        for (x, y) in ((x1, y1), (x2, y2)):
            d.ellipse((x - 0.026 * S, y - 0.026 * S, x + 0.026 * S, y + 0.026 * S), fill=SUN)
    d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=SUN)


def draw_moon(d, cx, cy, r):
    # 大圆减去一个右上偏移的圆，得到月牙。缺口用底色填，而不是抠成透明，
    # 否则浅色背景上会露出一个白洞。
    d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=MOON)
    ox, oy = cx + 0.44 * r, cy - 0.44 * r
    d.ellipse((ox - r * 1.02, oy - r * 1.02, ox + r * 1.02, oy + r * 1.02), fill=BG)


def build():
    img = rounded_bg(S, int(0.225 * S))
    d = ImageDraw.Draw(img)
    draw_sun(d, 0.360 * S, 0.360 * S, 0.118 * S)
    # 直接画在底色上：月牙的缺口填底色，与背景自然融合。
    draw_moon(d, 0.690 * S, 0.700 * S, 0.132 * S)
    return img


def main():
    big = build()
    # 大小写各存一份：iOS 的 APFS 区分大小写，而 CCSupport / 系统取图标时
    # 有的走 CFBundleIconFile（Icon），有的直接拼 "icon.png"，两套都放才稳。
    for scale in (1, 2, 3):
        size = 64 * scale
        out = big.resize((size, size), Image.LANCZOS)
        suffix = "" if scale == 1 else f"@{scale}x"
        for stem in ("icon", "Icon"):
            name = f"{stem}{suffix}.png"
            out.save(f"/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/CCResources/{name}")
            print(name, size)
    big.resize((512, 512), Image.LANCZOS).save(
        "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/CCIconPreview.png")
    print("CCIconPreview.png 512")


if __name__ == "__main__":
    main()
