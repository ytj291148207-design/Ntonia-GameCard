#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把控制中心模块的 1×1 收起态和展开态按 1:1 画成排版预览。

不是真机截图，是按 BCCPanel.m 里的字号 / 间距 / 颜色复刻的排版稿。
4.24.8 起展开卡不再铺任何底色：底板完全交给系统 platter 毛玻璃，
文字固定纯白（真机 platter 浅色模式也是深玻璃），比例条是两段渐变胶囊，
两端带 ☀ / ☾ 图标和百分比。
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
WHITE_2 = (255, 255, 255, 210)
WHITE_3 = (255, 255, 255, 150)
INK = (24, 24, 27, 255)
INK_2 = (60, 60, 67, 200)
INK_3 = (60, 60, 67, 135)
SUN = (255, 184, 26, 255)
MOON = (77, 128, 255, 255)
SUN_A = (255, 204, 69, 255)
SUN_B = (250, 148, 5, 255)
MOON_A = (107, 153, 255, 255)
MOON_B = (38, 77, 217, 255)

THEMES = {
    "dark": dict(
        bg=(22, 22, 24),
        bg2=(44, 44, 48),
        # 系统深色 platter：半透明深灰，模糊透上来的是壁纸的冷色
        platter=(56, 58, 64, 200),
        label=WHITE,
        secondary=WHITE_2,
        tertiary=WHITE_3,
        note=WHITE_3,
        sun_a=SUN_A,
        sun_b=SUN_B,
        moon_a=(133, 173, 255, 255),
        moon_b=(61, 107, 245, 255),
    ),
    "light": dict(
        bg=(198, 203, 214),
        bg2=(238, 240, 245),
        # 真机实测：浅色模式下 CC 的 platter 仍是一块深灰玻璃，白字才对
        platter=(64, 66, 72, 208),
        label=WHITE,
        secondary=WHITE_2,
        tertiary=WHITE_3,
        note=INK_3,
        sun_a=SUN_A,
        sun_b=SUN_B,
        moon_a=MOON_A,
        moon_b=MOON_B,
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


def text(d, xy, s, f, fill, anchor="la"):
    d.text((px(xy[0]), px(xy[1])), s, font=f, fill=fill, anchor=anchor)


def center_text(d, cx, top, s, f, fill):
    box = d.textbbox((0, 0), s, font=f)
    text(d, (cx, top - box[1] / S), s, f, fill, anchor="ma")


def gradient_capsule(img, box, radius, c0, c1, horizontal=True):
    """横向渐变胶囊：先按圆角遮罩裁一次，再逐列插值上色。"""
    x0, y0, x1, y1 = [px(v) for v in box]
    w, h = int(round(x1 - x0)), int(round(y1 - y0))
    if w <= 0 or h <= 0:
        return
    grad = Image.new("RGBA", (w, 1), (0, 0, 0, 0))
    gd = ImageDraw.Draw(grad)
    for x in range(w):
        k = x / max(1, w - 1)
        c = tuple(int(c0[i] + (c1[i] - c0[i]) * k) for i in range(4))
        gd.line([(x, 0), (x, 0)], fill=c)
    grad = grad.resize((w, h), Image.BILINEAR)
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, w - 1, h - 1], radius=int(px(radius)), fill=255)
    img.paste(grad, (int(x0), int(y0)), mask)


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
    """磁贴图标：裁掉透明边、整枚转纯白（方案 A），和 BCCPanel.m 的处理一致。"""
    icon = Image.open(os.path.join(HERE, "CCResources", "Logo@3x.png")).convert("RGBA")
    icon = icon.crop(icon.split()[-1].getbbox())
    alpha = icon.split()[-1]
    white = Image.new("RGBA", icon.size, (255, 255, 255, 255))
    white.putalpha(alpha)
    w0, h0 = white.size
    k = px(side) / float(max(w0, h0))
    white = white.resize((max(1, int(round(w0 * k))), max(1, int(round(h0 * k)))), Image.LANCZOS)
    img.paste(white, (int(px(cx) - white.width / 2),
                      int(px(top) + (px(side) - white.height) / 2)), white)


def compact(img, d, ox, oy, t):
    side = 75.0
    rounded_layer(img, (ox, oy, ox + side, oy + side), 18, t["platter"])
    paste_logo(img, ox + side / 2, oy + (side - 42) / 2, 42)


def expanded(img, d, ox, oy, t):
    # 真机实测：CC 给的展开高度约 163pt，宽度约 349pt。
    w, h = 349.0, 163.0
    # 不铺任何底色：只有系统那层半透明毛玻璃，颜色由身后壁纸决定。
    rounded_layer(img, (ox, oy, ox + w, oy + h), 26, t["platter"])

    # 内容整体缩到 90%：先按整卡尺寸画一层，再等比缩放后居中贴回去。
    layer = Image.new("RGBA", (int(px(w)), int(px(h))), (0, 0, 0, 0))
    draw_expanded_content(layer, ImageDraw.Draw(layer), 0, 0, w, h, t)
    k = 0.9
    layer = layer.resize((int(px(w) * k), int(px(h) * k)), Image.LANCZOS)
    img.alpha_composite(layer, (int(px(ox + w * (1 - k) / 2)), int(px(oy + h * (1 - k) / 2))))


