#!/usr/bin/env python3
"""Generates Fade's app icon: a checkmark dissolving left-to-right."""
import os, shutil, subprocess
from PIL import Image, ImageDraw

S = 1024                      # master canvas
INSET = int(S * 0.09)         # macOS icons float inside their canvas
BOX = S - INSET * 2
RADIUS = int(BOX * 0.2237)    # Apple's corner-radius ratio

TOP = (52, 199, 89)           # green
BOTTOM = (30, 150, 70)        # deeper green


def rounded_mask(size, radius):
    m = Image.new("L", (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, size - 1, size - 1], radius, fill=255)
    return m


def gradient(size, top, bottom):
    g = Image.new("RGB", (1, size))
    for y in range(size):
        t = y / (size - 1)
        g.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return g.resize((size, size))


def build_master():
    icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    plate = gradient(BOX, TOP, BOTTOM).convert("RGBA")
    plate.putalpha(rounded_mask(BOX, RADIUS))
    icon.paste(plate, (INSET, INSET), plate)

    # Checkmark, drawn white then faded along x so it dissolves into the plate.
    mark = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(mark)
    w = int(S * 0.085)
    pts = [(int(S * 0.31), int(S * 0.52)),
           (int(S * 0.45), int(S * 0.66)),
           (int(S * 0.71), int(S * 0.36))]
    d.line(pts, fill=(255, 255, 255, 255), width=w, joint="curve")
    for p in pts:                                  # round the caps
        d.ellipse([p[0] - w // 2, p[1] - w // 2, p[0] + w // 2, p[1] + w // 2],
                  fill=(255, 255, 255, 255))

    fade = Image.new("L", (S, 1))
    for x in range(S):
        t = (x / (S - 1) - 0.26) / 0.34            # transparent left, solid right
        fade.putpixel((x, 0), max(0, min(255, round(255 * t))))
    fade = fade.resize((S, S))

    alpha = mark.getchannel("A").point(lambda v: v)
    mark.putalpha(Image.composite(fade, Image.new("L", (S, S), 0), alpha))
    icon.alpha_composite(mark)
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
