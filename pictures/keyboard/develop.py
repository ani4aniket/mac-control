"""Turns the light values into a picture: soft glow, film curve, a little grain."""
import sys, array, random
from PIL import Image
w, h, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
a = array.array("f"); a.frombytes(open("out.raw","rb").read())
im = Image.frombytes("F", (w,h), a.tobytes())
def glow(size):  # a soft copy, so bright things spread a little
    soft = im.resize((w // size, h // size), Image.BOX)
    for _ in range(2): soft = soft.resize((soft.width // 2, soft.height // 2), Image.BOX).resize(soft.size, Image.BICUBIC)
    return soft.resize((w, h), Image.BICUBIC).tobytes()
px = array.array("f", im.tobytes()); b1 = array.array("f", glow(w // 120)); b2 = array.array("f", glow(w // 40))
res = bytearray(w*h); random.seed(1)
for i, v in enumerate(px):
    v = v*1.25 + max(0., b1[i])*.10 + max(0., b2[i])*.07
    v = v*(2.51*v+.03)/(v*(2.43*v+.59)+.14)      # film curve
    v = max(0., min(1., v))**(1/2.2)
    res[i] = max(0, min(255, int(v*255 + random.gauss(0,1.6) + .5)))
Image.frombytes("L",(w,h),bytes(res)).save(out)
