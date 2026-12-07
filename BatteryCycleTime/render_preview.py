#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把控制中心模块的 1×1 收起态和展开态按 1:1 画成排版预览。

不是真机截图，是按 BCCPanel.m 里的字号 / 间距 / 颜色复刻的排版稿。
4.24.7 起不再自己铺深色卡：底板仍用系统毛玻璃（随深浅色变），
文字统一纯白 + 一圈细黑描边，浅色毛玻璃上也清楚。
"""

import math
import os

from PIL import Image, ImageDraw, ImageFont

S = 3  # 超采样
FONT_CN = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_CN_MED = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_CN_BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
FONT_MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"

HERE = os.path.dirname(os.path.abspath(__file__))

WHITE = (255, 255, 255, 255)
WHITE_2 = (255, 255, 255, 230)
WHITE_3 = (255, 255, 255, 178)
STROKE = (0, 0, 0, 118)
ORANGE = (255, 168, 33, 255)
BLUE = (82, 135, 255, 255)

THEMES = {
    "dark": dict(
        bg=(22, 22, 24),
        bg2=(44, 44, 48),
        platter=(50, 50, 54, 214),
        label=WHITE,
        secondary=WHITE_2,
        tertiary=WHITE_3,
    ),
    "light": dict(
        bg=(203, 207, 216),
        bg2=(240, 241, 245),
        # 系统在浅色模式给的是一块很浅的灰白毛玻璃——正是上一版「蒙蒙的」的来源
        platter=(246, 246, 249, 232),
        label=WHITE,
        secondary=WHITE_2,
        tertiary=WHITE_3,
    ),
}


def font(path, size):
    return ImageFont.truetype(path, max(1, int(size * S)))


def px(v):
    return v * S


def rounded(d, box, radius, fill):
    d.rounded_rectangle([px(v) for v in box], radius=px(radius), fill=fill)


def rounded_layer(img, box, radius, fill):
    """半透明圆角块：必须单独成层再 alpha 合成，直接画会覆盖而不是叠加。"""
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    ld = ImageDraw.Draw(layer)
    ld.rounded_rectangle([px(v) for v in box], radius=px(radius), fill=fill)
    img.alpha_composite(layer)


def text(d, xy, s, f, fill, anchor="la", stroke=STROKE, sw=0.0):
    """纯白实心字：底板已经暗化过，不需要描边。"""
    d.text((px(xy[0]), px(xy[1])), s, font=f, fill=fill, anchor=anchor)


def center_text(d, cx, top, s, f, fill):
    box = d.textbbox((0, 0), s, font=f)
    text(d, (cx, top - box[1] / S), s, f, fill, anchor="ma")


def sun(d, cx, cy, r, color):
    for i in range(8):
        ang = math.radians(i * 45)
        x1, y1 = cx + math.cos(ang) * r * 1.42, cy + math.sin(ang) * r * 1.42
        x2, y2 = cx + math.cos(ang) * r * 1.92, cy + math.sin(ang) * r * 1.92
        d.line([px(x1), px(y1), px(x2), px(y2)], fill=color, width=int(px(r * 0.30)))
        for (x, y) in ((x1, y1), (x2, y2)):
            d.ellipse([px(x - r * 0.15), px(y - r * 0.15), px(x + r * 0.15), px(y + r * 0.15)], fill=color)
    d.ellipse([px(cx - r), px(cy - r), px(cx + r), px(cy + r)], fill=color)


def moon(img, cx, cy, r, color):
    layer = Image.new("L", img.size, 0)
    ld = ImageDraw.Draw(layer)
    ld.ellipse([px(cx - r), px(cy - r), px(cx + r), px(cy + r)], fill=255)
    ld.ellipse([px(cx - r + r * 0.58), px(cy - r - r * 0.58),
                px(cx + r + r * 0.58), px(cy + r - r * 0.58)], fill=0)
    solid = Image.new("RGBA", img.size, color)
    img.paste(solid, (0, 0), layer)


def clock(d, cx, cy, r, color):
    d.ellipse([px(cx - r), px(cy - r), px(cx + r), px(cy + r)],
              outline=color, width=int(px(r * 0.28)))
    d.line([px(cx), px(cy), px(cx), px(cy - r * 0.62)], fill=color, width=int(px(r * 0.24)))
    d.line([px(cx), px(cy), px(cx + r * 0.55), px(cy)], fill=color, width=int(px(r * 0.24)))


def paste_logo(img, cx, top, side=42.0):
    icon = Image.open(os.path.join(HERE, "CCResources", "Logo@3x.png")).convert("RGBA")
    icon = icon.resize((int(px(side)), int(px(side))), Image.LANCZOS)
    img.paste(icon, (int(px(cx - side / 2)), int(px(top))), icon)


def compact(img, d, ox, oy, t):
    side = 75.0
    rounded_layer(img, (ox, oy, ox + side, oy + side), 18, t["platter"])
    paste_logo(img, ox + side / 2, oy + (side - 42) / 2, 42)


def expanded(img, d, ox, oy, t):
    # 真机实测：CC 给的展开高度约 163pt，宽度约 349pt。
    w, h = 349.0, 163.0
    rounded(d, (ox, oy, ox + w, oy + h), 26, t["platter"])
    # 叠 45% 黑：只压暗，不盖住毛玻璃的模糊
    rounded_layer(img, (ox, oy, ox + w, oy + h), 26, (0, 0, 0, 133))

    pad = 15.0
    footer_h = 12.0
    footer_y = h - 12.0 - footer_h
    bar_h = 12.0
    bar_y = footer_y - 10.0 - bar_h

    title_y = 13.0
    title_h = 17.0
    text(d, (ox + pad, oy + title_y), "本轮续航", font(FONT_CN_BOLD, 13.5), WHITE)
    st = "已结束"
    fs = font(FONT_CN_MED, 11.5)
    tw = d.textbbox((0, 0), st, font=fs)[2] / S
    text(d, (ox + w - pad, oy + title_y + 1), st, fs, WHITE_2, anchor="ra")
    dotx = ox + w - pad - tw - 11
    dcy = oy + title_y + title_h / 2
    d.ellipse([px(dotx - 3), px(dcy - 3), px(dotx + 3), px(dcy + 3)], fill=(160, 160, 165, 255))

    region_top = title_y + title_h + 6.0
    region_bottom = bar_y - 6.0
    region_h = region_bottom - region_top

    gap = 8.0
    colw = (w - pad * 2 - gap * 2) / 3
    v_size, p_size = 20.0, 11.5
    v_h, p_h = v_size + 7.0, p_size + 5.0
    icon = min(26.0, region_h - v_h - p_h - 3.0)
    stack_h = icon + 3.0 + v_h + p_h
    stack_y = region_top + max((region_h - stack_h) / 2.0, 0)

    cols = [
        ("sun", "2:32:41", "23%", ORANGE),
        ("moon", "8:32:41", "77%", BLUE),
        ("clock", "11:05:23", "电量 54%", WHITE_2),
    ]
    for i, (kind, value, pct, tint) in enumerate(cols):
        cx = ox + pad + i * (colw + gap)
        ccx = cx + colw / 2
        icy = oy + stack_y + icon / 2
        if kind == "sun":
            sun(d, ccx, icy, icon * 0.20, tint)
        elif kind == "moon":
            moon(img, ccx, icy, icon * 0.27, tint)
        else:
            clock(d, ccx, icy, icon * 0.30, tint)

        center_text(d, ccx, oy + stack_y + icon + 3, value, font(FONT_MONO, v_size), WHITE)
        center_text(d, ccx, oy + stack_y + icon + 3 + v_h, pct, font(FONT_CN_MED, p_size), WHITE_2)

    bx = ox + pad
    bw = w - pad * 2
    by = oy + bar_y
    onw = bw * 0.23
    rounded(d, (bx, by, bx + onw - 1.5, by + bar_h), bar_h / 2, ORANGE)
    rounded(d, (bx + onw + 1.5, by, bx + bw, by + bar_h), bar_h / 2, BLUE)

    text(d, (ox + pad, oy + footer_y), "12月7日 08:29 – 19:34",
         font(FONT_CN, 10.5), WHITE_3)


def build(theme_name):
    t = THEMES[theme_name]
    W, H = 540.0, 300.0
    img = Image.new("RGBA", (int(px(W)), int(px(H))), t["bg"])
    d = ImageDraw.Draw(img)

    for i in range(int(px(H))):
        k = i / px(H)
        c = tuple(int(t["bg"][j] * (0.62 + 0.38 * k) + t["bg2"][j] * (0.38 - 0.38 * k)) for j in range(3))
        d.line([0, i, int(px(W)), i], fill=c + (255,))

    d.ellipse([px(-70), px(-90), px(200), px(180)], fill=t["bg2"] + (90,))
    d.ellipse([px(330), px(220), px(700), px(600)], fill=t["bg2"] + (70,))

    label_font = font(FONT_CN_MED, 10)
    text(d, (28, 22), "1×1 收起", label_font, t["tertiary"], stroke=(0, 0, 0, 0), sw=0)
    text(d, (128, 22), "单击展开（系统毛玻璃底板轻暗化 + 纯白字）", label_font, t["tertiary"],
         stroke=(0, 0, 0, 0), sw=0)

    compact(img, d, 28, 44, t)
    expanded(img, d, 128, 44, t)

    img.convert("RGB").save(os.path.join(HERE, f"cc_preview_{theme_name}.png"), quality=95)
    print("cc_preview_%s.png" % theme_name)


if __name__ == "__main__":
    build("dark")
    build("light")
