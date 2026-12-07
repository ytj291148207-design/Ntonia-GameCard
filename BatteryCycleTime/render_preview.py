#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把控制中心模块的 1×1 收起态和展开态按 1:1 画成排版预览。

不是真机截图，是按 BCCPanel.m 里的字号 / 间距 / 颜色复刻的排版稿，
用来确认 1×1 里 26pt 图标 + 15pt 时长 + 4pt 条是否挤得下，
以及展开态在浅色底上的对比度。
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

THEMES = {
    "dark": dict(
        bg=(22, 22, 24),
        bg2=(38, 38, 42),
        platter=(48, 48, 52, 205),
        label=(255, 255, 255),
        secondary=(209, 209, 209),
        tertiary=(163, 163, 163),
        track=(255, 255, 255, 46),
        orange=(255, 176, 61),
        blue=(92, 130, 250),
        green=(52, 199, 89),
    ),
    "light": dict(
        bg=(214, 216, 222),
        bg2=(236, 237, 241),
        platter=(250, 250, 252, 235),
        label=(12, 12, 14),
        secondary=(71, 71, 71),
        tertiary=(102, 102, 102),
        track=(140, 140, 140, 66),
        orange=(222, 143, 10),
        blue=(43, 79, 219),
        green=(36, 176, 76),
    ),
}


def font(path, size):
    return ImageFont.truetype(path, max(1, int(size * S)))


def px(v):
    return v * S


def rounded(d, box, radius, fill):
    d.rounded_rectangle([px(v) for v in box], radius=px(radius), fill=fill)


def text(d, xy, s, f, fill, anchor="la"):
    d.text((px(xy[0]), px(xy[1])), s, font=f, fill=fill, anchor=anchor)


def center_text(d, cx, top, s, f, fill):
    box = d.textbbox((0, 0), s, font=f)
    d.text((px(cx), px(top) - box[1]), s, font=f, fill=fill, anchor="ma")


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
    d.ellipse([px(cx - r), px(cy - r), px(cx + r), px(cy + r)], outline=color, width=int(px(r * 0.30)))
    d.line([px(cx), px(cy), px(cx), px(cy - r * 0.62)], fill=color, width=int(px(r * 0.26)))
    d.line([px(cx), px(cy), px(cx + r * 0.55), px(cy)], fill=color, width=int(px(r * 0.26)))


def paste_icon(img, cx, top, side=28.0):
    icon = Image.open(os.path.join(HERE, "CCResources", "Icon@3x.png")).convert("RGBA")
    icon = icon.resize((int(px(side)), int(px(side))), Image.LANCZOS)
    img.paste(icon, (int(px(cx - side / 2)), int(px(top))), icon)


def compact(img, d, ox, oy, t):
    side = 75.0
    rounded(d, (ox, oy, ox + side, oy + side), 18, t["platter"])

    paste_icon(img, ox + side / 2, oy + 8.5)
    center_text(d, ox + side / 2, oy + 40.5, "1:34", font(FONT_MONO, 15), t["label"])

    barw, barh = 48.0, 4.0
    bx = ox + (side - barw) / 2
    by = oy + 60.0
    rounded(d, (bx, by, bx + barw, by + barh), 2, t["track"])
    onw = barw * 0.16

    # 两段都各自圆角，靠右的那段右侧要跟着轨道圆角走
    rounded(d, (bx, by, bx + onw, by + barh), 2, t["orange"])
    rounded(d, (bx + onw, by, bx + barw, by + barh), 2, t["blue"])


