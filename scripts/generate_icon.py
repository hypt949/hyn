#!/usr/bin/env python3
"""Generates a crisp macOS .iconset folder for DeArtifact Studio."""

import math
import os
import sys
from PIL import Image, ImageDraw


def render_icon(size: int) -> Image.Image:
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    px = img.load()
    margin = int(size * 0.08)
    inner = size - 2 * margin
    radius = int(inner * 0.225)

    # Rounded macOS squircle mask + dark metallic studio backdrop
    mask = Image.new("L", (size, size), 0)
    mdraw = ImageDraw.Draw(mask)
    mdraw.rounded_rectangle(
        [margin, margin, size - margin - 1, size - margin - 1],
        radius=radius,
        fill=255,
    )
    mpx = mask.load()

    mid_x = size * 0.5
    grid_step = max(2, size // 28)

    for y in range(margin, size - margin):
        ny = (y - margin) / max(1, inner)
        for x in range(margin, size - margin):
            if mpx[x, y] == 0:
                continue
            nx = (x - margin) / max(1, inner)

            # Deep obsidian-indigo gradient background
            r = 16 + int(22 * (1.0 - ny))
            g = 19 + int(24 * nx * (1.0 - 0.5 * ny))
            b = 34 + int(36 * (0.4 + 0.6 * ny))

            # Left half: subtle purple/amber checkerboard & AI grain texture
            if x < mid_x:
                cx = (x // grid_step) % 2
                cy = (y // grid_step) % 2
                if (cx ^ cy) == 0:
                    r = min(255, r + 18)
                    g = min(255, g + 10)
                    b = min(255, b + 28)
            else:
                # Right half: clean luminous cyan/sapphire studio sheen
                dist = math.hypot(nx - 0.72, ny - 0.36)
                glow = max(0.0, 1.0 - dist * 1.45) ** 2.2
                r = min(255, r + int(28 * glow))
                g = min(255, g + int(175 * glow))
                b = min(255, b + int(215 * glow))

            # Glowing central prism orb (split noisy left vs ultra-clean right)
            cd = math.hypot(nx - 0.5, ny - 0.5)
            if cd < 0.27:
                t = max(0.0, 1.0 - cd / 0.27)
                if x < mid_x:
                    # Subtle grid-corrupted orb
                    checker = 14 if (((x // max(1, grid_step // 2)) + (y // max(1, grid_step // 2))) % 2 == 0) else -14
                    r = min(255, max(0, int(115 + 115 * t) + checker))
                    g = min(255, max(0, int(75 + 75 * t) - checker // 2))
                    b = min(255, max(0, int(175 + 70 * t) + checker))
                else:
                    # Pure clean luminous cyan-white orb
                    r = min(255, int(70 + 165 * (t ** 0.7)))
                    g = min(255, int(195 + 58 * (t ** 0.7)))
                    b = min(255, int(235 + 20 * (t ** 0.7)))

            # Crisp central vertical split-beam line
            if abs(x - mid_x) <= max(1.0, size * 0.008):
                r, g, b = 240, 250, 255

            px[x, y] = (r, g, b, mpx[x, y])

    # Crisp glass rim highlight
    draw = ImageDraw.Draw(img)
    border_w = max(1, size // 96)
    draw.rounded_rectangle(
        [margin, margin, size - margin - 1, size - margin - 1],
        radius=radius,
        outline=(140, 225, 255, 95),
        width=border_w,
    )
    return img


def main() -> None:
    out_dir = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.iconset"
    os.makedirs(out_dir, exist_ok=True)
    specs = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    base_1024 = render_icon(1024)
    for name, sz in specs:
        resized = base_1024 if sz == 1024 else base_1024.resize((sz, sz), Image.Resampling.LANCZOS)
        resized.save(os.path.join(out_dir, name), "PNG")
    print(f"Generated iconset at {out_dir}")


if __name__ == "__main__":
    main()
