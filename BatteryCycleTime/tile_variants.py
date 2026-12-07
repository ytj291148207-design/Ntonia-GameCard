#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""磁贴图标黑白方案对比稿。

不是真机截图，是按 1×1 磁贴尺寸（75pt 格 / 42pt 图标）复刻的观感稿。
四种黑白处理：纯白单色 / 白+灰分层 / 黑色圆底白图 / 灰阶原图。
"""

import math
import os
from PIL import Image, ImageDraw, ImageFont, ImageFilter

S = 3
FONT_CN = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_CN_MED = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_CN_BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"

HERE = os.path.dirname(os.path.abspath(__file__))
WHITE = (255, 255, 255, 255)


def font(path, size):
    return ImageFont.truetype(path, max(1, int(size * S)))


def px(v):
    return int(round(v * S))


def new_canvas(w, h, top, bottom):
    """竖向渐变壁纸，模拟 CC 身后的模糊背景。"""
    img = Image.new("RGBA", (px(w), px(h)), (0, 0, 0, 255))
    d = ImageDraw.Draw(img)
    for y in range(px(h)):
        k = y / max(1, px(h) - 1)
        c = tuple(int(top[i] + (bottom[i] - top[i]) * k) for i in range(3))
        d.line([(0, y), (px(w), y)], fill=c + (255,))
    return img


def rounded_layer(img, box, radius, fill):
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    ImageDraw.Draw(layer).rounded_rectangle([px(v) for v in box], radius=px(radius), fill=fill)
    img.alpha_composite(layer)


def platter(img, box, radius, light):
    """系统 CC platter：半透明深灰玻璃 + 细白边。"""
    rounded_layer(img, box, radius, (255, 255, 255, 26) if not light else (255, 255, 255, 34))
    rounded_layer(img, box, radius, (48, 50, 56, 196) if not light else (62, 64, 70, 200))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([px(v) for v in box], radius=px(radius),
                        outline=(255, 255, 255, 30), width=max(1, px(0.5)))


# ---------- 图形 ----------
# 直接对原 Logo 做通道分离再重新上色，形状和原图 100% 一致；
# 手绘重画在 42pt 下会把射线缩成小刺，观感和真机对不上。
_COLOR = Image.open(os.path.join(HERE, "CCResources", "LogoColor@3x.png")).convert("RGBA")
_S = _COLOR.size[0]
_K = _S / 96.0

# 月牙沿用原图形状；太阳换成新的 ☀️（12 条短粗光芒），和磁贴资源一致。
_MOON = Image.new("L", _COLOR.size, 0)
_mp = _MOON.load(); _cp = _COLOR.load()
for y in range(_S):
    for x in range(_S):
        r, g, b, a = _cp[x, y]
        if a > 40 and b > 140 and (b - r) > 55:
            _mp[x, y] = a

_SUN = Image.new("L", _COLOR.size, 0)
_sd = ImageDraw.Draw(_SUN)
_cx, _cy, _r = 33.0 * _K, 33.0 * _K, 15.5 * _K
for i in range(12):
    _a = math.radians(i * 30)
    _c, _si = math.cos(_a), math.sin(_a)
    x1, y1 = _cx + _c * 1.30 * _r, _cy + _si * 1.30 * _r
    x2, y2 = _cx + _c * 1.72 * _r, _cy + _si * 1.72 * _r
    w = max(1, int(round(0.36 * _r)))
    _sd.line([round(x1), round(y1), round(x2), round(y2)], fill=255, width=w)
    cap = w / 2.0
    for (x, y) in ((x1, y1), (x2, y2)):
        _sd.ellipse([round(x - cap), round(y - cap), round(x + cap), round(y + cap)], fill=255)
_sd.ellipse([round(_cx - _r), round(_cy - _r), round(_cx + _r), round(_cy + _r)], fill=255)

_BBOX = Image.new("L", _COLOR.size, 255).getbbox()
from PIL import ImageChops
_UNION = ImageChops.lighter(_SUN, _MOON)
_BBOX = _UNION.getbbox()


def recolored(sun_color, moon_color):
    out = Image.new("RGBA", _COLOR.size, (0, 0, 0, 0))
    for mask, color in ((_SUN, sun_color), (_MOON, moon_color)):
        layer = Image.new("RGBA", _COLOR.size, color)
        layer.putalpha(mask)
        out = Image.alpha_composite(out, layer)
    return out.crop(_BBOX)


def draw_logo(img, cx, cy, side, sun_color, moon_color, style="fill", badge=None):
    if badge is not None:
        br, bfill, bring = badge
        layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
        ld = ImageDraw.Draw(layer)
        ld.ellipse([px(cx - br), px(cy - br), px(cx + br), px(cy + br)], fill=bfill)
        img.alpha_composite(layer)
        d = ImageDraw.Draw(img)
        if bring:
            d.ellipse([px(cx - br), px(cy - br), px(cx + br), px(cy + br)],
                      outline=bring, width=max(1, px(0.6)))
        side *= 0.78

    icon = recolored(sun_color, moon_color).resize((px(side), px(side)), Image.LANCZOS)
    img.paste(icon, (px(cx - side / 2), px(cy - side / 2)), icon)


# ---------- 方案 ----------

SCHEMES = [
    dict(key="A", name="纯白单色",
         desc="日月同为纯白，最接近系统 CC 图标的白描风格",
         sun=(255, 255, 255, 255), moon=(255, 255, 255, 255), badge=None, scale=1.0),
    dict(key="B", name="白 + 灰分层",
         desc="太阳纯白、月牙 45% 白，保留日月前后层次",
         sun=(255, 255, 255, 255), moon=(255, 255, 255, 116), badge=None, scale=1.0),
    dict(key="C", name="黑圆底 + 白图",
         desc="44pt 深黑圆底托住白图，任何壁纸上都稳定",
         sun=(255, 255, 255, 255), moon=(255, 255, 255, 240),
         badge=(21.0, (8, 8, 10, 234), (255, 255, 255, 36)), scale=1.0),
    dict(key="D", name="灰阶原图",
         desc="只去色相：太阳亮灰、月牙中灰，保留原图明暗关系",
         sun=(236, 236, 240, 255), moon=(124, 124, 130, 255), badge=None, scale=1.0),
    dict(key="E", name="白圆底 + 黑图",
         desc="反色处理：白圆托黑图，深色玻璃上最跳，辨识度最高",
         sun=(18, 18, 20, 255), moon=(52, 52, 58, 255),
         badge=(21.0, (255, 255, 255, 242), None), scale=1.0),
]


def tile(img, ox, oy, scheme, light):
    side = 75.0
    platter(img, (ox, oy, ox + side, oy + side), 18, light)
    draw_logo(img, ox + side / 2, oy + side / 2, 38 * scheme.get("scale", 1.0),
              scheme["sun"], scheme["moon"], badge=scheme["badge"])


def wide_tile(img, ox, oy, w, scheme, light):
    h = 75.0
    platter(img, (ox, oy, ox + w, oy + h), 18, light)
    draw_logo(img, ox + 37.5, oy + h / 2, 38, scheme["sun"], scheme["moon"], badge=scheme["badge"])
    # 右侧留出模块名，模拟 2×1 展开前的宽格
    d = ImageDraw.Draw(img)
    f = font(FONT_CN_MED, 13)
    d.text((px(ox + 68), px(oy + 30)), "电池周期", font=f, fill=(255, 255, 255, 230))
    f2 = font(FONT_CN, 10.5)
    d.text((px(ox + 68), px(oy + 48)), "已记录 11:05", font=f2, fill=(255, 255, 255, 150))


def scheme_sheet(scheme, path):
    """单个方案：深色 / 浅色各一组，含 1×1 与 2×1 两种格子。"""
    W, H = 760, 378
    img = new_canvas(W, H, (28, 30, 36), (16, 17, 20))

    glow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([px(20), px(0), px(360), px(300)], fill=(86, 108, 168, 90))
    gd.ellipse([px(380), px(60), px(740), px(400)], fill=(150, 96, 82, 78))
    img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(px(60))))

    title_f = font(FONT_CN_BOLD, 22)
    sub_f = font(FONT_CN, 12.5)
    label_f = font(FONT_CN_MED, 11)

    d = ImageDraw.Draw(img)
    d.text((px(30), px(24)), "%s  %s" % (scheme["key"], scheme["name"]), font=title_f, fill=WHITE)
    d.text((px(30), px(56)), scheme["desc"], font=sub_f, fill=(255, 255, 255, 165))

    # 深色组
    d.text((px(30), px(98)), "深色壁纸", font=label_f, fill=(255, 255, 255, 130))
    tile(img, 30, 118, scheme, False)
    wide_tile(img, 118, 118, 190, scheme, False)

    # 浅色组
    y2 = 226.0
    rounded_layer(img, (0, y2, W, H), 0, (206, 210, 220, 255))
    d.text((px(30), px(y2 + 22)), "浅色壁纸", font=label_f, fill=(40, 40, 46, 130))
    tile(img, 30, y2 + 42, scheme, True)
    wide_tile(img, 118, y2 + 42, 190, scheme, True)

    img.convert("RGB").save(path)


def overview(path):
    W, H = 960, 850
    img = new_canvas(W, H, (28, 30, 36), (14, 15, 18))
    d = ImageDraw.Draw(img)
    title_f = font(FONT_CN_BOLD, 25)
    head_f = font(FONT_CN_MED, 12)
    name_f = font(FONT_CN_BOLD, 15)
    desc_f = font(FONT_CN, 11.5)

    d.text((px(34), px(26)), "磁贴图标 · 黑白方案对比", font=title_f, fill=WHITE)
    d.text((px(34), px(62)), "75pt 磁贴 / 38pt 图标，按真机 1×1 尺寸绘制", font=desc_f,
           fill=(255, 255, 255, 140))

    col_dark, col_light = 542.0, 678.0
    d.text((px(col_dark), px(104)), "深色", font=head_f, fill=(255, 255, 255, 120))
    d.text((px(col_light), px(104)), "浅色", font=head_f, fill=(255, 255, 255, 120))

    y = 130.0
    row_h = 132.0
    for i, s in enumerate(SCHEMES):
        rounded_layer(img, (24, y, W - 24, y + row_h - 12), 16, (255, 255, 255, 12))
        d.text((px(42), px(y + 18)), s["key"], font=name_f, fill=WHITE)
        d.text((px(68), px(y + 18)), s["name"], font=name_f, fill=WHITE)
        d.text((px(42), px(y + 46)), s["desc"], font=desc_f, fill=(255, 255, 255, 150))
        tile(img, col_dark - 12, y + 16, s, False)
        tile(img, col_light - 12, y + 16, s, True)
        y += row_h

    img.convert("RGB").save(path)


if __name__ == "__main__":
    for s in SCHEMES:
        scheme_sheet(s, os.path.join(HERE, "tile_%s.png" % s["key"]))
    overview(os.path.join(HERE, "tile_compare.png"))
    print("done")