def expanded(img, d, ox, oy, t):
    w, h = 354.0, 190.0
    rounded(d, (ox, oy, ox + w, oy + h), 26, t["platter"])
    pad = 16.0

    # 标题行
    text(d, (ox + pad, oy + 15), "本轮续航", font(FONT_CN_BOLD, 13), t["label"])
    st = "进行中"
    fs = font(FONT_CN_MED, 11)
    tw = d.textbbox((0, 0), st, font=fs)[2] / S
    text(d, (ox + w - pad, oy + 16), st, fs, t["secondary"], anchor="ra")
    dotx = ox + w - pad - tw - 9
    d.ellipse([px(dotx - 3), px(oy + 21), px(dotx + 3), px(oy + 27)], fill=t["green"])

    # 三列：图标 / 时长 / 百分比
    gap = 8.0
    colw = (w - pad * 2 - gap * 2) / 3
    cols = [
        ("sun", "1:34:42", "16%", t["orange"]),
        ("moon", "8:23:48", "84%", t["blue"]),
        ("clock", "9:58:30", "电量 73%", t["tertiary"]),
    ]
    for i, (kind, value, pct, tint) in enumerate(cols):
        cx = ox + pad + i * (colw + gap)
        ccx = cx + colw / 2
        if kind == "sun":
            sun(d, ccx, oy + 52.5, 3.6, tint)
        elif kind == "moon":
            moon(img, ccx, oy + 52.5, 5.2, tint)
        else:
            clock(d, ccx, oy + 52.5, 6.0, tint)

        center_text(d, ccx, oy + 68, value, font(FONT_MONO, 20), t["label"])
        center_text(d, ccx, oy + 68 + 32 + 2, pct, font(FONT_CN_MED, 10.5), t["tertiary"])

    # 通栏双色条：两段胶囊，中间留 3pt 缝
    barh = 8.0
    by = oy + h - 15 - 13 - 11 - barh
    bx = ox + pad
    bw = w - pad * 2
    onw = bw * 0.16
    rounded(d, (bx, by, bx + onw - 1.5, by + barh), barh / 2, t["orange"])
    rounded(d, (bx + onw + 1.5, by, bx + bw, by + barh), barh / 2, t["blue"])

    text(d, (ox + pad, oy + h - 15 - 13), "本轮开始于 12月7日 08:29",
         font(FONT_CN, 10), t["tertiary"])


def build(theme_name):
    t = THEMES[theme_name]
    W, H = 560.0, 440.0
    img = Image.new("RGBA", (int(px(W)), int(px(H))), t["bg"])
    d = ImageDraw.Draw(img)

    # 模拟控制中心那层模糊背景
    for i in range(int(px(H))):
        k = i / px(H)
        c = tuple(int(t["bg"][j] * (0.55 + 0.45 * k) + t["bg2"][j] * (0.45 - 0.45 * k)) for j in range(3))
        d.line([0, i, int(px(W)), i], fill=c + (255,))

    d.ellipse([px(-70), px(-90), px(200), px(180)], fill=t["bg2"] + (90,))
    d.ellipse([px(330), px(300), px(700), px(680)], fill=t["bg2"] + (70,))

    label_font = font(FONT_CN_MED, 10)
    text(d, (36, 24), "1×1 收起", label_font, t["tertiary"])
    text(d, (145, 24), "单击展开", label_font, t["tertiary"])

    compact(img, d, 36, 44, t)
    expanded(img, d, 145, 44, t)

    # 第二组：未开始
    text(d, (36, 290), "未开始", label_font, t["tertiary"])
    rounded(d, (36, 308, 36 + 75, 308 + 75), 18, t["platter"])
    paste_icon(img, 36 + 37.5, 308 + 11)
    center_text(d, 36 + 37.5, 308 + 43, "--:--", font(FONT_MONO, 15), t["label"])
    rounded(d, (36 + 13.5, 308 + 62.5, 36 + 61.5, 308 + 66.5), 2, t["track"])
    text(d, (145, 320), "没有数据时：--:--，细条只剩空轨道。", font(FONT_CN, 10.5), t["tertiary"])

    img.convert("RGB").save(os.path.join(HERE, f"cc_preview_{theme_name}.png"), quality=95)
    print("cc_preview_%s.png" % theme_name)


if __name__ == "__main__":
    build("dark")
    build("light")
