#!/usr/bin/env python3
"""生成 Inno Setup 安装向导左侧竖图（164x314）与右上角小图标（55x58），24-bit BMP。"""

from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).resolve().parent
ICON_SRC = ROOT / "mac" / "icon" / "AppIcon.iconset" / "icon_512x512.png"


def make_left_banner() -> None:
    w, h = 164, 314
    # 柔和纯净白底 + 右侧 1px 极淡分隔线，贴合回响极简克制风格
    canvas = Image.new("RGB", (w, h), (250, 250, 251))
    draw = ImageDraw.Draw(canvas)
    draw.line([(w - 1, 0), (w - 1, h - 1)], fill=(232, 232, 235), width=1)

    icon = Image.open(ICON_SRC).convert("RGBA")
    size = 84
    icon = icon.resize((size, size), Image.Resampling.LANCZOS)
    x = (w - size) // 2
    y = 88
    canvas.paste(icon, (x, y), icon)

    canvas.save(OUT / "wizard-left.bmp", format="BMP")


def make_small_icon() -> None:
    w, h = 55, 58
    canvas = Image.new("RGB", (w, h), (255, 255, 255))
    icon = Image.open(ICON_SRC).convert("RGBA")
    size = 44
    icon = icon.resize((size, size), Image.Resampling.LANCZOS)
    x = (w - size) // 2
    y = (h - size) // 2
    canvas.paste(icon, (x, y), icon)
    canvas.save(OUT / "wizard-small.bmp", format="BMP")


if __name__ == "__main__":
    make_left_banner()
    make_small_icon()
    print("已生成 wizard-left.bmp 与 wizard-small.bmp")
