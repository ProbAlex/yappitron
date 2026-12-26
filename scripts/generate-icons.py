#!/usr/bin/env python3
"""Generate Yappitron brand logo, icons, adaptive layers, and splash assets for all platforms.

Single source of truth for Yappitron's Tidepool live-typing speech-bubble mark:
  - Full-bleed iOS AppIcon (all sizes + iOS 18+ dark/tinted 1024px) & LaunchImage + LaunchBackground
  - Android Adaptive Icon (foreground PNGs, gradient background XML, monochrome XML), legacy mipmaps,
    monochrome status-bar notification vector (ic_stat_yappitron.xml), and Android 12+ splash assets
  - Web favicon.png, Icon-192/512, Icon-maskable-192/512
  - macOS AppIcon (squircle with macOS optical margin & soft shadow)
  - Windows multi-resolution app_icon.ico
  - Master SVG & 1024px PNG under app/assets/icon/
"""

from __future__ import annotations

import json
import math
import os
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"


def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t


def lerp_rgb(c1: tuple[int, int, int], c2: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, t))
    return (
        int(round(lerp(c1[0], c2[0], t))),
        int(round(lerp(c1[1], c2[1], t))),
        int(round(lerp(c1[2], c2[2], t))),
    )


def make_diagonal_gradient(
    size: int,
    top_left: tuple[int, int, int],
    mid: tuple[int, int, int],
    bottom_right: tuple[int, int, int],
    glow_center: tuple[float, float] = (0.34, 0.28),
    glow_rgb: tuple[int, int, int] = (94, 230, 214),
    glow_strength: float = 0.22,
    glow_radius: float = 0.68,
) -> Image.Image:
    """Fast smooth diagonal gradient with radial ambient glow (rendered at 256px then bicubic upscaled)."""
    small = 256
    img = Image.new("RGBA", (small, small))
    px = img.load()
    gx, gy = glow_center
    for y in range(small):
        ny = y / (small - 1)
        for x in range(small):
            nx = x / (small - 1)
            t = 0.55 * nx + 0.45 * ny
            if t < 0.5:
                r, g, b = lerp_rgb(top_left, mid, t * 2.0)
            else:
                r, g, b = lerp_rgb(mid, bottom_right, (t - 0.5) * 2.0)
            dist = math.hypot(nx - gx, ny - gy) / glow_radius
            if dist < 1.0:
                falloff = ((1.0 - dist) ** 2.2) * glow_strength
                r = int(min(255, round(lerp(r, glow_rgb[0], falloff))))
                g = int(min(255, round(lerp(g, glow_rgb[1], falloff))))
                b = int(min(255, round(lerp(b, glow_rgb[2], falloff))))
            px[x, y] = (r, g, b, 255)
    return img.resize((size, size), Image.Resampling.BICUBIC)


def draw_rounded_rect_custom(
    draw: ImageDraw.ImageDraw,
    box: tuple[float, float, float, float],
    radii: tuple[float, float, float, float],
    fill: tuple[int, int, int, int],
) -> None:
    """Draw a rectangle with independent corner radii (tl, tr, br, bl)."""
    x0, y0, x1, y1 = box
    tl, tr, br, bl = radii
    # Fill central cross rectangles
    draw.rectangle([x0 + max(tl, bl), y0, x1 - max(tr, br), y1], fill=fill)
    draw.rectangle([x0, y0 + max(tl, tr), x1, y1 - max(bl, br)], fill=fill)
    # Corner fills + circles
    if tl > 0:
        draw.pieslice([x0, y0, x0 + 2 * tl, y0 + 2 * tl], 180, 270, fill=fill)
        draw.rectangle([x0 + tl, y0, x0 + max(tl, bl), y0 + max(tl, tr)], fill=fill)
        draw.rectangle([x0, y0 + tl, x0 + max(tl, bl), y0 + max(tl, tr)], fill=fill)
    else:
        draw.rectangle([x0, y0, x0 + max(tl, bl), y0 + max(tl, tr)], fill=fill)

    if tr > 0:
        draw.pieslice([x1 - 2 * tr, y0, x1, y0 + 2 * tr], 270, 360, fill=fill)
        draw.rectangle([x1 - max(tr, br), y0, x1 - tr, y0 + max(tl, tr)], fill=fill)
        draw.rectangle([x1 - max(tr, br), y0 + tr, x1, y0 + max(tl, tr)], fill=fill)
    else:
        draw.rectangle([x1 - max(tr, br), y0, x1, y0 + max(tl, tr)], fill=fill)

    if br > 0:
        draw.pieslice([x1 - 2 * br, y1 - 2 * br, x1, y1], 0, 90, fill=fill)
        draw.rectangle([x1 - max(tr, br), y1 - max(bl, br), x1 - br, y1], fill=fill)
        draw.rectangle([x1 - max(tr, br), y1 - max(bl, br), x1, y1 - br], fill=fill)
    else:
        draw.rectangle([x1 - max(tr, br), y1 - max(bl, br), x1, y1], fill=fill)

    if bl > 0:
        draw.pieslice([x0, y1 - 2 * bl, x0 + 2 * bl, y1], 90, 180, fill=fill)
        draw.rectangle([x0 + bl, y1 - max(bl, br), x0 + max(tl, bl), y1], fill=fill)
        draw.rectangle([x0, y1 - max(bl, br), x0 + max(tl, bl), y1 - bl], fill=fill)
    else:
        draw.rectangle([x0, y1 - max(bl, br), x0 + max(tl, bl), y1], fill=fill)


