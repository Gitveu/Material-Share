"""Generate round Material 3 (MD3) two-tone Quick Share icons for Windows, macOS, Linux, and tray."""

import math
import os
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def render_md3_round_quick_share_icon(size: int = 1024) -> Image.Image:
    scale = 4
    w = h = size * scale
    cx = cy = w / 2.0

    # 1. Crisp circular MD3 tonal primaryContainer background (#DCEAFF -> #C4DBFC)
    margin = int(w * 0.04)
    mask = Image.new("L", (w, h), 0)
    mask_draw = ImageDraw.Draw(mask)
    mask_draw.ellipse((margin, margin, w - margin, h - margin), fill=255)

    grad = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    grad_draw = ImageDraw.Draw(grad)
    top_rgb = (220, 234, 255)  # MD3 light primaryContainer top
    bot_rgb = (196, 219, 252)  # MD3 light primaryContainer bottom
    for y in range(h):
        t = y / (h - 1)
        r = int(top_rgb[0] * (1 - t) + bot_rgb[0] * t)
        g = int(top_rgb[1] * (1 - t) + bot_rgb[1] * t)
        b = int(top_rgb[2] * (1 - t) + bot_rgb[2] * t)
        grad_draw.line([(0, y), (w, y)], fill=(r, g, b, 255))

    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    img.paste(grad, (0, 0), mask)

    # 2. Quick Share opposing curved arrows in crisp MD3 two-tone blues
    glyph = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glyph)

    stroke = int(w * 0.062)
    cap_r = stroke / 2.0
    arc_r = w * 0.285

    # MD3 onPrimaryContainer (#062E6F) & primary (#1A73E8)
    color_top = (8, 66, 160, 255)      # #0842A0
    color_bottom = (26, 115, 232, 255)  # #1A73E8

    def draw_round_polyline(pts, color):
        if len(pts) < 2:
            return
        gd.line(pts, fill=color, width=stroke, joint="curve")
        for px, py in pts:
            gd.ellipse((px - cap_r, py - cap_r, px + cap_r, py + cap_r), fill=color)

    def draw_quick_share_half(flip: bool, color):
        sgn = -1.0 if flip else 1.0

        def pt(x_norm: float, y_norm: float):
            return (cx + sgn * x_norm * w, cy + sgn * y_norm * w)

        start_deg = -7.0
        end_deg = -161.0
        arc_pts = []
        n_arc = 140
        for i in range(n_arc + 1):
            deg = start_deg + (end_deg - start_deg) * (i / n_arc)
            rad = math.radians(deg)
            x = (arc_r / w) * math.cos(rad)
            y = (arc_r / w) * math.sin(rad)
            arc_pts.append(pt(x, y))

        shaft_y = (arc_r / w) * math.sin(math.radians(end_deg))
        tip_x = 0.018
        arc_pts.append(pt(tip_x, shaft_y))
        draw_round_polyline(arc_pts, color)

        head_dx = 0.076
        head_dy = 0.072
        chevron = [
            pt(tip_x - head_dx, shaft_y - head_dy),
            pt(tip_x, shaft_y),
            pt(tip_x - head_dx, shaft_y + head_dy),
        ]
        draw_round_polyline(chevron, color)

    draw_quick_share_half(flip=False, color=color_top)
    draw_quick_share_half(flip=True, color=color_bottom)

    img = Image.alpha_composite(img, glyph)
    return img.resize((size, size), Image.Resampling.LANCZOS)


def main():
    master = render_md3_round_quick_share_icon(1024)

    assets_dir = os.path.join(ROOT, "assets", "icons")
    os.makedirs(assets_dir, exist_ok=True)
    png_path = os.path.join(assets_dir, "app_icon.png")
    ico_asset_path = os.path.join(assets_dir, "app_icon.ico")
    master.resize((512, 512), Image.Resampling.LANCZOS).save(png_path)

    ico_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    master.save(ico_asset_path, format="ICO", sizes=ico_sizes)

    win_ico = os.path.join(ROOT, "windows", "runner", "resources", "app_icon.ico")
    master.save(win_ico, format="ICO", sizes=ico_sizes)

    linux_assets = os.path.join(ROOT, "linux", "assets")
    os.makedirs(linux_assets, exist_ok=True)
    master.resize((512, 512), Image.Resampling.LANCZOS).save(
        os.path.join(linux_assets, "app_icon.png")
    )

    mac_dir = os.path.join(
        ROOT, "macos", "Runner", "Assets.xcassets", "AppIcon.appiconset"
    )
    if os.path.isdir(mac_dir):
        for s in (16, 32, 64, 128, 256, 512, 1024):
            out_mac = os.path.join(mac_dir, f"app_icon_{s}.png")
            master.resize((s, s), Image.Resampling.LANCZOS).save(out_mac)

    # Inno Setup modern wizard sidebar (328x628 HiDPI) & small header icon (110x116)
    installer_dir = os.path.join(ROOT, "windows", "installer")
    os.makedirs(installer_dir, exist_ok=True)

    sw, sh = 328, 628
    sidebar = Image.new("RGBA", (sw, sh), (24, 30, 44, 255))
    sd = ImageDraw.Draw(sidebar)
    top_bg = (22, 33, 56)
    bot_bg = (15, 22, 36)
    for y in range(sh):
        t = y / (sh - 1)
        r = int(top_bg[0] * (1 - t) + bot_bg[0] * t)
        g = int(top_bg[1] * (1 - t) + bot_bg[1] * t)
        b = int(top_bg[2] * (1 - t) + bot_bg[2] * t)
        sd.line([(0, y), (sw, y)], fill=(r, g, b, 255))

    # Subtle MD3 tonal accent rings on sidebar
    overlay = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    od = ImageDraw.Draw(overlay)
    od.ellipse((-90, -80, 260, 270), fill=(168, 199, 250, 20))
    od.ellipse((90, 390, 440, 740), fill=(26, 115, 232, 26))
    sidebar = Image.alpha_composite(sidebar, overlay)

    badge = master.resize((172, 172), Image.Resampling.LANCZOS)
    sidebar.alpha_composite(badge, ((sw - 172) // 2, (sh - 172) // 2 - 24))
    sidebar.convert("RGB").save(os.path.join(installer_dir, "wizard_sidebar.bmp"), format="BMP")

    small = Image.new("RGBA", (110, 116), (0, 0, 0, 0))
    small_icon = master.resize((96, 96), Image.Resampling.LANCZOS)
    small.alpha_composite(small_icon, (7, 10))
    small.save(os.path.join(installer_dir, "wizard_small.png"), format="PNG")

    print("Generated round MD3 two-tone Quick Share icons and Inno Setup artwork.")


if __name__ == "__main__":
    main()
