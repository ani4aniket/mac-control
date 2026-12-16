#!/bin/zsh
# Draws the keyboard photo at the end of the website, with the ctrl key lit and unlit. Takes about three minutes.
# Only needed again if the ctrl key in mac-app/make_icon.py changes.
set -euo pipefail
HERE="${0:A:h}"; ROOT="${HERE:h:h}"; OUT="$ROOT/docs/images/landing"; PY="$HOME/.tg-agent/venv/bin/python"
T="$(mktemp -d)"; cp "$HERE"/*.{py,cpp} "$T/"; cd "$T"
"$PY" -B legends.py "$ROOT/mac-app"; clang++ -O3 -ffast-math -std=c++17 keyboard.cpp -o keyboard
for look in "" off; do
  ./keyboard 2400 1500 420 -1.35 2.2 3.9 33 0.46 0.075 $look   # size, quality, where the camera is, zoom, shift, blur
  "$PY" -B develop.py 2400 1500 "${look:-lit}.png"
done
"$PY" - "$OUT" <<'P'
import sys
from PIL import Image
for name, end in (("lit", ""), ("off", "-off")):
    i = Image.open(name + ".png").convert("RGB")
    i.save(f"{sys.argv[1]}/keyboard{end}.webp", quality=82, method=6)
    i.crop((640, 0, 1840, 1500)).resize((960, 1200), Image.LANCZOS).save(f"{sys.argv[1]}/keyboard{end}-phone.webp", quality=80, method=6)
P
echo ">> Done"