def bubble_mask(size: int, scale: float = 1.0, y_offset: float = 0.0) -> Image.Image:
    """Create a razor-sharp alpha mask of Yappitron's signature speech bubble.

    Geometry in normalized 0..1 space (scaled about center 0.5, 0.5):
      - Main rounded bubble with large friendly corners and tight bottom-left tail corner
      - Subtle pointed organic chat tail anchored cleanly at the bottom-left
    """
    m = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(m)

    def sx(u: float) -> float:
        return (0.5 + (u - 0.5) * scale) * size

    def sy(v: float) -> float:
        return (0.5 + (v - 0.5 + y_offset) * scale) * size

    def sr(r: float) -> float:
        return r * scale * size

    # Main bubble body: generous, balanced, optical center slightly above geometric center
    bx0, by0, bx1, by1 = sx(0.185), sy(0.215), sx(0.815), sy(0.715)
    r_big = sr(0.165)
    r_tail = sr(0.052)
    draw_rounded_rect_custom(d, (bx0, by0, bx1, by1), (r_big, r_big, r_big, r_tail), 255)

    # Clean rounded tail descending from bottom-left (no sharp brittle spike at small sizes)
    tail_poly = [
        (sx(0.185), sy(0.610)),
        (sx(0.185), sy(0.778)),
        (sx(0.215), sy(0.790)),
        (sx(0.375), sy(0.710)),
        (sx(0.375), sy(0.640)),
    ]
    d.polygon(tail_poly, fill=255)
    # Soft round tip on tail bottom-left corner
    tip_r = sr(0.026)
    cx, cy = sx(0.211), sy(0.764)
    d.ellipse([cx - tip_r, cy - tip_r, cx + tip_r, cy + tip_r], fill=255)

    return m


def draw_live_typing_glyphs(
    size: int,
    scale: float,
    y_offset: float,
    bar1_color: tuple[int, int, int, int],
    bar2_color: tuple[int, int, int, int],
    caret_color: tuple[int, int, int, int],
    caret_glow: tuple[int, int, int, int] | None = None,
) -> Image.Image:
    """Draw Yappitron's live-typing motif inside the bubble:
      - Top line: completed phrase pill
      - Bottom line: partial phrase pill + glowing live-typing vertical caret right beside it
    """
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    def sx(u: float) -> float:
        return (0.5 + (u - 0.5) * scale) * size

    def sy(v: float) -> float:
        return (0.5 + (v - 0.5 + y_offset) * scale) * size

    def sr(r: float) -> float:
        return r * scale * size

    # Optional soft glow halo behind the live caret
    if caret_glow is not None:
        glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        gd = ImageDraw.Draw(glow)
        gd.rounded_rectangle(
            [sx(0.558), sy(0.452), sx(0.622), sy(0.628)],
            radius=sr(0.032),
            fill=caret_glow,
        )
        glow = glow.filter(ImageFilter.GaussianBlur(radius=sr(0.034)))
        layer = Image.alpha_composite(layer, glow)

    d = ImageDraw.Draw(layer)
    bar_h = sr(0.064)
    bar_r = bar_h / 2.0

    # Top typing line (longer, calm settled text)
    y1 = sy(0.382)
    d.rounded_rectangle(
        [sx(0.300), y1 - bar_h / 2, sx(0.700), y1 + bar_h / 2],
        radius=bar_r,
        fill=bar1_color,
    )

    # Bottom typing line (shorter, mid-sentence)
    y2 = sy(0.540)
    d.rounded_rectangle(
        [sx(0.300), y2 - bar_h / 2, sx(0.515), y2 + bar_h / 2],
        radius=bar_r,
        fill=bar2_color,
    )

    # Crisp upright live-typing caret standing right at the end of the active second line
    caret_w = sr(0.044)
    caret_x = sx(0.588)
    d.rounded_rectangle(
        [caret_x - caret_w / 2, sy(0.456), caret_x + caret_w / 2, sy(0.624)],
        radius=caret_w / 2.0,
        fill=caret_color,
    )

    return layer


def render_foreground_mark(size: int, scale: float = 1.0, dark_mode: bool = False, tinted: bool = False) -> Image.Image:
    """Render the transparent foreground speech bubble + live-typing motif at 2x supersampling."""
    ss = size * 2
    canvas = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
    y_off = 0.008

    mask = bubble_mask(ss, scale=scale, y_offset=y_off)

    # Soft grounded drop shadow under bubble
    if not tinted:
        shadow_alpha = mask.copy()
        shadow_color = (6, 26, 36, 95) if not dark_mode else (0, 0, 0, 140)
        shadow_img = Image.new("RGBA", (ss, ss), shadow_color)
        shadow_img.putalpha(shadow_alpha.point(lambda p: int(p * (shadow_color[3] / 255.0))))
        shadow_shifted = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
        dy = int(round(0.022 * scale * ss))
        shadow_shifted.paste(shadow_img, (0, dy))
        shadow_shifted = shadow_shifted.filter(ImageFilter.GaussianBlur(radius=0.032 * scale * ss))
        canvas = Image.alpha_composite(canvas, shadow_shifted)

    # Bubble fill
    if tinted:
        fill = make_diagonal_gradient(
            ss,
            (245, 245, 245),
            (232, 232, 232),
            (215, 215, 215),
            glow_strength=0.0,
        )
        fill.putalpha(mask)
        canvas = Image.alpha_composite(canvas, fill)
        glyphs = draw_live_typing_glyphs(
            ss,
            scale=scale,
            y_offset=y_off,
            bar1_color=(52, 52, 52, 255),
            bar2_color=(68, 68, 68, 255),
            caret_color=(20, 20, 20, 255),
            caret_glow=None,
        )
        canvas = Image.alpha_composite(canvas, glyphs)
    elif dark_mode:
        # Dark-mode ghost-bubble aesthetic: glowing Tidepool rim + deep glass interior + luminous glyphs
        outer_glow = Image.new("RGBA", (ss, ss), (94, 230, 214, 0))
        outer_glow.putalpha(mask.point(lambda p: int(p * 0.24)))
        outer_glow = outer_glow.filter(ImageFilter.GaussianBlur(radius=0.045 * scale * ss))
        canvas = Image.alpha_composite(canvas, outer_glow)

        fill = make_diagonal_gradient(
            ss,
            (21, 56, 68),
            (18, 43, 61),
            (24, 48, 86),
            glow_center=(0.6, 0.55),
            glow_rgb=(99, 211, 198),
            glow_strength=0.18,
        )
        fill.putalpha(mask)
        canvas = Image.alpha_composite(canvas, fill)

        # Crisp luminous Tidepool border using eroded mask difference
        eroded = mask.filter(ImageFilter.MinFilter(size=max(3, int(round(0.018 * scale * ss)) | 1)))
        rim_alpha = ImageChops.subtract(mask, eroded)
        rim = make_diagonal_gradient(ss, (118, 242, 228), (99, 211, 198), (78, 166, 218), glow_strength=0.0)
        rim.putalpha(rim_alpha)
        canvas = Image.alpha_composite(canvas, rim)

        glyphs = draw_live_typing_glyphs(
            ss,
            scale=scale,
            y_offset=y_off,
            bar1_color=(216, 248, 244, 235),
            bar2_color=(165, 236, 228, 240),
            caret_color=(99, 238, 222, 255),
            caret_glow=(94, 230, 214, 150),
        )
        canvas = Image.alpha_composite(canvas, glyphs)
    else:
        # Primary Tidepool icon: bright warm-white bubble with deep teal bars & glowing live caret
        fill = make_diagonal_gradient(
            ss,
            (255, 255, 255),
            (246, 253, 252),
            (226, 245, 244),
            glow_center=(0.25, 0.25),
            glow_rgb=(255, 255, 255),
            glow_strength=0.25,
        )
        fill.putalpha(mask)
        canvas = Image.alpha_composite(canvas, fill)

        glyphs = draw_live_typing_glyphs(
            ss,
            scale=scale,
            y_offset=y_off,
            bar1_color=(11, 102, 102, 255),     # Deep Tidepool teal
            bar2_color=(24, 86, 126, 235),      # Tidepool teal-blue
            caret_color=(14, 163, 152, 255),    # Live glowing teal caret
            caret_glow=(94, 230, 214, 165),     # Soft live-glow bloom
        )
        canvas = Image.alpha_composite(canvas, glyphs)

    return canvas.resize((size, size), Image.Resampling.LANCZOS)


