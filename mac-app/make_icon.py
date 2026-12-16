"""Draws the app's icon: the ctrl key of a Mac keyboard, black in its silver frame.

usage: python make_icon.py <out_dir>
Writes <out_dir>/AppIcon.iconset/* (Mac app), <out_dir>/icon-{180,192,512}.png and logo.png (dashboard;
logo.png is the simpler one for next to the name)
and <out_dir>/icon-rounded.png (website and readme). Needs Pillow.
"""
import math
import os
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter

WHITE = (255, 255, 255, 255)
BIG = 2048  # everything is drawn large and scaled down, so edges stay smooth


def rounded(box):
    """A mask with Apple's softer corners: the sides ease into the curve instead of starting it at once."""
    mask = Image.new("L", (BIG, BIG), 0)
    x0, y0, x1, y1 = box
    cx, cy, half = (x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) / 2
    bend = lambda v: math.copysign(abs(v) ** .4, v)
    turns = [2 * math.pi * i / 1440 for i in range(1440)]
    ImageDraw.Draw(mask).polygon([(cx + half * bend(math.cos(a)), cy + half * bend(math.sin(a))) for a in turns], fill=255)
    return mask


def soft(box, radius):
    """A mask with plain round corners, like a key."""
    mask = Image.new("L", (BIG, BIG), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius, fill=255)
    return mask


def shade(top, bottom):
    """A grey that changes a little from top to bottom, as if lit from above."""
    strip = Image.new("RGBA", (1, BIG))
    for y in range(BIG):
        strip.putpixel((0, y), tuple(round(a + (b - a) * y / BIG) for a, b in zip(top, bottom)) + (255,))
    return strip.resize((BIG, BIG))


def stroke(d, pts, width):
    """A line with flat ends, like the letters in Apple's own typeface."""
    d.line([(round(x), round(y)) for x, y in pts], fill=WHITE, width=round(width), joint="curve")


def sign(d, at, u):
    """The ctrl sign alone. For small sizes, where a word can't be read."""
    stroke(d, [at(27, 61), at(50, 38), at(73, 61)], 7.5 * u)


def legend(d, at, u):
    """What's printed on the key: the sign in the top corner, "ctrl" below. Drawn here, so no font is needed."""
    def arc(cx, cy, r, start, end):
        step = 2 if end > start else -2
        return [(cx + r * math.cos(math.radians(t)), cy + r * math.sin(math.radians(t))) for t in range(start, end + step, step)]

    def line(pts):  # letters stand on 0; small ones are 14 high
        stroke(d, [at(17 + 1.22 * x, 80 + 1.22 * y) for x, y in pts], 3.1 * u)

    stroke(d, [at(65, 29), at(74, 20), at(83, 29)], 3.1 * u)
    line(arc(7.2, -7, 7, 46, 314))                                                 # c
    line([(21.5, -19), (21.5, -4.6)] + arc(26.1, -4.6, 4.6, 180, 80)); line([(17.6, -13.2), (27, -13.2)])  # t
    line([(34, -14.2), (34, 1.2)]); line(arc(40.6, -6.4, 6.6, 180, 282))             # r
    line([(49.6, -21), (49.6, 1.2)])                                               # l


def key(img, box, printed):
    """The key in its gap: dark sides, and a top that sits a little higher."""
    x0, y0, x1, y1 = box
    w = x1 - x0
    gap = w * .012
    img.paste((112, 112, 118, 255), (0, 0), soft([x0 - gap, y0 - gap, x1 + gap, y1 + gap], w * .2))
    img.paste(shade((74, 74, 80), (0, 0, 0)), (0, 0), soft(box, w * .19))
    img.paste(shade((44, 44, 49), (20, 20, 23)), (0, 0), soft([x0 + gap, y0 + gap, x1 - gap, y1 - w * .045], w * .18))
    u = w / 100
    printed(ImageDraw.Draw(img), lambda x, y: (x0 + x * u, y0 + (y - 2) * u), u)


def frame(inset, printed):
    """The key in silver, filling the square."""
    img = shade((238, 238, 241), (200, 200, 205))
    key(img, [BIG * inset, BIG * inset, BIG * (1 - inset), BIG * (1 - inset)], printed)
    return img


def tile(margin, shadow=False, printed=legend):
    """The icon with its own rounded corners."""
    m = round(BIG * margin)
    mask = rounded([m, m, BIG - m, BIG - m])
    img = Image.new("RGBA", (BIG, BIG), (0, 0, 0, 0))
    if shadow:
        dark = Image.new("RGBA", (BIG, BIG), (0, 0, 0, 0))
        dark.putalpha(ImageChops.offset(mask, 0, round(BIG * .01)).point(lambda v: v * 70 // 255).filter(ImageFilter.GaussianBlur(BIG * .012)))
        img.alpha_composite(dark)
    img.paste(frame(margin + (1 - 2 * margin) * .105, printed), (0, 0), mask)
    return img


def main(out):
    iconset = os.path.join(out, "AppIcon.iconset")
    os.makedirs(iconset, exist_ok=True)
    app, tiny = tile(.09, shadow=True), tile(.09, shadow=True, printed=sign)
    for base in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            name = "icon_{0}x{0}{1}.png".format(base, "@2x" if scale == 2 else "")
            (app if base * scale > 64 else tiny).resize((base * scale,) * 2, Image.LANCZOS).save(os.path.join(iconset, name))
    # phones round the corners themselves, and Android may crop to a circle, so this one fills the square
    full = frame(.15, legend).convert("RGB")
    for px in (180, 192, 512):
        full.resize((px, px), Image.LANCZOS).save(os.path.join(out, "icon-{}.png".format(px)))
    tile(0).resize((512, 512), Image.LANCZOS).save(os.path.join(out, "icon-rounded.png"))
    tile(0, printed=sign).resize((192, 192), Image.LANCZOS).save(os.path.join(out, "logo.png"))


if __name__ == "__main__":
    main(sys.argv[1])
