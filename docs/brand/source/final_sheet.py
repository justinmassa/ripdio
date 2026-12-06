"""Renders the deliverable PNGs and previews/final.png from the chosen variant."""
import os, subprocess, json
from PIL import Image, ImageDraw
D = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(D)
run = lambda *a: subprocess.run(["rsvg-convert", *a], check=True)
imgs = []
for pt in (16, 32, 128, 256, 512):
    for sc in (1, 2):
        px = pt*sc; name = f"icon_{pt}x{pt}{'@2x' if sc == 2 else ''}.png"
        src = "ripdio-icon-small.svg" if px <= 32 else "ripdio-icon.svg"
        run("-w", str(px), "-h", str(px), src, "-o", f"AppIcon.appiconset/{name}")
        imgs.append({"idiom": "mac", "size": f"{pt}x{pt}", "scale": f"{sc}x", "filename": name})
json.dump({"images": imgs, "info": {"author": "xcode", "version": 1}}, open("AppIcon.appiconset/Contents.json", "w"), indent=2)
run("-w", "1600", "ripdio-wordmark.svg", "-o", "ripdio-wordmark-1600.png")
T = "previews/final_parts"; os.makedirs(T, exist_ok=True)
run("-w", "760", "-b", "white", "ripdio-wordmark.svg", "-o", f"{T}/wm.png")
run("-w", "760", "-b", "#1E1E1E", "ripdio-wordmark-white.svg", "-o", f"{T}/wmw.png")
for n in (32, 16): run("-w", str(n), "-h", str(n), "ripdio-icon.svg", "-o", f"{T}/full{n}.png")
W = Image.new("RGBA", (1600, 1000), "white"); dr = ImageDraw.Draw(W)
ic = Image.open("AppIcon.appiconset/icon_512x512@2x.png").convert("RGBA").resize((420, 420), Image.LANCZOS)
W.alpha_composite(ic, (10, 30)); dr.text((14, 10), "1024 (shown at 420)", fill="black")
x = 450
for f, n in (("icon_128x128.png", 128), ("icon_32x32@2x.png", 64), ("icon_32x32.png", 32), ("icon_16x16.png", 16)):
    im = Image.open("AppIcon.appiconset/" + f).convert("RGBA")
    dr.text((x, 10), f"{n}px (1x, and 4x below)" if n <= 32 else f"{n}px", fill="black")
    W.alpha_composite(im, (x, 30))
    if n <= 64: W.alpha_composite(im.resize((n*4, n*4), Image.NEAREST), (x, 30 + n + 14))
    x += max(n*4, n) + 24 if n <= 64 else n + 24
dr.text((14, 470), "Colour wordmark on white / white wordmark on dark", fill="black")
a = Image.open(f"{T}/wm.png").convert("RGBA"); b = Image.open(f"{T}/wmw.png").convert("RGBA")
W.alpha_composite(a, (10, 500)); W.alpha_composite(b, (800, 500))
W = W.crop((0, 0, 1600, 500 + max(a.size[1], b.size[1]) + 14))
W.save("previews/final.png"); print("ok")
