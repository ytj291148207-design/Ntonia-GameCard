#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把控制中心模块的两种形态按 1:1（2x 超采样）画成预览图。

这不是真机截图，是按 BCCPanel.m 里的字号 / 间距 / 颜色复刻的排版稿，
用来确认文字会不会挤、比例条会不会太细。
"""

from PIL import Image, ImageDraw, ImageFont

S = 2  # 超采样
W, H = 980, 620

FONT_CN = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_CN_BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
FONT_MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"
FONT_MONO_REG = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"

ORANGE = (255, 176, 61)
BLUE = (92, 130, 250)


def font(path, size):
    return ImageFont.truetype(path, int(size * S))


def px(v):
    return int(round(v * S))


def rounded(d, box, radius, fill, outline=None, width=1):
    d.rounded_rectangle([px(v) for v in box], radius=px(radius),
                        fill=fill, outline=outline, width=px(width) if outline else 0)


def text(d, xy, s, f, fill, anchor="la"):
    d.text((px(xy[0]), px(xy[1])), s, font=f, fill=fill, anchor=anchor)


def center_text(d, cx, top, s, f, fill):
    # 用 bbox 做垂直微调，让视觉重心贴近 iOS 的 cap-height 习惯
    box = d.textbbox((0, 0), s, font=f)
    text(d, (cx, top - box[1] / S), s, f, fill, anchor="ma")


def mix(c1, c2, t):
    return tuple(int(c1[i] * (1 - t) + c2[i] * t) for i in range(len(c1)))


def draw_compact(img, d, ox, oy, dark):
    w, h = 148, 148
    platter = (255, 255, 255, 38) if dark else (255, 255, 255, 205)
    rounded(d, (ox, oy, ox + w, oy + h), 22, platter)
    primary = (255, 255, 255) if dark else (10, 12, 16)
    secondary = (255, 255, 255, 150) if dark else (60, 66, 76, 160)

    f_cap = font(FONT_CN, 10)
    f_val = font(FONT_MONO, 26)
    f_foot = font(FONT_CN, 9)

    pad = 15
    cx = ox + w / 2
    stack_h = 75
    top = oy + (h - stack_h) / 2

    center_text(d, cx, top, "亮屏", f_cap, secondary)
    center_text(d, cx, top + 13, "3:24", f_val, primary)

    bar_y = top + 53
    track = (255, 255, 255, 48) if dark else (0, 0, 0, 40)
    rounded(d, (ox + pad, bar_y, ox + w - pad, bar_y + 4), 2, track)
    on_w = (w - pad * 2) * 0.68
    rounded(d, (ox + pad, bar_y, ox + pad + on_w, bar_y + 4), 2, ORANGE)
    rounded(d, (ox + pad + on_w, bar_y, ox + w - pad, bar_y + 4), 2, BLUE)

    center_text(d, cx, bar_y + 11, "息屏 1:36 · 合计 5:00", f_foot, secondary)


def draw_expanded(img, d, ox, oy, dark):
    w, h = 354, 190
    platter = (255, 255, 255, 40) if dark else (255, 255, 255, 214)
    rounded(d, (ox, oy, ox + w, oy + h), 26, platter)
    primary = (255, 255, 255) if dark else (10, 12, 16)
    secondary = (255, 255, 255, 150) if dark else (60, 66, 76, 160)
    tertiary = (255, 255, 255, 105) if dark else (60, 66, 76, 120)
    divider = (255, 255, 255, 40) if dark else (0, 0, 0, 26)

    pad = 15
    f_head = font(FONT_CN_BOLD, 13)
    f_state = font(FONT_CN, 11)
    f_cap = font(FONT_CN, 11)
    f_val = font(FONT_MONO, 19)
    f_pct = font(FONT_MONO_REG, 10.5)
    f_foot = font(FONT_CN, 10)

    text(d, (ox + pad, oy + 15), "本轮续航", f_head, primary)

    # 状态：绿点 + 文字
    dot_x = ox + w - pad - 46
    dot_y = oy + 22
    d.ellipse([px(dot_x - 6), px(dot_y - 3), px(dot_x), px(dot_y + 3)], fill=(52, 199, 89))
    text(d, (dot_x + 5, oy + 16), "进行中", f_state, secondary)

    gap = 8
    col_w = (w - pad * 2 - gap * 2) / 3
    col_y = oy + 45
    cols = [("亮屏", "3:24:18", "68%", ORANGE),
            ("息屏", "1:36:02", "32%", BLUE),
            ("合计", "5:00:20", "电量 68%", primary)]

    for i, (cap, val, pct, color) in enumerate(cols):
        x = ox + pad + i * (col_w + gap)
        cx = x + col_w / 2
        cap_color = color if i < 2 else secondary
        center_text(d, cx, col_y, cap, f_cap, cap_color)
        center_text(d, cx, col_y + 18, val, f_val, primary)
        pct_color = tertiary if i < 2 else secondary
        center_text(d, cx, col_y + 50, pct, f_pct, pct_color)

    for i in (1, 2):
        x = ox + pad + col_w * i + gap * (i - 0.5)
        d.rectangle([px(x), px(col_y + 4), px(x + 1), px(col_y + 74)], fill=divider)

    bar_y = oy + 138
    track = (255, 255, 255, 48) if dark else (0, 0, 0, 40)
    rounded(d, (ox + pad, bar_y, ox + w - pad, bar_y + 6), 3, track)
    on_w = (w - pad * 2) * 0.68
    rounded(d, (ox + pad, bar_y, ox + pad + on_w, bar_y + 6), 3, ORANGE)
    rounded(d, (ox + pad + on_w, bar_y, ox + w - pad, bar_y + 6), 3, BLUE)

    text(d, (ox + pad, bar_y + 16), "本轮开始于 12月7日 08:12", f_foot, tertiary)


def render(dark, path):
    img = Image.new("RGB", (W * S, H * S), (12, 14, 18) if dark else (226, 232, 240))
    d = ImageDraw.Draw(img, "RGBA")

    # 背景：上浅下深的渐变，模拟控制中心的壁纸模糊
    top = (34, 38, 48) if dark else (238, 242, 248)
    bottom = (10, 11, 15) if dark else (205, 213, 226)
    for y in range(H * S):
        t = y / (H * S)
        d.line([(0, y), (W * S, y)], fill=mix(top, bottom, t))

    f_title = font(FONT_CN_BOLD, 15)
    f_note = font(FONT_CN, 11)
    title_color = (255, 255, 255, 210) if dark else (30, 34, 42, 210)
    note_color = (255, 255, 255, 110) if dark else (40, 46, 56, 130)

    text(d, (48, 34), "控制中心模块 · 电池周期", f_title, title_color)
    text(d, (48, 58), "收起态（2×2）", f_note, note_color)
    text(d, (262, 58), "单击展开", f_note, note_color)
    text(d, (378, 58), "展开态", f_note, note_color)

    draw_compact(img, d, 48, 82, dark)
    # 箭头
    ax, ay = 222, 156
    d.line([px(ax), px(ay), px(ax + 30), px(ay)], fill=note_color, width=px(1.2))
    d.polygon([(px(ax + 30), px(ay)), (px(ax + 24), px(ay - 4)), (px(ax + 24), px(ay + 4))], fill=note_color)

    draw_expanded(img, d, 344, 82, dark)

    text(d, (48, 300), "亮屏 / 息屏 / 合计三项都取自 state.plist 里的同一份数据，合计 = 亮屏 + 息屏。",
         f_note, note_color)
    text(d, (48, 322), "条上的黄色是亮屏占比，蓝色是息屏占比；面板每秒刷新一次。",
         f_note, note_color)

    img = img.resize((W, H), Image.LANCZOS)
    img.save(path)
    print(path)


if __name__ == "__main__":
    render(True, "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/cc_preview_dark.png")
    render(False, "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d88-9cb84bc69000/bct423/BatteryCycleTime/cc_preview_light.png")
