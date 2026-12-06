"""Builds previews/rip-bottom-options.png: lowercase rip at the stone's base vs current A."""
import os, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen
from PIL import Image, ImageDraw
OUT = os.path.join(gen.OUT, "previews"); T = os.path.join(OUT, "opt2"); os.makedirs(T, exist_ok=True)
def r(svg, name, w, h=None, bg=None):
    sp = os.path.join(T, name + ".svg"); open(sp, "w").write(svg); pp = os.path.join(T, name + ".png")
    subprocess.run(["rsvg-convert", "-w", str(w)] + (["-h", str(h)] if h else []) + (["-b", bg] if bg else []) + [sp, "-o", pp], check=True)
    return Image.open(pp).convert("RGBA")
labels = {"A": "A  current pick: RIP + note (for comparison)",
          "F1": "F1  lowercase rip, small, centred at the base",
          "F2": "F2  lowercase rip, large, filling the base width",
          "F3": "F3  rip baseline on the plinth line, aligned with dio's baseline"}
RH = 340; sheet = Image.new("RGBA", (1500, RH*len(labels)+10), "white"); dr = ImageDraw.Draw(sheet)
for i, (v, lab) in enumerate(labels.items()):
    y = i*RH; dr.text((12, y+6), lab, fill="black")
    sheet.alpha_composite(r(gen.icon(variant=v), f"ic_{v}", 300, 300), (10, y+24))
    x = 320
    for n in (128, 64, 32):
        im = r(gen.icon(variant=v), f"ic{n}_{v}", n, n)
        bg = Image.new("RGBA", im.size, (236,236,236,255)); bg.alpha_composite(im)
        sheet.alpha_composite(bg, (x, y+40)); dr.text((x, y+28), f"{n}px", fill="black")
        if n < 128:
            sheet.alpha_composite(bg.resize((n*4, n*4) if n == 32 else (n*2, n*2), Image.NEAREST), (x, y+40+n+16))
        x += max(n*4 if n == 32 else n*2, n) + 20
    wm = r(gen.wordmark(variant=v), f"wm_{v}", 560, bg="white")
    sheet.alpha_composite(wm, (x, y+24 + (300-wm.size[1])//2))
sheet.save(os.path.join(OUT, "rip-bottom-options.png")); print("ok")
