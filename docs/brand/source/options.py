"""Builds previews/note-options.png comparing the note variants."""
import os, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen
from PIL import Image, ImageDraw
OUT = os.path.join(gen.OUT, "previews"); T = os.path.join(OUT, "opt")
os.makedirs(T, exist_ok=True)
def r(svg, name, w, h=None, bg=None):
    sp = os.path.join(T, name + ".svg"); open(sp, "w").write(svg)
    cmd = ["rsvg-convert", "-w", str(w)] + (["-h", str(h)] if h else []) + (["-b", bg] if bg else []) + [sp, "-o", os.path.join(T, name + ".png")]
    subprocess.run(cmd, check=True); return Image.open(os.path.join(T, name + ".png")).convert("RGBA")
labels = {"plain": "Current (no note)", "A": "A  eighth note below RIP", "B": "B  I of RIP as note stem",
          "C": "C  note on stone/plinth seam", "D": "D  lowercase rip + note below", "E": "E  lowercase rip, p as note (flag)"}
rows = []
for v in labels:
    ic = r(gen.icon(variant=v), f"ic_{v}", 300, 300)
    ic128 = r(gen.icon(variant=v), f"ic128_{v}", 128, 128)
    wm = r(gen.wordmark(variant=v), f"wm_{v}", 520, bg="white")
    rows.append((v, ic, ic128, wm))
sm = {k: r(gen.icon(small=True, small_with_note=k), f"sm_{k}", n, n) for k in (True, False) for n in (16,32)}
H = 330; W = 1120
sheet = Image.new("RGBA", (W, H*len(rows) + 260), "white"); dr = ImageDraw.Draw(sheet)
for i, (v, ic, ic128, wm) in enumerate(rows):
    y = i*H
    dr.text((14, y+8), labels[v], fill="black")
    sheet.alpha_composite(ic, (10, y+24)); sheet.alpha_composite(ic128, (320, y+110))
    sheet.alpha_composite(wm, (470, y+24 + (300-wm.size[1])//2))
y = H*len(rows); dr.text((14, y+8), "Small sizes (16, 32 px, shown 1x and 4x): plain stone vs note-in-stone", fill="black")
x = 10
for k in (False, True):
    for n in (16, 32):
        im = Image.open(os.path.join(T, f"sm_{k}.png")) if False else None
        sp = os.path.join(T, f"sm_{k}_{n}.png")
        subprocess.run(["rsvg-convert","-w",str(n),"-h",str(n),os.path.join(T,f"sm_{k}.svg"),"-o",sp],check=True)
        im = Image.open(sp).convert("RGBA")
        sheet.alpha_composite(im, (x, y+40)); sheet.alpha_composite(im.resize((n*4, n*4), Image.NEAREST), (x, y+40+40))
        x += n*4 + 30
sheet.save(os.path.join(OUT, "note-options.png")); print("ok")
