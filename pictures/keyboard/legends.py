"""Prints every key's letters into one file that keyboard.cpp reads."""
import sys
sys.path.insert(0, sys.argv[1])
import make_icon as m
from PIL import Image, ImageDraw, ImageFont
N = 512
rows = [  # z of the row, then (letters, width) from the left
 (0, [("fn",1),("ctrl",1),("option",1),("command",1.25),("",5),("command",1.25),("option",1)]),
 (-1, [("shift",2.25)]+[(c,1) for c in "ZXCVBNM,./"]),
 (-2, [("caps lock",1.75)]+[(c,1) for c in "ASDFGHJKL;'"]),
 (-3, [("tab",1.5)]+[(c,1) for c in "QWERTYUIOP[]"]),
 (-4, [("`",1)]+[(c,1) for c in "1234567890-="]),
 (-5, [("esc",1.5)]+[("",1)]*11),
 (-6, [("",1)]*13)]
keys, raw = [], b""
for z, row in rows:
    x = 0
    for t, w in row:
        im = Image.new("L", (round(N*w), N)); d = ImageDraw.Draw(im)
        if t == "ctrl":
            big = Image.new("RGBA", (m.BIG, m.BIG), (0,0,0,255)); u = m.BIG/100
            m.legend(ImageDraw.Draw(big), lambda a,b: (a*u, b*u), u); im = big.convert("L").resize((N,N), Image.LANCZOS)
        elif len(t) == 1: d.text((im.width/2, N/2), t, 255, ImageFont.load_default(170), anchor="mm")
        elif t: d.text((N*.14, N*.84), t, 255, ImageFont.load_default(84 if t=="command" else 98), anchor="ls")
        keys.append(f"{x} {z} {w} {im.width} {int(t=='ctrl')}"); raw += im.tobytes(); x += w
open("keys.txt","w").write(f"{len(keys)}\n"+"\n".join(keys)); open("keys.raw","wb").write(raw)