def draw_expanded_content(img, d, ox, oy, w, h, t):
    pad = 15.0
    footer_h = 12.0
    footer_y = h - 11.0 - footer_h
    ring_h = 24.0
    ring_y = footer_y - 9.0 - ring_h
    bar_h = 12.0
    icon_side = 17.0
    pct_w = 36.0
    icon_gap = 5.0
    bar_gap = 6.0

    title_y = 12.0
    title_h = 17.0
    text(d, (ox + pad, oy + title_y), "本轮续航", font(FONT_CN_BOLD, 13.5), t["label"])
    st = "已结束"
    fs = font(FONT_CN_MED, 11.5)
    tw = d.textbbox((0, 0), st, font=fs)[2] / S
    text(d, (ox + w - pad, oy + title_y + 1), st, fs, t["secondary"], anchor="ra")
    dotx = ox + w - pad - tw - 11
    dcy = oy + title_y + title_h / 2
    d.ellipse([px(dotx - 3), px(dcy - 3), px(dotx + 3), px(dcy + 3)], fill=t["tertiary"])

    region_top = title_y + title_h + 4.0
    region_bottom = ring_y - 5.0
    region_h = region_bottom - region_top

    gap = 8.0
    colw = (w - pad * 2 - gap * 2) / 3
    v_size, c_size = 20.0, 10.5
    v_h, c_h = v_size + 7.0, c_size + 3.0
    icon = max(12.0, min(21.0, region_h - v_h - c_h - 2.0))
    stack_h = icon + 2.0 + v_h + c_h
    stack_y = region_top + max((region_h - stack_h) / 2.0, 0)

    cols = [
        ("sun", "2:32:41", "亮屏", SUN),
        ("moon", "8:32:41", "息屏", MOON),
        ("clock", "11:05:23", "合计", t["secondary"]),
    ]
    for i, (kind, value, caption, tint) in enumerate(cols):
        cx = ox + pad + i * (colw + gap)
        ccx = cx + colw / 2
        icy = oy + stack_y + icon / 2
        if kind == "sun":
            sun(d, ccx, icy, icon * 0.20, tint)
        elif kind == "moon":
            moon(img, ccx, icy, icon * 0.27, tint)
        else:
            clock(d, ccx, icy, icon * 0.30, tint)

        center_text(d, ccx, oy + stack_y + icon + 2, value, font(FONT_MONO, v_size), t["label"])
        center_text(d, ccx, oy + stack_y + icon + 2 + v_h, caption,
                    font(FONT_CN_MED, c_size), t["tertiary"])

    # ---- 比例条：☀ 23% ▰▰▰▰▰ 77% ☾ ----
    ry = oy + ring_y
    sun(d, ox + pad + icon_side / 2, ry + ring_h / 2, icon_side * 0.24, SUN)
    moon(img, ox + w - pad - icon_side / 2, ry + ring_h / 2, icon_side * 0.30, MOON)

    text(d, (ox + pad + icon_side + icon_gap, ry + ring_h / 2), "23%",
         font(FONT_MONO, 12), t["secondary"], anchor="lm")
    text(d, (ox + w - pad - icon_side - icon_gap, ry + ring_h / 2), "77%",
         font(FONT_MONO, 12), t["secondary"], anchor="rm")

    bar_x = ox + pad + icon_side + icon_gap + pct_w + bar_gap
    bar_right = ox + w - pad - icon_side - icon_gap - pct_w - bar_gap
    by = ry + (ring_h - bar_h) / 2
    onw = (bar_right - bar_x) * 0.23
    gradient_capsule(img, (bar_x, by, bar_x + onw - 1.0, by + bar_h), bar_h / 2,
                     t["sun_a"], t["sun_b"])
    gradient_capsule(img, (bar_x + onw + 1.0, by, bar_right, by + bar_h), bar_h / 2,
                     t["moon_a"], t["moon_b"])

    text(d, (ox + pad, oy + footer_y), "电量 54% · 12月7日 08:29 – 19:34",
         font(FONT_CN, 10.5), t["tertiary"])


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
    text(d, (28, 22), "1×1 收起", label_font, t["note"])
    text(d, (128, 22), "单击展开（系统毛玻璃 + 纯白字 + 渐变比例条）", label_font, t["note"])

    compact(img, d, 28, 44, t)
    expanded(img, d, 128, 44, t)

    img.convert("RGB").save(os.path.join(HERE, f"cc_preview_{theme_name}.png"), quality=95)
    print("cc_preview_%s.png" % theme_name)


if __name__ == "__main__":
    build("dark")
    build("light")
