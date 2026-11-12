#!/usr/bin/env python3
"""Generates Fade's app icon: a frosted-glass checkmark fading in from the
left, raised off a green plate with a lit top edge and a soft shadow."""
import os, shutil, subprocess
from PIL import Image, ImageDraw, ImageFilter, ImageChops

S = 1024                      # master canvas
INSET = int(S * 0.09)         # macOS icons float inside their canvas
BOX = S - INSET * 2
RADIUS = int(BOX * 0.2237)    # Apple's corner-radius ratio

TOP = (52, 199, 89)           # green
BOTTOM = (30, 150, 70)        # deeper green


def vgrad(top, bottom):
    g = Image.new("RGBA", (1, S))
    for y in range(S):
        t = y / (S - 1)
        g.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    return g.resize((S, S))


def rounded(box, radius):
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle(box, radius, fill=255)
    return m


def column(f):
    """A full-canvas L mask whose value depends only on y."""
    c = Image.new("L", (1, S))
    for y in range(S):
        c.putpixel((0, y), max(0, min(255, round(f(y)))))
    return c.resize((S, S))


def shadow(alpha, dy, blur, strength, color):
    sh = Image.new("RGBA", (S, S), color + (0,))
    sh.putalpha(alpha.point(lambda v: v * strength))
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.alpha_composite(sh.filter(ImageFilter.GaussianBlur(blur)), (0, dy))
    return out


def tinted(alpha, color=(255, 255, 255)):
    layer = Image.new("RGBA", (S, S), color + (0,))
    layer.putalpha(alpha)
    return layer


def build_master():
    icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    plate = rounded([INSET, INSET, S - INSET, S - INSET], RADIUS)

    icon.alpha_composite(shadow(
        rounded([INSET + 6, INSET + 8, S - INSET - 6, S - INSET], RADIUS), 14, 22, 0.45, (0, 0, 0)))
    body = vgrad(TOP, BOTTOM)
    body.putalpha(plate)
    icon.alpha_composite(body)

    # Light from above: a sheen over the top half and a lit rim, a darker rim below.
    top_half = lambda strength: column(
        lambda y: strength * (1 - (y - INSET) / (BOX * 0.55)) if y < INSET + BOX * 0.55 else 0)
    icon.alpha_composite(tinted(ImageChops.multiply(top_half(70), plate)))
    rim = ImageChops.subtract(plate, rounded([INSET + 5, INSET + 5, S - INSET - 5, S - INSET - 5], RADIUS - 5))
    icon.alpha_composite(tinted(ImageChops.multiply(rim, top_half(120))))
    low = column(lambda y: 90 * max(0, ((y - INSET) / BOX - 0.6) / 0.4))
    icon.alpha_composite(tinted(ImageChops.multiply(rim, low), (0, 0, 0)))

    # Checkmark, faded along x so it dissolves into the plate on the left.
    check = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(check)
    w = int(S * 0.11)
    pts = [(int(S * 0.31), int(S * 0.52)), (int(S * 0.45), int(S * 0.66)), (int(S * 0.71), int(S * 0.36))]
    d.line(pts, fill=255, width=w, joint="curve")
    for x, y in pts:                               # round the caps
        d.ellipse([x - w // 2, y - w // 2, x + w // 2, y + w // 2], fill=255)
    fade = Image.new("L", (S, 1))
    for x in range(S):
        fade.putpixel((x, 0), max(0, min(255, round(255 * ((x / (S - 1) - 0.22) / 0.4)))))
    fade = fade.resize((S, S))
    faded = ImageChops.multiply(check, fade)

    icon.alpha_composite(shadow(faded, 22, 26, 0.5, (0, 40, 20)))
    icon.alpha_composite(tinted(faded.point(lambda v: v * 0.9)))          # frosted glass
    edge = ImageChops.subtract(check, ImageChops.offset(check, 0, 7))     # specular top edge
    icon.alpha_composite(tinted(ImageChops.multiply(edge, fade)))
    return icon


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    master = build_master()
    master.save(os.path.join(here, "icon-preview.png"))

    iconset = os.path.join(here, "Fade.iconset")
    shutil.rmtree(iconset, ignore_errors=True)
    os.makedirs(iconset)
    for size in (16, 32, 128, 256, 512):
        master.resize((size, size), Image.LANCZOS).save(
            f"{iconset}/icon_{size}x{size}.png")
        master.resize((size * 2, size * 2), Image.LANCZOS).save(
            f"{iconset}/icon_{size}x{size}@2x.png")

    out = os.path.join(here, "Resources", "Fade.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
    shutil.rmtree(iconset)
    print("wrote", out)


if __name__ == "__main__":
    main()