def render_full_icon(
    size: int,
    mark_scale: float = 1.0,
    dark_mode: bool = False,
    tinted: bool = False,
    opaque: bool = True,
) -> Image.Image:
    """Render full-bleed square icon (for iOS AppIcon, Web maskable, Android legacy)."""
    if tinted:
        bg = make_diagonal_gradient(size, (46, 46, 46), (34, 34, 34), (22, 22, 22), glow_strength=0.0)
    elif dark_mode:
        bg = make_diagonal_gradient(
            size,
            (13, 23, 33),
            (11, 16, 22),
            (16, 24, 38),
            glow_center=(0.35, 0.30),
            glow_rgb=(19, 135, 127),
            glow_strength=0.20,
            glow_radius=0.72,
        )
    else:
        bg = make_diagonal_gradient(
            size,
            (11, 107, 104),  # Tidepool accent #0B6B68
            (11, 95, 102),   # bubble-mine-start #0B5F66
            (30, 77, 126),   # bubble-mine-end #1E4D7E
            glow_center=(0.28, 0.22),
            glow_rgb=(94, 230, 214),
            glow_strength=0.26,
            glow_radius=0.72,
        )

    fg = render_foreground_mark(size, scale=mark_scale, dark_mode=dark_mode, tinted=tinted)
    out = Image.alpha_composite(bg, fg)
    return out.convert("RGB") if opaque else out


def render_rounded_icon(size: int, inset_ratio: float = 0.0, radius_ratio: float = 0.225, shadow: bool = False) -> Image.Image:
    """Render a rounded-square icon (for macOS, Windows, Web favicon/standard PWA)."""
    ss = size * 2
    canvas = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
    pad = int(round(ss * inset_ratio))
    inner = ss - 2 * pad
    full = render_full_icon(inner, mark_scale=1.0, opaque=False)

    rmask = Image.new("L", (inner, inner), 0)
    rd = ImageDraw.Draw(rmask)
    rad = int(round(inner * radius_ratio))
    rd.rounded_rectangle([0, 0, inner - 1, inner - 1], radius=rad, fill=255)

    if shadow and pad > 0:
        sh = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
        sh_box = Image.new("RGBA", (inner, inner), (6, 20, 28, 90))
        sh_box.putalpha(rmask.point(lambda p: int(p * 0.34)))
        sh.paste(sh_box, (pad, pad + int(round(inner * 0.025))))
        sh = sh.filter(ImageFilter.GaussianBlur(radius=inner * 0.032))
        canvas = Image.alpha_composite(canvas, sh)

    clipped = Image.new("RGBA", (inner, inner), (0, 0, 0, 0))
    clipped.paste(full, (0, 0), rmask)
    canvas.paste(clipped, (pad, pad), clipped)
    return canvas.resize((size, size), Image.Resampling.LANCZOS)


def write_svg_master(path: Path) -> None:
    """Write clean scalable SVG master matching the raster renders 1:1."""
    svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="bg" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#0B6B68"/>
      <stop offset="50%" stop-color="#0B5F66"/>
      <stop offset="100%" stop-color="#1E4D7E"/>
    </linearGradient>
    <radialGradient id="ambient" cx="28%" cy="22%" r="72%">
      <stop offset="0%" stop-color="#5EE6D6" stop-opacity="0.28"/>
      <stop offset="100%" stop-color="#5EE6D6" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="bubble" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="55%" stop-color="#F6FDFC"/>
      <stop offset="100%" stop-color="#E2F5F4"/>
    </linearGradient>
    <filter id="drop" x="-15%" y="-15%" width="130%" height="135%">
      <feDropShadow dx="0" dy="22" stdDeviation="24" flood-color="#061A24" flood-opacity="0.34"/>
    </filter>
    <filter id="caretGlow" x="-80%" y="-40%" width="260%" height="180%">
      <feGaussianBlur stdDeviation="16" result="blur"/>
      <feMerge>
        <feMergeNode in="blur"/>
        <feMergeNode in="SourceGraphic"/>
      </feMerge>
    </filter>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#ambient)"/>
  <g filter="url(#drop)">
    <path fill="url(#bubble)" d="M358 228 H666 C760 228 835 303 835 397 V571 C835 665 760 740 666 740 H384 L232 814 C210 824 189 808 189 784 V397 C189 303 264 228 358 228 Z"/>
  </g>
  <rect x="307" y="358" width="410" height="66" rx="33" fill="#0B6666"/>
  <rect x="307" y="520" width="220" height="66" rx="33" fill="#18567E"/>
  <rect x="579" y="467" width="46" height="172" rx="23" fill="#0EA398" filter="url(#caretGlow)"/>
