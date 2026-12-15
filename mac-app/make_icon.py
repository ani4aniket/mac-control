"""Draws the Mac Control icon (a terminal prompt on a dark rounded square).

usage: python make_icon.py <out_dir>
Writes <out_dir>/AppIcon.iconset/* (for the Mac app) and <out_dir>/icon-{180,192,512}.png (for the web app).
Needs Pillow.
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter


def draw(size):
    s = size
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    # macOS-style squircle-ish rounded square with a subtle vertical gradient
    margin = int(s * 0.09)
    radius = int(s * 0.22)
    box = [margin, margin, s - margin, s - margin]
    grad = Image.new("RGBA", (s, s))
    gd = ImageDraw.Draw(grad)
    top, bottom = (40, 46, 58), (17, 19, 24)
    for y in range(s):
        t = y / max(1, s - 1)
        c = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)) + (255,)
        gd.line([(0, y), (s, y)], fill=c)
    mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius=radius, fill=255)
    # soft shadow
    shadow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([b + int(s * 0.012) for b in box], radius=radius, fill=(0, 0, 0, 110))
    shadow = shadow.filter(ImageFilter.GaussianBlur(s * 0.02))
    img.alpha_composite(shadow)
    img.paste(grad, (0, 0), mask)

    d = ImageDraw.Draw(img)
    w = max(2, int(s * 0.055))
    accent = (106, 156, 255, 255)
    green = (76, 194, 131, 255)
    # chevron ">"
    cx, cy = int(s * 0.33), int(s * 0.47)
    arm = int(s * 0.13)
    d.line([(cx - arm // 2, cy - arm), (cx + arm // 2, cy), (cx - arm // 2, cy + arm)], fill=accent, width=w, joint="curve")
    # underscore cursor
    ux0, uy = int(s * 0.49), int(s * 0.47) + arm
    d.line([(ux0, uy), (ux0 + int(s * 0.2), uy)], fill=accent, width=w)
    # status dot (top right)
    r = int(s * 0.045)
    dx, dy = int(s * 0.72), int(s * 0.27)
    d.ellipse([dx - r, dy - r, dx + r, dy + r], fill=green)
    return img


def main(out):
    iconset = os.path.join(out, "AppIcon.iconset")
    os.makedirs(iconset, exist_ok=True)
    big = draw(1024)
    for base in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = base * scale
            name = "icon_{0}x{0}{1}.png".format(base, "@2x" if scale == 2 else "")
            big.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
    # web/iOS icons: iOS draws its own rounded corners, so use a full-bleed square there
    full = Image.new("RGBA", (1024, 1024), (17, 19, 24, 255))
    full.alpha_composite(draw(1024).resize((1180, 1180), Image.LANCZOS).crop((78, 78, 1102, 1102)))
    for px in (180, 192, 512):
        full.convert("RGB").resize((px, px), Image.LANCZOS).save(os.path.join(out, "icon-{}.png".format(px)))


if __name__ == "__main__":
    main(sys.argv[1])
