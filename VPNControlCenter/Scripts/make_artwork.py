#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
VPN切换 · 图标生成脚本
用法：
    python3 Scripts/make_artwork.py

所有图标都由同一个矢量几何生成，改配色/线宽只需改这里。
输出：
    Resources/Icon.png / @2x / @3x        控制中心模块图标（透明底）
    Resources/SettingsIcon.png / @2x / @3x 设置列表图标（白色圆角磁贴）
    Resources/IconSquare.png              1024 Sileo / 仓库图标
    Artwork/SileoIcon-1024.png            同上，方便直接上传
    Artwork/RepoIcon.png                  512，Sileo Packages 的 Icon: 字段
    Artwork/Glyph-1024.png                透明底白色图形，做横幅/截图用
"""
import math
import os

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "Resources")
ART = os.path.join(ROOT, "Artwork")

INK = (16, 26, 44, 255)
BLUE = (10, 108, 255, 255)
BLUE_BRIGHT = (84, 168, 255, 255)
WHITE = (255, 255, 255, 255)
CYAN = (124, 203, 255, 255)


def ensure_dirs():
    os.makedirs(RES, exist_ok=True)
    os.makedirs(ART, exist_ok=True)


def ring_mask(size, cx, cy, radius, width, start_deg=0.0, end_deg=360.0):
    """生成抗锯齿的圆环/圆弧蒙版，端点为圆角。"""
    outer = radius + width / 2.0
    inner = max(0.0, radius - width / 2.0)
    mask = Image.new("L", (size, size), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse((cx - outer, cy - outer, cx + outer, cy + outer), fill=255)
    md.ellipse((cx - inner, cy - inner, cx + inner, cy + inner), fill=0)

    if end_deg - start_deg < 359.9:
        sector = Image.new("L", (size, size), 0)
        ImageDraw.Draw(sector).pieslice(
            (cx - outer, cy - outer, cx + outer, cy + outer),
            start_deg, end_deg, fill=255)
        mask = ImageChops.multiply(mask, sector)

    md = ImageDraw.Draw(mask)
    # 用半圆端帽（而不是整圆）接在弧线的切向末端：
    # 这样端帽只向弧线外侧延伸，不会和环内缘形成相切缺口。
    cap = width / 2.0
    for angle, forward in ((start_deg, False), (end_deg, True)):
        a = math.radians(angle)
        x = cx + radius * math.cos(a)
        y = cy + radius * math.sin(a)
        if forward:
            md.pieslice((x - cap, y - cap, x + cap, y + cap),
                        angle, angle + 180.0, fill=255)
        else:
            md.pieslice((x - cap, y - cap, x + cap, y + cap),
                        angle - 180.0, angle, fill=255)
    return mask


def tapered_arc_mask(size, cx, cy, radius, thickness, start_deg, end_deg, steps=96):
    """头粗尾尖的水滴形拖尾蒙版，比等宽圆弧更像彗星。"""
    mask = Image.new("L", (size, size), 0)
    outer, inner = [], []
    span = end_deg - start_deg
    for i in range(steps + 1):
        f = i / steps
        a = math.radians(start_deg + span * f)
        t = thickness * (f ** 1.35)
        outer.append((cx + (radius + t * 0.5) * math.cos(a),
                      cy + (radius + t * 0.5) * math.sin(a)))
        inner.append((cx + (radius - t * 0.5) * math.cos(a),
                      cy + (radius - t * 0.5) * math.sin(a)))
    md = ImageDraw.Draw(mask)
    md.polygon(outer + inner[::-1], fill=255)
    a = math.radians(end_deg)
    hx = cx + radius * math.cos(a)
    hy = cy + radius * math.sin(a)
    r = thickness / 2.0
    md.ellipse((hx - r, hy - r, hx + r, hy + r), fill=255)
    return mask


def colorize(mask, color):
    layer = Image.new("RGBA", mask.size, color[:3] + (0,))
    alpha = mask.point(lambda v: int(v * color[3] / 255.0))
    layer.putalpha(alpha)
    return layer


def draw_glyph(size, globe_color, orbit_color, track_color, dot_color,
               glow_color=None, glow_strength=0.0):
    """在透明画布上画地球 + 轨道。size 为画布边长，图形约占 78%。"""
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    unit = size * 0.78
    cx = cy = size / 2.0

    globe_r = unit * 0.205
    orbit_r = unit * 0.385
    lw_globe = max(2, int(round(unit * 0.036)))
    lw_orbit = max(2, int(round(unit * 0.050)))
    lw_track = max(1, int(round(unit * 0.020)))
    arc_start, arc_end = -174.0, -48.0

    arc_mask = tapered_arc_mask(size, cx, cy, orbit_r, lw_orbit, arc_start, arc_end)

    if glow_color and glow_strength > 0:
        glow = colorize(arc_mask, glow_color)
        glow = glow.filter(ImageFilter.GaussianBlur(radius=max(2, unit * 0.028)))
        alpha = glow.getchannel("A").point(lambda v: int(v * glow_strength))
        glow.putalpha(alpha)
        canvas = Image.alpha_composite(canvas, glow)

    draw = ImageDraw.Draw(canvas)

    # 轨道底环
    track = colorize(ring_mask(size, cx, cy, orbit_r, lw_track), track_color)
    canvas = Image.alpha_composite(canvas, track)
    draw = ImageDraw.Draw(canvas)

    # 地球：圆 + 经线 + 赤道
    draw.ellipse((cx - globe_r, cy - globe_r, cx + globe_r, cy + globe_r),
                 outline=globe_color, width=lw_globe)
    meridian_w = globe_r * 0.86
    draw.ellipse((cx - meridian_w / 2, cy - globe_r,
                  cx + meridian_w / 2, cy + globe_r),
                 outline=globe_color, width=lw_globe)
    equator_h = globe_r * 0.76
    draw.ellipse((cx - globe_r, cy - equator_h / 2,
                  cx + globe_r, cy + equator_h / 2),
                 outline=globe_color, width=lw_globe)

    # 高亮轨道弧 + 彗星点
    arc = colorize(arc_mask, orbit_color)
    canvas = Image.alpha_composite(canvas, arc)
    draw = ImageDraw.Draw(canvas)
    dot_r = unit * 0.040
    angle = math.radians(arc_end)
    dot = (cx + orbit_r * math.cos(angle), cy + orbit_r * math.sin(angle))
    draw.ellipse((dot[0] - dot_r, dot[1] - dot_r, dot[0] + dot_r, dot[1] + dot_r),
                 fill=dot_color)
    core = dot_r * 0.42
    draw.ellipse((dot[0] - core, dot[1] - core, dot[0] + core, dot[1] + core),
                 fill=(255, 255, 255, 255))
    return canvas


def gradient_background(size):
    y, x = np.mgrid[0:size, 0:size].astype(np.float32)
    y /= size
    x /= size
    t = np.clip(0.30 * x + 0.80 * y, 0, 1)[..., None]
    top = np.array([9, 17, 36], dtype=np.float32)
    bottom = np.array([4, 7, 15], dtype=np.float32)
    img = top + (bottom - top) * t

    def radial(cx, cy, radius, color, strength):
        d = np.sqrt((x - cx) ** 2 + (y - cy) ** 2)
        falloff = np.exp(-(d / radius) ** 2)[..., None]
        return falloff * np.array(color, dtype=np.float32) * strength

    img += radial(0.74, 0.16, 0.52, (24, 96, 255), 0.62)
    img += radial(0.14, 0.92, 0.46, (12, 54, 150), 0.40)
    img = np.clip(img, 0, 255).astype(np.uint8)
    return Image.fromarray(img, "RGB").convert("RGBA")


def wire_globe(size, color=INK, margin_ratio=0.12):
    """图里那种线稿地球：外圆 + 一条经线椭圆 + 一条纬线椭圆，无背景。"""
    ss = 4
    W = size * ss
    img = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    radius = int(W * (0.5 - margin_ratio))
    cx = cy = W // 2
    lw = max(2, int(round(radius * 0.13)))
    d.ellipse((cx - radius, cy - radius, cx + radius, cy + radius),
              outline=color, width=lw)
    rx = int(radius * 0.46)
    d.ellipse((cx - rx, cy - radius, cx + rx, cy + radius),
              outline=color, width=lw)
    ry = int(radius * 0.40)
    d.ellipse((cx - radius, cy - ry, cx + radius, cy + ry),
              outline=color, width=lw)
    return img.resize((size, size), Image.Resampling.LANCZOS)


BLUE_TOP = (58, 138, 255)
BLUE_BOTTOM = (10, 96, 240)


def blue_plate(size, radius_ratio=0.0):
    """H 方案的蓝底：竖向渐变 + 顶部柔光，radius=0 时铺满整块（Sileo 自己裁圆角）。"""
    plate = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    grad = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gd = ImageDraw.Draw(grad)
    for y in range(size):
        t = y / max(1, size - 1)
        color = tuple(int(round(BLUE_TOP[i] + (BLUE_BOTTOM[i] - BLUE_TOP[i]) * t)) for i in range(3))
        gd.line([(0, y), (size, y)], fill=color + (255,))
    if radius_ratio > 0:
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1),
                                               radius=int(size * radius_ratio), fill=255)
        plate.paste(grad, (0, 0), mask)
    else:
        plate = grad

    # 左上角一层很淡的高光，避免纯色死板
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((-size * 0.35, -size * 0.55, size * 0.85, size * 0.55),
               fill=(255, 255, 255, 26))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=max(2, size * 0.05)))
    if radius_ratio > 0:
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1),
                                               radius=int(size * radius_ratio), fill=255)
        glow.putalpha(Image.composite(glow.getchannel("A"),
                                      Image.new("L", (size, size), 0), mask))
    plate = Image.alpha_composite(plate, glow)
    return plate


def blue_globe_icon(size, radius_ratio=0.0, glyph_margin=0.20):
    icon = blue_plate(size, radius_ratio)
    icon.alpha_composite(wire_globe(size, (255, 255, 255, 255), glyph_margin))
    return icon


def sileo_icon(size=1024):
    """H：蓝底 + 白色线稿地球。满幅输出，圆角交给 Sileo。"""
    return blue_globe_icon(size, radius_ratio=0.0, glyph_margin=0.19).convert("RGB")


def rounded_tile(size, radius_ratio=0.235, scale_glyph=1.0):
    return blue_globe_icon(size, radius_ratio=radius_ratio,
                           glyph_margin=0.19 * max(0.9, scale_glyph))


def module_icon(width, height):
    """CC 模块列表图标：35×48 画布里放一个蓝底圆角方块 + 白地球。"""
    ss = 4
    W, H = width * ss, height * ss
    side = W
    tile = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    top = (H - side) // 2
    plate = blue_plate(side, radius_ratio=0.235)
    tile.alpha_composite(plate, (0, top))
    tile.alpha_composite(wire_globe(side, (255, 255, 255, 255), 0.19), (0, top))
    return tile.resize((width, height), Image.Resampling.LANCZOS)


def save(image, path):
    image.save(path, optimize=True)
    print("  ", os.path.relpath(path, ROOT), image.size)


def main():
    ensure_dirs()
    print("生成模块图标")
    for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
        save(module_icon(35 * scale, 48 * scale),
             os.path.join(RES, "Icon%s.png" % suffix))
    for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
        save(rounded_tile(29 * scale), os.path.join(RES, "SettingsIcon%s.png" % suffix))

    print("生成 Sileo / 仓库图标")
    big = sileo_icon(1024)
    save(big, os.path.join(RES, "IconSquare.png"))
    save(big, os.path.join(ART, "SileoIcon-1024.png"))
    save(big.resize((512, 512), Image.Resampling.LANCZOS),
         os.path.join(ART, "RepoIcon.png"))

    save(wire_globe(1024, (255, 255, 255, 255), 0.10),
         os.path.join(ART, "Glyph-1024.png"))


if __name__ == "__main__":
    main()