</svg>
"""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(svg, encoding="utf-8")


def write_android_vectors() -> None:
    """Write Android Adaptive Icon XMLs, monochrome themed vector, notification status-bar vector, and splash XMLs."""
    res = APP / "android/app/src/main/res"
    (res / "mipmap-anydpi-v26").mkdir(parents=True, exist_ok=True)
    (res / "drawable").mkdir(parents=True, exist_ok=True)
    (res / "drawable-v21").mkdir(parents=True, exist_ok=True)
    (res / "values").mkdir(parents=True, exist_ok=True)
    (res / "values-night").mkdir(parents=True, exist_ok=True)
    (res / "values-v31").mkdir(parents=True, exist_ok=True)
    (res / "values-night-v31").mkdir(parents=True, exist_ok=True)

    # Adaptive icon descriptor (foreground PNG + gradient background vector + monochrome themed vector)
    (res / "mipmap-anydpi-v26/ic_launcher.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />
</adaptive-icon>
""",
        encoding="utf-8",
    )

    # Adaptive background gradient vector (Tidepool #0B6B68 -> #1E4D7E)
    (res / "drawable/ic_launcher_background.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:pathData="M0,0h108v108h-108z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:type="linear"
                android:startX="0"
                android:startY="0"
                android:endX="108"
                android:endY="108">
                <item android:offset="0.0" android:color="#FF0B6B68" />
                <item android:offset="0.5" android:color="#FF0B5F66" />
                <item android:offset="1.0" android:color="#FF1E4D7E" />
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M0,0h108v108h-108z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:type="radial"
                android:centerX="30"
                android:centerY="24"
                android:gradientRadius="72">
                <item android:offset="0.0" android:color="#3D5EE6D6" />
                <item android:offset="1.0" android:color="#005EE6D6" />
            </gradient>
        </aapt:attr>
    </path>
</vector>
""",
        encoding="utf-8",
    )

    # Monochrome themed icon vector (108dp canvas, safe 66dp inset, evenOdd cutouts for typing bars + caret)
    (res / "drawable/ic_launcher_monochrome.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#FFFFFFFF"
        android:fillType="evenOdd"
        android:pathData="M43.2,32.8 H64.8 C71.5,32.8 77.0,38.3 77.0,45.0 V57.4 C77.0,64.1 71.5,69.6 64.8,69.6 H45.0 L34.2,74.8 C32.6,75.5 31.0,74.4 31.0,72.7 V45.0 C31.0,38.3 36.5,32.8 43.2,32.8 Z
        M42.2,43.0 H65.8 C67.2,43.0 68.3,44.1 68.3,45.5 C68.3,46.9 67.2,48.0 65.8,48.0 H42.2 C40.8,48.0 39.7,46.9 39.7,45.5 C39.7,44.1 40.8,43.0 42.2,43.0 Z
        M42.2,54.0 H53.4 C54.8,54.0 55.9,55.1 55.9,56.5 C55.9,57.9 54.8,59.0 53.4,59.0 H42.2 C40.8,59.0 39.7,57.9 39.7,56.5 C39.7,55.1 40.8,54.0 42.2,54.0 Z
        M60.4,51.1 C61.6,51.1 62.5,52.0 62.5,53.2 V59.8 C62.5,61.0 61.6,61.9 60.4,61.9 C59.2,61.9 58.3,61.0 58.3,59.8 V53.2 C58.3,52.0 59.2,51.1 60.4,51.1 Z" />
</vector>
""",
        encoding="utf-8",
    )

    # Monochrome Android status-bar notification icon (24dp, pure white alpha-only with negative-space glyphs)
    (res / "drawable/ic_stat_yappitron.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24">
    <path
        android:fillColor="#FFFFFFFF"
        android:fillType="evenOdd"
        android:pathData="M7.2,3.0 H16.8 C19.7,3.0 22.0,5.3 22.0,8.2 V13.6 C22.0,16.5 19.7,18.8 16.8,18.8 H8.2 L3.4,21.1 C2.7,21.4 2.0,20.9 2.0,20.2 V8.2 C2.0,5.3 4.3,3.0 7.2,3.0 Z
        M6.9,7.6 H17.1 C17.7,7.6 18.2,8.1 18.2,8.7 C18.2,9.3 17.7,9.8 17.1,9.8 H6.9 C6.3,9.8 5.8,9.3 5.8,8.7 C5.8,8.1 6.3,7.6 6.9,7.6 Z
        M6.9,12.4 H11.8 C12.4,12.4 12.9,12.9 12.9,13.5 C12.9,14.1 12.4,14.6 11.8,14.6 H6.9 C6.3,14.6 5.8,14.1 5.8,13.5 C5.8,12.9 6.3,12.4 6.9,12.4 Z
        M15.1,11.1 C15.7,11.1 16.1,11.5 16.1,12.1 V14.9 C16.1,15.5 15.7,15.9 15.1,15.9 C14.5,15.9 14.1,15.5 14.1,14.9 V12.1 C14.1,11.5 14.5,11.1 15.1,11.1 Z" />
</vector>
""",
        encoding="utf-8",
    )

    # Android 12+ Splash icon (inset inside 288dp circle safe zone, matching Tidepool bubble)
    (res / "drawable/splash_icon.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="288dp"
    android:height="288dp"
    android:viewportWidth="288"
    android:viewportHeight="288">
    <!-- Centered 112dp Tidepool rounded square inside the 192dp Android 12+ safe circle -->
    <path android:pathData="M112,88 H176 C189.3,88 200,98.7 200,112 V176 C200,189.3 189.3,200 176,200 H112 C98.7,200 88,189.3 88,176 V112 C88,98.7 98.7,88 112,88 Z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:type="linear"
                android:startX="88"
                android:startY="88"
                android:endX="200"
                android:endY="200">
                <item android:offset="0.0" android:color="#FF0B6B68" />
                <item android:offset="0.5" android:color="#FF0B5F66" />
                <item android:offset="1.0" android:color="#FF1E4D7E" />
            </gradient>
        </aapt:attr>
    </path>
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="M127.2,112.9 H160.8 C171.1,112.9 179.3,121.1 179.3,131.4 V150.5 C179.3,160.8 171.1,169.0 160.8,169.0 H130.0 L113.4,177.1 C111.0,178.2 108.7,176.4 108.7,173.8 V131.4 C108.7,121.1 116.9,112.9 127.2,112.9 Z" />
    <path
        android:fillColor="#FF0B6666"
        android:pathData="M126.0,128.7 H162.1 C164.2,128.7 165.9,130.4 165.9,132.5 C165.9,134.6 164.2,136.3 162.1,136.3 H126.0 C123.9,136.3 122.2,134.6 122.2,132.5 C122.2,130.4 123.9,128.7 126.0,128.7 Z" />
    <path
        android:fillColor="#FF18567E"
        android:pathData="M126.0,145.5 H143.1 C145.2,145.5 146.9,147.2 146.9,149.3 C146.9,151.4 145.2,153.1 143.1,153.1 H126.0 C123.9,153.1 122.2,151.4 122.2,149.3 C122.2,147.2 123.9,145.5 126.0,145.5 Z" />
    <path
        android:fillColor="#FF0EA398"
        android:pathData="M153.5,141.1 C155.3,141.1 156.7,142.5 156.7,144.3 V154.3 C156.7,156.1 155.3,157.5 153.5,157.5 C151.7,157.5 150.3,156.1 150.3,154.3 V144.3 C150.3,142.5 151.7,141.1 153.5,141.1 Z" />
</vector>
""",
        encoding="utf-8",
    )

    # Light & Dark color resources matching Tidepool canvas
    (res / "values/colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="launch_background">#F7F6F2</color>
    <color name="ic_launcher_accent">#0B6B68</color>
</resources>
""",
        encoding="utf-8",
    )
    (res / "values-night/colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="launch_background">#0B1016</color>
    <color name="ic_launcher_accent">#63D3C6</color>
</resources>
""",
        encoding="utf-8",
    )

    # Legacy & v21 launch backgrounds
    launch_bg = """<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@color/launch_background" />
    <item
        android:width="96dp"
        android:height="96dp"
        android:gravity="center"
        android:drawable="@drawable/splash_mark" />
</layer-list>
"""
    (res / "drawable/splash_mark.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="96dp"
    android:height="96dp"
    android:viewportWidth="96"
    android:viewportHeight="96">
    <path android:pathData="M22,0 H74 C86.2,0 96,9.8 96,22 V74 C96,86.2 86.2,96 74,96 H22 C9.8,96 0,86.2 0,74 V22 C0,9.8 9.8,0 22,0 Z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:type="linear"
                android:startX="0"
                android:startY="0"
                android:endX="96"
                android:endY="96">
                <item android:offset="0.0" android:color="#FF0B6B68" />
                <item android:offset="0.5" android:color="#FF0B5F66" />
                <item android:offset="1.0" android:color="#FF1E4D7E" />
            </gradient>
        </aapt:attr>
    </path>
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="M33.6,21.4 H62.4 C71.2,21.4 78.3,28.4 78.3,37.2 V53.5 C78.3,62.3 71.2,69.4 62.4,69.4 H36.0 L21.8,76.3 C19.7,77.3 17.7,75.8 17.7,73.5 V37.2 C17.7,28.4 24.8,21.4 33.6,21.4 Z" />
    <path
        android:fillColor="#FF0B6666"
        android:pathData="M32.5,34.9 H63.5 C65.3,34.9 66.8,36.4 66.8,38.2 C66.8,40.0 65.3,41.4 63.5,41.4 H32.5 C30.7,41.4 29.3,40.0 29.3,38.2 C29.3,36.4 30.7,34.9 32.5,34.9 Z" />
    <path
        android:fillColor="#FF18567E"
        android:pathData="M32.5,49.3 H47.2 C49.0,49.3 50.4,50.8 50.4,52.6 C50.4,54.4 49.0,55.8 47.2,55.8 H32.5 C30.7,55.8 29.3,54.4 29.3,52.6 C29.3,50.8 30.7,49.3 32.5,49.3 Z" />
    <path
        android:fillColor="#FF0EA398"
        android:pathData="M56.2,45.6 C57.7,45.6 58.9,46.8 58.9,48.3 V56.8 C58.9,58.3 57.7,59.5 56.2,59.5 C54.7,59.5 53.4,58.3 53.4,56.8 V48.3 C53.4,46.8 54.7,45.6 56.2,45.6 Z" />
</vector>
""",
        encoding="utf-8",
    )
    (res / "drawable/launch_background.xml").write_text(launch_bg, encoding="utf-8")
    (res / "drawable-v21/launch_background.xml").write_text(launch_bg, encoding="utf-8")

    # Styles (pre-31 & Android 12+ v31 light + night)
    (res / "values/styles.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="LaunchTheme" parent="@android:style/Theme.Light.NoTitleBar">
        <item name="android:windowBackground">@drawable/launch_background</item>
    </style>
    <style name="NormalTheme" parent="@android:style/Theme.Light.NoTitleBar">
        <item name="android:windowBackground">@color/launch_background</item>
    </style>
</resources>
""",
        encoding="utf-8",
    )
    (res / "values-night/styles.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="LaunchTheme" parent="@android:style/Theme.Black.NoTitleBar">
        <item name="android:windowBackground">@drawable/launch_background</item>
    </style>
    <style name="NormalTheme" parent="@android:style/Theme.Black.NoTitleBar">
        <item name="android:windowBackground">@color/launch_background</item>
    </style>
</resources>
""",
        encoding="utf-8",
    )
    (res / "values-v31/styles.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="LaunchTheme" parent="@android:style/Theme.Light.NoTitleBar">
        <item name="android:windowSplashScreenBackground">@color/launch_background</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_icon</item>
    </style>
    <style name="NormalTheme" parent="@android:style/Theme.Light.NoTitleBar">
        <item name="android:windowBackground">@color/launch_background</item>
    </style>
</resources>
""",
        encoding="utf-8",
    )
    (res / "values-night-v31/styles.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="LaunchTheme" parent="@android:style/Theme.Black.NoTitleBar">
        <item name="android:windowSplashScreenBackground">@color/launch_background</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_icon</item>
    </style>
    <style name="NormalTheme" parent="@android:style/Theme.Black.NoTitleBar">
        <item name="android:windowBackground">@color/launch_background</item>
    </style>
</resources>
""",
        encoding="utf-8",
    )


def write_ios_assets(master_light: Image.Image, master_dark: Image.Image, master_tinted: Image.Image) -> None:
    """Export all iOS AppIcon sizes + dark/tinted iOS 18+ variants + dark/light LaunchScreen."""
    xcassets = APP / "ios/Runner/Assets.xcassets"
    appicon = xcassets / "AppIcon.appiconset"

    # Legacy + universal sizes required by Contents.json
    ios_sizes = [
        ("Icon-App-20x20@1x.png", 20),
        ("Icon-App-20x20@2x.png", 40),
        ("Icon-App-20x20@3x.png", 60),
        ("Icon-App-29x29@1x.png", 29),
        ("Icon-App-29x29@2x.png", 58),
        ("Icon-App-29x29@3x.png", 87),
        ("Icon-App-40x40@1x.png", 40),
        ("Icon-App-40x40@2x.png", 80),
        ("Icon-App-40x40@3x.png", 120),
        ("Icon-App-60x60@2x.png", 120),
        ("Icon-App-60x60@3x.png", 180),
        ("Icon-App-76x76@1x.png", 76),
        ("Icon-App-76x76@2x.png", 152),
        ("Icon-App-83.5x83.5@2x.png", 167),
        ("Icon-App-1024x1024@1x.png", 1024),
    ]
    for fname, px in ios_sizes:
        master_light.resize((px, px), Image.Resampling.LANCZOS).convert("RGB").save(
            appicon / fname, format="PNG", optimize=True
        )

    # iOS 18+ Dark and Tinted 1024x1024 universal variants
    master_dark.resize((1024, 1024), Image.Resampling.LANCZOS).convert("RGB").save(
        appicon / "Icon-App-1024x1024@1x-dark.png", format="PNG", optimize=True
    )
    master_tinted.resize((1024, 1024), Image.Resampling.LANCZOS).convert("RGB").save(
        appicon / "Icon-App-1024x1024@1x-tinted.png", format="PNG", optimize=True
    )

    contents = {
        "images": [
            {"size": "20x20", "idiom": "iphone", "filename": "Icon-App-20x20@2x.png", "scale": "2x"},
            {"size": "20x20", "idiom": "iphone", "filename": "Icon-App-20x20@3x.png", "scale": "3x"},
            {"size": "29x29", "idiom": "iphone", "filename": "Icon-App-29x29@1x.png", "scale": "1x"},
            {"size": "29x29", "idiom": "iphone", "filename": "Icon-App-29x29@2x.png", "scale": "2x"},
            {"size": "29x29", "idiom": "iphone", "filename": "Icon-App-29x29@3x.png", "scale": "3x"},
            {"size": "40x40", "idiom": "iphone", "filename": "Icon-App-40x40@2x.png", "scale": "2x"},
            {"size": "40x40", "idiom": "iphone", "filename": "Icon-App-40x40@3x.png", "scale": "3x"},
            {"size": "60x60", "idiom": "iphone", "filename": "Icon-App-60x60@2x.png", "scale": "2x"},
            {"size": "60x60", "idiom": "iphone", "filename": "Icon-App-60x60@3x.png", "scale": "3x"},
            {"size": "20x20", "idiom": "ipad", "filename": "Icon-App-20x20@1x.png", "scale": "1x"},
            {"size": "20x20", "idiom": "ipad", "filename": "Icon-App-20x20@2x.png", "scale": "2x"},
            {"size": "29x29", "idiom": "ipad", "filename": "Icon-App-29x29@1x.png", "scale": "1x"},
            {"size": "29x29", "idiom": "ipad", "filename": "Icon-App-29x29@2x.png", "scale": "2x"},
            {"size": "40x40", "idiom": "ipad", "filename": "Icon-App-40x40@1x.png", "scale": "1x"},
            {"size": "40x40", "idiom": "ipad", "filename": "Icon-App-40x40@2x.png", "scale": "2x"},
            {"size": "76x76", "idiom": "ipad", "filename": "Icon-App-76x76@1x.png", "scale": "1x"},
            {"size": "76x76", "idiom": "ipad", "filename": "Icon-App-76x76@2x.png", "scale": "2x"},
            {"size": "83.5x83.5", "idiom": "ipad", "filename": "Icon-App-83.5x83.5@2x.png", "scale": "2x"},
            {"size": "1024x1024", "idiom": "ios-marketing", "filename": "Icon-App-1024x1024@1x.png", "scale": "1x"},
            {
                "appearances": [{"appearance": "luminosity", "value": "dark"}],
                "filename": "Icon-App-1024x1024@1x-dark.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            },
            {
                "appearances": [{"appearance": "luminosity", "value": "tinted"}],
                "filename": "Icon-App-1024x1024@1x-tinted.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            },
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (appicon / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")

    # Adaptive light/dark LaunchBackground ColorSet
    colorset = xcassets / "LaunchBackground.colorset"
    colorset.mkdir(parents=True, exist_ok=True)
    color_contents = {
        "colors": [
            {
                "color": {
                    "color-space": "srgb",
                    "components": {"alpha": "1.000", "blue": "0.949", "green": "0.965", "red": "0.969"},
                },
                "idiom": "universal",
            },
            {
                "appearances": [{"appearance": "luminosity", "value": "dark"}],
                "color": {
                    "color-space": "srgb",
                    "components": {"alpha": "1.000", "blue": "0.086", "green": "0.063", "red": "0.043"},
                },
                "idiom": "universal",
            },
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (colorset / "Contents.json").write_text(json.dumps(color_contents, indent=2) + "\n", encoding="utf-8")

    # LaunchImage brand mark (84pt -> 84px / 168px / 252px)
    launch_set = xcassets / "LaunchImage.imageset"
    launch_mark = render_rounded_icon(252, inset_ratio=0.0, radius_ratio=0.26, shadow=False)
    for fname, px in [("LaunchImage.png", 84), ("LaunchImage@2x.png", 168), ("LaunchImage@3x.png", 252)]:
        launch_mark.resize((px, px), Image.Resampling.LANCZOS).save(launch_set / fname, format="PNG", optimize=True)

    # Update LaunchScreen.storyboard to use LaunchBackground named color (no white flash in Dark Mode!)
    storyboard = APP / "ios/Runner/Base.lproj/LaunchScreen.storyboard"
    storyboard.write_text(
        """<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="23094" targetRuntime="iOS.CocoaTouch" propertyAccessControl="none" useAutolayout="YES" launchScreen="YES" useTraitCollections="YES" colorMatched="YES" initialViewController="01J-lp-oVM">
    <device id="retina6_12" orientation="portrait" appearance="light"/>
    <dependencies>
        <deployment identifier="iOS"/>
        <plugIn identifier="com.apple.InterfaceBuilder.IBCocoaTouchPlugin" version="23084"/>
        <capability name="Named colors" minToolsVersion="9.0"/>
        <capability name="documents saved in the Xcode 8 format" minToolsVersion="8.0"/>
    </dependencies>
    <scenes>
        <!--View Controller-->
        <scene sceneID="EHf-IW-A2E">
            <objects>
                <viewController id="01J-lp-oVM" sceneMemberID="viewController">
                    <layoutGuides>
                        <viewControllerLayoutGuide type="top" id="Ydg-fD-yQy"/>
                        <viewControllerLayoutGuide type="bottom" id="xbc-2k-c8Z"/>
                    </layoutGuides>
                    <view key="view" contentMode="scaleToFill" id="Ze5-6b-2t3">
                        <rect key="frame" x="0.0" y="0.0" width="393" height="852"/>
                        <autoresizingMask key="autoresizingMask" widthSizable="YES" heightSizable="YES"/>
                        <subviews>
                            <imageView clipsSubviews="YES" userInteractionEnabled="NO" contentMode="scaleAspectFit" image="LaunchImage" translatesAutoresizingMaskIntoConstraints="NO" id="YRO-k0-Ey4">
                                <rect key="frame" x="154.66666666666666" y="384" width="84" height="84"/>
                                <constraints>
                                    <constraint firstAttribute="width" constant="84" id="w-launch-84"/>
                                    <constraint firstAttribute="height" constant="84" id="h-launch-84"/>
                                </constraints>
                            </imageView>
                        </subviews>
                        <color key="backgroundColor" name="LaunchBackground"/>
                        <constraints>
                            <constraint firstItem="YRO-k0-Ey4" firstAttribute="centerX" secondItem="Ze5-6b-2t3" secondAttribute="centerX" id="1a2-6s-vTC"/>
                            <constraint firstItem="YRO-k0-Ey4" firstAttribute="centerY" secondItem="Ze5-6b-2t3" secondAttribute="centerY" id="4X2-HB-R7a"/>
                        </constraints>
                    </view>
                </viewController>
                <placeholder placeholderIdentifier="IBFirstResponder" id="iYj-Kq-Ea1" userLabel="First Responder" sceneMemberID="firstResponder"/>
            </objects>
            <point key="canvasLocation" x="53" y="375"/>
        </scene>
    </scenes>
    <resources>
        <image name="LaunchImage" width="84" height="84"/>
        <namedColor name="LaunchBackground">
            <color red="0.96862745098039216" green="0.96470588235294119" blue="0.94901960784313721" alpha="1" colorSpace="custom" customColorSpace="sRGB"/>
        </namedColor>
    </resources>
</document>
""",
        encoding="utf-8",
    )


def write_android_bitmaps(master_light: Image.Image) -> None:
    """Export Android legacy mipmap icons and adaptive foreground PNGs (scaled inside 66/108 safe zone)."""
    res = APP / "android/app/src/main/res"
    legacy_rounded = render_rounded_icon(512, inset_ratio=0.04, radius_ratio=0.225, shadow=True)
    # Adaptive foreground: 108dp canvas, safe circle = 66dp; mark_scale = 0.78 keeps 100% of bubble+tail inside safe circle
    adaptive_fg = render_foreground_mark(432, scale=0.78, dark_mode=False, tinted=False)

    legacy_densities = [
        ("mipmap-mdpi", 48, 108),
        ("mipmap-hdpi", 72, 162),
        ("mipmap-xhdpi", 96, 216),
        ("mipmap-xxhdpi", 144, 324),
        ("mipmap-xxxhdpi", 192, 432),
    ]
    for folder, legacy_px, fg_px in legacy_densities:
        d = res / folder
        d.mkdir(parents=True, exist_ok=True)
        legacy_rounded.resize((legacy_px, legacy_px), Image.Resampling.LANCZOS).save(
            d / "ic_launcher.png", format="PNG", optimize=True
        )
        adaptive_fg.resize((fg_px, fg_px), Image.Resampling.LANCZOS).save(
            d / "ic_launcher_foreground.png", format="PNG", optimize=True
        )


def write_web_and_desktop_assets(master_light: Image.Image) -> None:
    """Export Web PWA/favicon, macOS AppIcon, Windows .ico, and master archive assets."""
    # Master archive
    icon_dir = APP / "assets/icon"
    icon_dir.mkdir(parents=True, exist_ok=True)
    master_light.save(icon_dir / "yappitron-icon-1024.png", format="PNG", optimize=True)
    master_light.resize((512, 512), Image.Resampling.LANCZOS).save(
        icon_dir / "yappitron-play-512.png", format="PNG", optimize=True
    )
    write_svg_master(icon_dir / "yappitron-icon.svg")

    # Web icons
    web_dir = APP / "web"
    web_icons = web_dir / "icons"
    web_icons.mkdir(parents=True, exist_ok=True)

    rounded_512 = render_rounded_icon(512, inset_ratio=0.0, radius_ratio=0.225, shadow=False)
    rounded_512.resize((64, 64), Image.Resampling.LANCZOS).save(web_dir / "favicon.png", format="PNG", optimize=True)
    rounded_512.resize((192, 192), Image.Resampling.LANCZOS).save(web_icons / "Icon-192.png", format="PNG", optimize=True)
    rounded_512.save(web_icons / "Icon-512.png", format="PNG", optimize=True)

    # Maskable web icons: full-bleed background with motif scaled inside 80% safe zone
    maskable = render_full_icon(512, mark_scale=0.80, opaque=True)
    maskable.resize((192, 192), Image.Resampling.LANCZOS).save(
        web_icons / "Icon-maskable-192.png", format="PNG", optimize=True
    )
    maskable.save(web_icons / "Icon-maskable-512.png", format="PNG", optimize=True)

    # macOS AppIcon (Apple Big Sur+ squircle with ~10% optical inset & soft elevation shadow)
    mac_dir = APP / "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    mac_master = render_rounded_icon(1024, inset_ratio=0.098, radius_ratio=0.225, shadow=True)
    for px in [16, 32, 64, 128, 256, 512, 1024]:
        mac_master.resize((px, px), Image.Resampling.LANCZOS).save(
            mac_dir / f"app_icon_{px}.png", format="PNG", optimize=True
        )

    # Windows multi-size .ico
    win_ico = APP / "windows/runner/resources/app_icon.ico"
    win_master = render_rounded_icon(256, inset_ratio=0.04, radius_ratio=0.225, shadow=True)
    win_master.save(
        win_ico,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )


def write_preview_sheet(
    master_light: Image.Image, master_dark: Image.Image, master_tinted: Image.Image, out_path: Path
) -> None:
    """Create a visual verification contact sheet across sizes, masks, and light/dark wallpapers."""
    W, H = 1200, 620
    sheet = Image.new("RGB", (W, H), (247, 246, 242))
    # Right half dark wallpaper backdrop
    draw = ImageDraw.Draw(sheet)
    draw.rectangle([W // 2, 0, W, H], fill=(11, 16, 22))

    def paste_masked(img: Image.Image, xy: tuple[int, int], sz: int, shape: str) -> None:
        r = img.resize((sz, sz), Image.Resampling.LANCZOS).convert("RGBA")
        mask = Image.new("L", (sz, sz), 0)
        md = ImageDraw.Draw(mask)
        if shape == "squircle":
            md.rounded_rectangle([0, 0, sz - 1, sz - 1], radius=int(sz * 0.225), fill=255)
        elif shape == "circle":
            md.ellipse([0, 0, sz - 1, sz - 1], fill=255)
        else:
            md.rectangle([0, 0, sz - 1, sz - 1], fill=255)
        sheet.paste(r, xy, mask)

    # Light half: large iOS squircle, Android circle adaptive preview, small launcher sizes (60, 32, 16)
    paste_masked(master_light, (50, 50), 220, "squircle")
    adaptive_full = render_full_icon(220, mark_scale=0.78, opaque=True)
    paste_masked(adaptive_full, (320, 50), 220, "circle")
    paste_masked(master_light, (50, 330), 120, "squircle")
    paste_masked(master_light, (210, 360), 60, "squircle")
    paste_masked(master_light, (305, 374), 32, "squircle")
    paste_masked(master_light, (370, 382), 16, "squircle")
    # macOS rounded icon preview
    mac = render_rounded_icon(140, inset_ratio=0.098, radius_ratio=0.225, shadow=True)
    sheet.paste(mac, (420, 320), mac)

    # Dark half: iOS Dark variant, iOS Tinted variant, primary light icon on dark wallpaper, small dark sizes
    paste_masked(master_dark, (650, 50), 220, "squircle")
    paste_masked(master_tinted, (920, 50), 220, "squircle")
    paste_masked(master_light, (650, 330), 120, "squircle")
    paste_masked(master_dark, (810, 360), 60, "squircle")
    paste_masked(master_dark, (905, 374), 32, "squircle")
    paste_masked(master_dark, (970, 382), 16, "squircle")
    paste_masked(adaptive_full, (1030, 330), 120, "circle")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(out_path, format="PNG")


def main() -> None:
    master_light = render_full_icon(1024, mark_scale=1.0, dark_mode=False, tinted=False, opaque=True)
    master_dark = render_full_icon(1024, mark_scale=1.0, dark_mode=True, tinted=False, opaque=True)
    master_tinted = render_full_icon(1024, mark_scale=1.0, dark_mode=False, tinted=True, opaque=True)

    write_ios_assets(master_light, master_dark, master_tinted)
    write_android_vectors()
    write_android_bitmaps(master_light)
    write_web_and_desktop_assets(master_light)

    preview = Path("/tmp/opencode/yappitron-icon-preview.png")
    write_preview_sheet(master_light, master_dark, master_tinted, preview)
    print(f"Generated all Yappitron icons & splash assets. Preview: {preview}")


if __name__ == "__main__":
    main()
