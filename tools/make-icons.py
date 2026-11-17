#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""The app's icons from Venetium for Windows 10 Mobile's logo.

venetium-w10m's tiles are its white glyph on the system's accent colour; an
iOS icon is opaque, so the glyph goes on the colour of venetium-w10m's splash
screen (#1C1B22), at the share of the tile it has there.

    make-icons.py W10M_ASSETS     writes app/Resources/Icon*.png and
                                  Default-*.png

W10M_ASSETS: venetium-w10m's app/VenetiumW10m/Assets (its LargeTile is the
glyph at its largest). Needs Pillow.

The launch images are venetium-w10m's splash screen, one for each screen
larger than those iOS 5 knew: iOS gives an app a screen's own size only when
the app has a launch image of that size, and otherwise runs it as on the
screen before (an iPhone 5 shows 320 by 480 points between black bars, an
iPhone 6 a magnified iPhone 5, an iPad Pro a magnified iPad). The first
screens need none: an iPhone 4 and an iPad show black until the app draws,
as before. Info.plist's UILaunchImages names them (iOS 7 and later; iOS 6
finds Default-568h@2x.png by its name)."""

import os
import sys

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RESOURCES = os.path.join(ROOT, "app", "Resources")
BACKGROUND = (0x1C, 0x1B, 0x22, 255)
# The glyph's width in the icon (venetium-w10m's 44-point logo: 192 of 256).
GLYPH_SHARE = 0.75

# Every icon iOS 5 to 9 looks for, iPhone's and iPad's (CFBundleIconFiles).
ICONS = {
    "Icon.png": 57, "Icon@2x.png": 114,
    "Icon-60@2x.png": 120, "Icon-60@3x.png": 180,
    "Icon-72.png": 72, "Icon-72@2x.png": 144,
    "Icon-76.png": 76, "Icon-76@2x.png": 152, "Icon-83.5@2x.png": 167,
    "Icon-Small.png": 29, "Icon-Small@2x.png": 58, "Icon-Small@3x.png": 87,
    "Icon-Small-40.png": 40, "Icon-Small-40@2x.png": 80,
    "Icon-Small-40@3x.png": 120,
    "Icon-Small-50.png": 50, "Icon-Small-50@2x.png": 100,
}

# The launch images, in pixels: 4 inches (iPhone 5 to SE, iPod touch 5 and
# 6), 4.7 (iPhone 6 to 7), 5.5 (their Plus, which also starts turned), and
# the iPad Pro's 10.5 and 12.9.
LAUNCH_IMAGES = {
    "Default-568h@2x.png": (640, 1136),
    "Default-667h@2x.png": (750, 1334),
    "Default-736h@3x.png": (1242, 2208),
    "Default-Landscape-736h@3x.png": (2208, 1242),
    "Default-Portrait-1112h@2x.png": (1668, 2224),
    "Default-Landscape-1112h@2x.png": (2224, 1668),
    "Default-Portrait-1366h@2x.png": (2048, 2732),
    "Default-Landscape-1366h@2x.png": (2732, 2048),
}


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    tile = Image.open(os.path.join(sys.argv[1], "LargeTile.scale-400.png"))
    tile = tile.convert("RGBA")
    glyph = tile.crop(tile.getbbox())
    for name, size in ICONS.items():
        icon = Image.new("RGBA", (size, size), BACKGROUND)
        side = round(size * GLYPH_SHARE)
        scaled = glyph.resize((side, side), Image.LANCZOS)
        offset = (size - side) // 2
        icon.alpha_composite(scaled, (offset, offset))
        icon.convert("RGB").save(os.path.join(RESOURCES, name), optimize=True)
    print("app/Resources: %d icons" % len(ICONS))
    # The glyph a quarter of the screen's shorter side, in its middle.
    for name, (width, height) in LAUNCH_IMAGES.items():
        launch = Image.new("RGBA", (width, height), BACKGROUND)
        side = min(width, height) // 4
        scaled = glyph.resize((side, side), Image.LANCZOS)
        launch.alpha_composite(scaled,
                               ((width - side) // 2, (height - side) // 2))
        # (A palette: a few shades between two colours, a tenth of the size.)
        launch.convert("RGB").quantize(64).save(
            os.path.join(RESOURCES, name), optimize=True)
    print("app/Resources: %d launch images" % len(LAUNCH_IMAGES))


if __name__ == "__main__":
    main()
