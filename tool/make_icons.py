"""Draws the app icon (classipod-icon.svg, the blue Wi-Fi version) at every
size both apps need. The SVG uses a 120x120 viewBox; this redraws the same
shapes with Pillow, 4x supersampled, since no SVG renderer is installed.

    python tool/make_icons.py            writes the Android and Windows icons
"""

import os
import sys
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BG = "#2A3439"
BLUE = "#0A84FF"
SS = 4  # supersampling


def _rgba(hex_, alpha=255):
    h = hex_.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) + (alpha,)


def draw(size, canvas=None, box=None, background=True, mono=False):
    """Renders the icon. `box` = (x, y, side) in canvas pixels where the
    120-unit viewBox goes (default: the whole canvas)."""
    canvas = canvas or size
    big = canvas * SS
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    bx, by, side = box or (0, 0, size)
    k = side * SS / 120.0
    ox, oy = bx * SS, by * SS

    def p(x, y):
        return (ox + x * k, oy + y * k)

    def rect(x, y, w, h, r, fill):
        d.rounded_rectangle([p(x, y), p(x + w, y + h)], radius=r * k, fill=fill)

    def circle(cx, cy, r, fill):
        d.ellipse([p(cx - r, cy - r), p(cx + r, cy + r)], fill=fill)

    def arc(cx, cy, r, width, fill):
        # Quarter arc from straight up to straight right, round caps.
        # Pillow draws the stroke inside the box; centre it on the radius like SVG.
        o = r + width / 2
        d.arc([p(cx - o, cy - o), p(cx + o, cy + o)], start=270, end=360, fill=fill, width=round(width * k))
        for (x, y) in ((cx, cy - r), (cx + r, cy)):
            circle(x, y, width / 2, fill)

    def line(points, width, fill):
        pts = [p(x, y) for x, y in points]
        d.line(pts, fill=fill, width=round(width * k), joint="curve")
        for x, y in points:
            circle(x, y, width / 2, fill)

    d = ImageDraw.Draw(img)
    white = (255, 255, 255, 255)
    clear = (0, 0, 0, 0)
    if background and not mono:
        rect(0, 0, 120, 120, 26, _rgba(BG))

    # Wi-Fi waves (the outer one at 60%).
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    arc(80, 34, 22, 4, white if mono else _rgba(BLUE, 153))
    img = Image.alpha_composite(img, layer)
    d = ImageDraw.Draw(img)
    arc(80, 34, 12, 4, white if mono else _rgba(BLUE))

    # The player.
    rect(22, 22, 54, 84, 9, white if mono else _rgba("#D3D1C7"))
    rect(28.5, 28.5, 41, 30, 3, clear if mono else _rgba("#F4F6F8"))
    if not mono:
        rect(33, 47, 32, 5, 2.5, _rgba("#C9D3DC"))
    rect(33, 47, 19, 5, 2.5, white if mono else _rgba(BLUE))
    line([(41, 39), (53, 39)], 2.4, white if mono else _rgba(BLUE))
    line([(50, 35.5), (53.5, 39), (50, 42.5)], 2.4, white if mono else _rgba(BLUE))
    circle(49, 83, 17, clear if mono else _rgba("#F1EFE8"))
    circle(49, 83, 6.5, white if mono else _rgba("#D3D1C7"))

    return img.resize((canvas, canvas), Image.LANCZOS)


def android(res):
    dens = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}
    for name, f in dens.items():
        folder = os.path.join(res, f"mipmap-{name}")
        legacy = round(48 * f)
        draw(legacy).save(os.path.join(folder, "ic_launcher.png"))
        layer = round(108 * f)
        # Adaptive icon: the visible part is the middle 72 of 108 dp, which is
        # where the 120-unit design goes (as in the round preview).
        inset = round(18 * f)
        box = (inset, inset, layer - 2 * inset)
        Image.new("RGBA", (layer, layer), _rgba(BG)).save(os.path.join(folder, "ic_launcher_background.png"))
        draw(layer, canvas=layer, box=box, background=False).save(os.path.join(folder, "ic_launcher_foreground.png"))
        draw(layer, canvas=layer, box=box, background=False, mono=True).save(
            os.path.join(folder, "ic_launcher_monochrome.png"))


def windows(ico_path, png_path):
    sizes = [16, 24, 32, 48, 64, 128, 256]
    images = [draw(s) for s in sizes]
    images[-1].save(ico_path, sizes=[(s, s) for s in sizes], append_images=images[:-1])
    draw(256).save(png_path)


if __name__ == "__main__":
    android(os.path.join(ROOT, "classipod", "android", "app", "src", "main", "res"))
    os.makedirs(os.path.join(ROOT, "desktop", "assets"), exist_ok=True)
    windows(os.path.join(ROOT, "desktop", "windows", "runner", "resources", "app_icon.ico"),
            os.path.join(ROOT, "desktop", "assets", "app_icon.png"))
    preview = Image.new("RGBA", (760, 300), (255, 255, 255, 255))
    preview.alpha_composite(draw(256), (20, 22))
    fg = draw(324, canvas=324, box=(54, 54, 216), background=False)
    roundbg = Image.new("RGBA", (324, 324), (0, 0, 0, 0))
    ImageDraw.Draw(roundbg).ellipse([54, 54, 270, 270], fill=_rgba(BG))
    roundbg.alpha_composite(fg)
    preview.alpha_composite(roundbg.crop((44, 44, 280, 280)).resize((256, 256)), (296, 22))
    preview.alpha_composite(draw(48), (580, 60))
    preview.alpha_composite(draw(16), (650, 76))
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "icon-preview.png")
    preview.save(out)
    print("ok", out)
