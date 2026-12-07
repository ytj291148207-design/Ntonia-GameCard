#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成控制中心模块的两套图：

- Icon.png  深灰圆角底 + 太阳 / 月牙，用在「设置 → 控制中心」的模块列表里；
- Logo.png  透明底，只有太阳 / 月牙，用在 1×1 格子里（不想要那块黑底）。
"""

import math

from PIL import Image, ImageDraw

SS = 4                      # 超采样倍数
BASE = 192                  # 输出最高分辨率
S = BASE * SS

BG = (28, 28, 30, 255)      # #1C1C1E
SUN = (255, 179, 64, 255)   # #FFB340
MOON = (92, 124, 250, 255)  # #5C7CFA

OUT = "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/CCResources"


def rounded_bg(size, radius):
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=BG)
    return img


def draw_sun(d, cx, cy, r, length):
    """八条射线，圆头。length 是射线从球心算起的最大半径（相对画布）。"""
    for i in range(8):
        ang = math.radians(i * 45)
        inner = cx * 0 + r + length * 0.45
        outer = r + length
        x1, y1 = cx + math.cos(ang) * inner, cy + math.sin(ang) * inner
        x2, y2 = cx + math.cos(ang) * outer, cy + math.sin(ang) * outer
        width = int(length * 0.30)
        d.line((x1, y1, x2, y2), fill=SUN, width=width)
        for (x, y) in ((x1, y1), (x2, y2)):
            d.ellipse((x - width / 2, y - width / 2, x + width / 2, y + width / 2), fill=SUN)
    d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=SUN)


def paste_moon(img, cx, cy, r):
    """月牙用 alpha 相减抠出来，透明底上才不会有底色块。"""
    mask = Image.new("L", img.size, 0)
    md = ImageDraw.Draw(mask)
    md.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    ox, oy = cx + 0.46 * r, cy - 0.46 * r
    md.ellipse((ox - r * 1.04, oy - r * 1.04, ox + r * 1.04, oy + r * 1.04), fill=0)
    solid = Image.new("RGBA", img.size, MOON)
    img.paste(solid, (0, 0), mask)


def build_icon():
    """列表图标：带深色圆角底，构图和之前一致。"""
    img = rounded_bg(S, int(0.225 * S))
    d = ImageDraw.Draw(img)
    draw_sun(d, 0.360 * S, 0.360 * S, 0.118 * S, 0.165 * S)
    # 缺口填底色：这块底本身是实心的，填底色等于抠掉。
    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    cx, cy, r = 0.690 * S, 0.700 * S, 0.132 * S
    md.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    ox, oy = cx + 0.44 * r, cy - 0.44 * r
    md.ellipse((ox - r * 1.02, oy - r * 1.02, ox + r * 1.02, oy + r * 1.02), fill=0)
    solid = Image.new("RGBA", (S, S), MOON)
    img.paste(solid, (0, 0), mask)
    return img


def build_logo():
    """格子里的纯 logo：透明底，图形放大到差不多铺满画布。"""
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # 射线别伸太长：315° 那条正对着月牙，长了会被月牙盖掉一截。
    draw_sun(d, 0.345 * S, 0.345 * S, 0.140 * S, 0.125 * S)
    paste_moon(img, 0.700 * S, 0.710 * S, 0.175 * S)
    return img


def build_settings_icon():
    """设置列表图标：29pt 下要看得清，图形比格子版再大一点点。"""
    img = rounded_bg(S, int(0.235 * S))
    d = ImageDraw.Draw(img)
    draw_sun(d, 0.350 * S, 0.340 * S, 0.128 * S, 0.168 * S)

    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    cx, cy, r = 0.705 * S, 0.700 * S, 0.163 * S
    md.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    ox, oy = cx + 0.33 * r, cy - 0.33 * r
    md.ellipse((ox - r * 0.98, oy - r * 0.98, ox + r * 0.98, oy + r * 0.98), fill=0)
    img.paste(Image.new("RGBA", (S, S), MOON), (0, 0), mask)
    return img


def emit(big, stem, base, scales=(1, 2, 3)):
    for scale in scales:
        size = base * scale
        suffix = "" if scale == 1 else f"@{scale}x"
        big.resize((size, size), Image.LANCZOS).save(f"{OUT}/{stem}{suffix}.png")
        print(f"{stem}{suffix}.png {size}")


def main():
    emit(build_icon(), "Icon", 64)
    emit(build_logo(), "Logo", 96)
    # 「设置 → 控制中心」列表里的 29pt 图标，必须叫 SettingsIcon 才会被取到。
    emit(build_settings_icon(), "SettingsIcon", 29)
    build_icon().resize((512, 512), Image.LANCZOS).save(
        "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/CCIconPreview.png")
    build_logo().resize((512, 512), Image.LANCZOS).save(
        "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/CCLogoPreview.png")
    build_settings_icon().resize((29, 29), Image.LANCZOS).resize((232, 232), Image.NEAREST).save(
        "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/CCSettingsIconPreview.png")
    print("previews 512 / settings 29px")


if __name__ == "__main__":
    main()
