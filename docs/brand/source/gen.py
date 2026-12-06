#!/usr/bin/env python3
"""Generates RIPdio SVGs. Pure geometry, no fonts."""
import math, os
OUT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

def f(v): 
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s

GREY, BLUE, WHITE = "#8E9399", "#008FD5", "#FFFFFF"

# ---------------- tombstone (local coords: x 0..400, y -460..0) -------------
TW, TH = 400, 460          # plinth width, total height
BW = 340                   # body width
PH = 40                    # plinth height
BR = BW / 2                # arch radius (full semicircle)
BX0 = (TW - BW) / 2

def tomb_outline(plinth_h=PH, body_w=BW, total_h=TH, tw=TW, pr=6):
    bx0 = (tw - body_w) / 2; bx1 = bx0 + body_w; br = body_w / 2
    yb = -plinth_h; ya = -total_h + br   # arch spring line
    # clockwise outline incl. plinth with small rounded outer top corners
    return (f"M0,0 V{f(yb+pr)} Q0,{f(yb)} {f(pr)},{f(yb)} H{f(bx0)} V{f(ya)} "
            f"A{f(br)},{f(br)} 0 0 1 {f(bx0+br)},{f(-total_h)} "
            f"A{f(br)},{f(br)} 0 0 1 {f(bx1)},{f(ya)} V{f(yb)} H{f(tw-pr)} "
            f"Q{f(tw)},{f(yb)} {f(tw)},{f(yb+pr)} V0 Z")

# ---------------- RIP letters (cap height H, top at y=0) --------------------
H = 140; T = 31            # cap height, stroke
B = 84                     # bowl height of R and P
RC = 40                    # outer bowl corner radius

def bowl_counter(x, w):
    ri = RC - T                      # inner radius 9
    xi = x + w - T                   # inner right edge
    return (f"M{f(x+T)},{f(T)} H{f(xi-ri)} A{f(ri)},{f(ri)} 0 0 1 {f(xi)},{f(T+ri)} "
            f"V{f(B-T-ri)} A{f(ri)},{f(ri)} 0 0 1 {f(xi-ri)},{f(B-T)} H{f(x+T)} Z")

def letter_P(x, w=90):
    cx = x + w - RC
    outer = (f"M{f(x)},0 H{f(cx)} A{RC},{RC} 0 0 1 {f(x+w)},{RC} V{f(B-RC)} "
             f"A{RC},{RC} 0 0 1 {f(cx)},{B} H{f(x+T)} V{H} H{f(x)} Z")
    return outer + " " + bowl_counter(x, w)

def letter_I(x):
    return f"M{f(x)},0 H{f(x+T)} V{H} H{f(x)} Z"

def letter_R(x, w=92, leg_lt=48, leg_lb=66, leg_w=35):
    """single outer contour: stem + bowl + leg, plus the counter."""
    cx, cy = x + w - RC, B - RC          # lower-right corner arc centre
    xlt, xlb = x + leg_lt, x + leg_lb    # leg left edge top (y=B) / bottom (y=H)
    xrt, xrb = xlt + leg_w, xlb + leg_w  # leg right edge
    # intersect right edge line with the lower-right corner circle
    dx, dy = xrb - xrt, H - B
    # param s: P = (xrt + dx*s, B + dy*s), s<0 goes up
    ax, ay = xrt - cx, B - cy
    a = dx*dx + dy*dy; b = 2*(ax*dx + ay*dy); c = ax*ax + ay*ay - RC*RC
    s = (-b + math.sqrt(b*b - 4*a*c)) / (2*a)   # first crossing going up
    px, py = xrt + dx*s, B + dy*s
    assert px > cx and py > cy, (px, py)
    outer = (f"M{f(x)},0 H{f(cx)} A{RC},{RC} 0 0 1 {f(x+w)},{RC} V{f(cy)} "
             f"A{RC},{RC} 0 0 1 {f(px)},{f(py)} L{f(xrb)},{H} H{f(xlb)} "
             f"L{f(xlt)},{B} H{f(x+T)} V{H} H{f(x)} Z")
    return outer + " " + bowl_counter(x, w)

def rip_paths():
    wr, wi, wp, gap = 96, T, 90, 17   # R measured at its bowl; the leg foot tucks under
    total = wr + gap + wi + gap + wp
    x0 = -total / 2
    p = [letter_R(x0, 92), letter_I(x0 + wr + gap), letter_P(x0 + wr + gap + wi + gap, wp)]
    return " ".join(p), total

def translate_path(d, dx, dy, s=1.0):
    """re-emit absolute path with offset/scale (handles M H V L A Q Z we use)."""
    import re
    toks = re.findall(r"[MHVLAQCZ]|-?\d+(?:\.\d+)?", d)
    out, i, cmd = [], 0, None
    def X(v): return f(float(v)*s + dx)
    def Y(v): return f(float(v)*s + dy)
    while i < len(toks):
        t = toks[i]
        if t in "MHVLAQCZ": cmd = t; i += 1; out.append(t if t != "Z" else "Z ")
        if cmd == "Z": continue
        if cmd in "ML": out.append(f"{X(toks[i])},{Y(toks[i+1])} "); i += 2
        elif cmd == "H": out.append(f"{X(toks[i])} "); i += 1
        elif cmd == "V": out.append(f"{Y(toks[i])} "); i += 1
        elif cmd == "C": out.append(" ".join(f"{X(toks[i+2*k])},{Y(toks[i+2*k+1])}" for k in range(3)) + " "); i += 6
        elif cmd == "Q": out.append(f"{X(toks[i])},{Y(toks[i+1])} {X(toks[i+2])},{Y(toks[i+3])} "); i += 4
        elif cmd == "A":
            out.append(f"{f(float(toks[i])*s)},{f(float(toks[i+1])*s)} {toks[i+2]} {toks[i+3]} {toks[i+4]} {X(toks[i+5])},{Y(toks[i+6])} "); i += 7
    return "".join(out).strip()

RIP_CY = -235          # letter centre: a touch below the body's geometric middle (-250)
RIP_SCALE = 1.06
def rip_in_tomb(ox=0, oy=0, s=1.0):
    d, _ = rip_paths()
    k = s * RIP_SCALE
    return translate_path(d, ox + TW/2*s, oy + RIP_CY*s - H/2*k, k)

def tomb(ox=0, oy=0, s=1.0, **kw):
    return translate_path(tomb_outline(**kw), ox, oy, s)

# ---------------- musical note (negative space) -----------------------------
def _ell_pt(hx, hy, rx, ry, th, t):
    return (hx + rx*math.cos(t)*math.cos(th) - ry*math.sin(t)*math.sin(th),
            hy + rx*math.cos(t)*math.sin(th) + ry*math.sin(t)*math.cos(th))

def _ell_upper_at_x(hx, hy, rx, ry, th, X):
    A, B = rx*math.cos(th), -ry*math.sin(th)
    R = math.hypot(A, B); phi = math.atan2(B, A)
    a = math.acos(max(-1, min(1, (X - hx) / R)))
    pts = [_ell_pt(hx, hy, rx, ry, th, phi + a), _ell_pt(hx, hy, rx, ry, th, phi - a)]
    return min(pts, key=lambda p: p[1])

def ell_xmax(rx, ry, th):
    return math.hypot(rx*math.cos(th), ry*math.sin(th))

def flag_up(sx1, top, fw, fh, ft):
    """eighth-note flag hanging from the top of a stem (stem-up note)."""
    return (f"C{f(sx1+0.04*fw)},{f(top+0.34*fh)} {f(sx1+1.08*fw)},{f(top+0.42*fh)} {f(sx1+0.78*fw)},{f(top+fh)} "
            f"C{f(sx1+0.86*fw)},{f(top+0.78*fh)} {f(sx1+0.22*fw)},{f(top+ft+0.18*fh)} {f(sx1)},{f(top+ft)} ")

def centred_note(cx, head_cy, top, z=1.0):
    """eighth note whose bounding box is centred on cx; z scales the proportions."""
    rx, ry, rot, sw = 30*z, 21*z, -22, 13.5*z
    fl = (46*z, 68*z, 28*z)
    xm = ell_xmax(rx, ry, math.radians(rot))
    left, right = -xm, xm - 0.5 + 0.95*fl[0]       # relative to head centre
    hx = cx - (left + right) / 2
    return note(hx, head_cy, rx, ry, rot, sw, top, flag=fl)

def note(hx, hy, rx, ry, rot_deg, sw, top, flag=None, sx1=None):
    """one closed outline: filled oval head + stem rising on its right (+ optional flag)."""
    th = math.radians(rot_deg)
    if sx1 is None: sx1 = hx + ell_xmax(rx, ry, th) - 0.5
    sx0 = sx1 - sw
    p1 = _ell_upper_at_x(hx, hy, rx, ry, th, sx0)
    p2 = _ell_upper_at_x(hx, hy, rx, ry, th, sx1)
    d = f"M{f(sx0)},{f(top)} H{f(sx1)} "
    if flag: d += flag_up(sx1, top, *flag)
    d += (f"V{f(p2[1])} A{f(rx)},{f(ry)} {f(rot_deg)} 1 1 {f(p1[0])},{f(p1[1])} V{f(top)} Z")
    return d

# ---------------- lowercase "rip" in the dio letterforms (dio units, baseline 0)
LS, LRO = 70, 139
def lc_r(x):
    cx, cy = x + LS, -135; ri = LRO - LS; e = math.radians(-38)
    eo = (cx + LRO*math.cos(e), cy + LRO*math.sin(e)); ei = (cx + ri*math.cos(e), cy + ri*math.sin(e))
    stem = f"M{f(x)},-274 H{f(x+LS)} V0 H{f(x)} Z"
    arc = (f"M{f(cx)},-274 A{LRO},{LRO} 0 0 1 {f(eo[0])},{f(eo[1])} L{f(ei[0])},{f(ei[1])} "
           f"A{ri},{ri} 0 0 0 {f(cx)},{f(cy-ri)} Z")
    return stem + " " + arc, eo[0] - x
def lc_i(x):
    r = 42; cy = -360 + r
    return (f"M{f(x)},-250 H{f(x+LS)} V0 H{f(x)} Z "
            f"M{f(x+LS/2-r)},{cy} A{r},{r} 0 1 1 {f(x+LS/2+r)},{cy} A{r},{r} 0 1 1 {f(x+LS/2-r)},{cy} Z"), LS
LDESC = 150
def lc_p(x, flag=False, desc=None):
    LDESC = desc if desc is not None else globals()["LDESC"]
    cx = x + LRO; ri = LRO - LS; dy = math.sqrt(LRO**2 - (cx - (x+LS))**2)
    stem = f"M{f(x)},-274 H{f(x+LS)} V{LDESC + (40 if flag else 0)} H{f(x)} Z"
    bowl = (f"M{f(x+LS)},{f(-135-dy)} A{LRO},{LRO} 0 1 1 {f(x+LS)},{f(-135+dy)} Z "
            f"M{f(cx-ri)},-135 A{ri},{ri} 0 1 1 {f(cx+ri)},-135 A{ri},{ri} 0 1 1 {f(cx-ri)},-135 Z")
    d = stem + " " + bowl
    if flag:   # eighth-note flag at the foot of the descender, sweeping up-right
        sx1, bot, fw, fh, ft = x + LS, LDESC + 40, 150, 165, 70
        d += (f" M{f(sx1)},{f(bot)} C{f(sx1+0.04*fw)},{f(bot-0.34*fh)} {f(sx1+1.08*fw)},{f(bot-0.42*fh)} "
              f"{f(sx1+0.78*fw)},{f(bot-fh)} C{f(sx1+0.86*fw)},{f(bot-0.66*fh)} {f(sx1+0.22*fw)},"
              f"{f(bot-ft-0.18*fh)} {f(sx1)},{f(bot-ft)} Z")
    return d, 2*LRO
def lc_rip(p_flag=False, desc=None):
    r, wr = lc_r(0); i, wi = lc_i(wr + 40); p, wp = lc_p(wr + 40 + wi + 44, p_flag, desc)
    return " ".join([r, i, p]), wr + 40 + wi + 44 + wp

# ---------------- stone engravings per variant (tombstone local coords) ------
def engraving(variant):
    """returns a compound path (holes) in tombstone coords for the chosen variant."""
    d, _ = rip_paths()
    k = RIP_SCALE
    if variant == "plain":
        return translate_path(d, TW/2, RIP_CY - H/2*k, k)
    if variant == "A":     # RIP raised, eighth note below
        cy = -292
        rip = translate_path(d, TW/2, cy - H/2*k*0.94, k*0.94)
        return rip + " " + centred_note(200, -80, -184, 1.06)
    if variant == "B":     # the I of RIP is the stem, head at its foot
        cy = -262; kk = k
        letters = d.split(" M")
        # rebuild with I replaced by a long stem + head
        R = letter_R(-125.5, 92); P = letter_P(-125.5 + 96 + 17 + T + 17, 90)
        ix0 = -125.5 + 96 + 17
        top = cy - H/2*kk
        rp = translate_path(R + " " + P, TW/2, top, kk)
        sx1 = TW/2 + (ix0 + T)*kk; sw = T*kk
        rx, ry, rot = 40, 28, -22
        hx = sx1 - ell_xmax(rx, ry, math.radians(rot)) + 0.5
        n = note(hx, -88, rx, ry, rot, sw, top, sx1=sx1)
        return rp + " " + n
    if variant in ("D", "E"):
        lc, w = lc_rip(p_flag=(variant == "E"))
        kk = (236 if variant == "D" else 262) / w
        base = -214 if variant == "D" else -226
        out = translate_path(lc, TW/2 - w*kk/2, base, kk)
        if variant == "D":
            out += " " + centred_note(128, -70, -178, 0.92)
        return out
    if variant in ("F1", "F2", "F3"):   # lowercase rip engraved along the base
        if variant == "F3":     # baseline on the plinth line; p's tail dips into the plinth
            lc, w = lc_rip(desc=None)
            kk = 250 / w
            lc, w = lc_rip(desc=(PH - 10) / kk)
            base = -PH
        else:
            lc, w = lc_rip()
            kk = (180 if variant == "F1" else 272) / w
            base = -PH - 16 - LDESC*kk
        return translate_path(lc, TW/2 - w*kk/2, base, kk)
    if variant == "C":     # note standing on a seam cut between stone and plinth
        rip = translate_path(d, TW/2, -262 - H/2*k, k)
        seam = f"M{f(BX0+16)},-54 H{f(BX0+BW-16)} V-40 H{f(BX0+16)} Z"
        rx, ry, rot = 30, 21, -22
        th = math.radians(rot)
        ymax = math.hypot(rx*math.sin(th), ry*math.cos(th))
        n = note(180, -54 - ymax, rx, ry, rot, 13, -170, flag=(44, 62, 26))
        return rip + " " + seam + " " + n
    raise ValueError(variant)

VARIANT = "G"   # chosen: big RIP on dio's baseline (85% of dio x-height), clean arch
def small_note():
    return note(463, 606, 66, 46, -22, 42, 322, flag=(104, 150, 66))

# ---------------- "dio" (baseline y=0) ---------------------------------------
S = 70; RO = 139; RI = RO - S; CY = -135     # bowls overshoot baseline by 4
ASC = -360
def ring(cx):
    return (f"M{f(cx-RO)},{CY} A{RO},{RO} 0 1 0 {f(cx+RO)},{CY} A{RO},{RO} 0 1 0 {f(cx-RO)},{CY} Z "
            f"M{f(cx-RI)},{CY} A{RI},{RI} 0 1 1 {f(cx+RI)},{CY} A{RI},{RI} 0 1 1 {f(cx-RI)},{CY} Z")

def dio(x0):
    """returns list of (path, fill-rule) pieces; d = ring + stem as one nonzero path."""
    dcx = x0 + RO
    stem_x = dcx + RO - S
    # d: ring (outer cw, inner ccw) + stem drawn cw -> nonzero union, counter stays open
    d_path = (f"M{f(dcx-RO)},{CY} A{RO},{RO} 0 1 1 {f(dcx+RO)},{CY} A{RO},{RO} 0 1 1 {f(dcx-RO)},{CY} Z "
              f"M{f(dcx-RI)},{CY} A{RI},{RI} 0 1 0 {f(dcx+RI)},{CY} A{RI},{RI} 0 1 0 {f(dcx-RI)},{CY} Z "
              f"M{f(stem_x)},{ASC} H{f(stem_x+S)} V0 H{f(stem_x)} Z")
    ix = stem_x + S + 44
    dot_r = 42; dot_cy = ASC + dot_r
    i_path = (f"M{f(ix)},-250 H{f(ix+S)} V0 H{f(ix)} Z "
              f"M{f(ix+S/2-dot_r)},{dot_cy} A{dot_r},{dot_r} 0 1 1 {f(ix+S/2+dot_r)},{dot_cy} "
              f"A{dot_r},{dot_r} 0 1 1 {f(ix+S/2-dot_r)},{dot_cy} Z")
    ocx = ix + S + 38 + RO
    o_path = ring(ocx)
    return d_path, i_path, o_path, ocx + RO

def svg(vb, body, w=None, h=None):
    wh = f' width="{w}" height="{h}"' if w else ""
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb}"{wh}>\n{body}\n</svg>\n')

def wordmark(mono=False, variant=None):
    if (variant or VARIANT) == "G": return wordmark_G(mono)
    eng = engraving(variant or VARIANT)
    gap = 44
    d_path, i_path, o_path, right = dio(TW + gap)
    if (variant or VARIANT) == "F3":   # dio's baseline sits on the plinth line, beside rip's
        d_path, i_path, o_path = (translate_path(x, 0, -PH) for x in (d_path, i_path, o_path))
    pad = 12
    vb = f"{-pad} {-TH-pad} {f(right+2*pad)} {TH+4+2*pad}"
    if mono:
        body = (f'  <title>RIPdio</title>\n'
                f'  <path fill="{WHITE}" fill-rule="evenodd" d="{tomb()} {eng}"/>\n'
                f'  <path fill="{WHITE}" d="{d_path}"/>\n'
                f'  <path fill="{WHITE}" d="{i_path}"/>\n'
                f'  <path fill="{WHITE}" fill-rule="evenodd" d="{o_path}"/>')
    else:
        body = (f'  <title>RIPdio</title>\n'
                f'  <path fill="{GREY}" d="{tomb()}"/>\n'
                f'  <path fill="{WHITE}" fill-rule="evenodd" d="{eng}"/>\n'
                f'  <g fill="{BLUE}">\n'
                f'    <path d="{d_path}"/>\n    <path d="{i_path}"/>\n'
                f'    <path fill-rule="evenodd" d="{o_path}"/>\n  </g>')
    return svg(vb, body)


# ---------------- variant G: RIP cap height = dio x-height, on dio's baseline --
G_CAP = 270            # flat caps at 270; the o's round top overshoots to 274 (sizes the stone)
G_RIP_SCALE = 0.85     # RIP itself is drawn 15% smaller, bottom still on the baseline
G_RIP_NUDGE = 7        # optical centring: P is open below its bowl, so nudge RIP right
def stone_G():
    """returns (stone outline, RIP holes, width, top y, bottom y) with dio's baseline at y=0."""
    g = G_CAP / H
    _, rip_w = rip_paths()
    rip_w *= g
    k1 = None
    mx = 46                        # side margin inside the body
    bw = rip_w + 2*mx; br = bw/2
    k1 = bw / BW                   # proportions follow the A stone
    ov, ph, pr = 30*k1, 40*k1, 6*k1
    mb = 46                        # stone continues below the baseline, then the plinth
    spring = -G_CAP - 18           # arch springs just above the caps: arch is clean
    tw = bw + 2*ov; yb = mb; pb = mb + ph; top = spring - br
    outline = (f"M0,{f(pb)} V{f(yb+pr)} Q0,{f(yb)} {f(pr)},{f(yb)} H{f(ov)} V{f(spring)} "
               f"A{f(br)},{f(br)} 0 0 1 {f(ov+br)},{f(top)} A{f(br)},{f(br)} 0 0 1 {f(ov+bw)},{f(spring)} "
               f"V{f(yb)} H{f(tw-pr)} Q{f(tw)},{f(yb)} {f(tw)},{f(yb+pr)} V{f(pb)} Z")
    d, _ = rip_paths()
    rip = translate_path(d, tw/2 + G_RIP_NUDGE, -G_CAP*G_RIP_SCALE, g*G_RIP_SCALE)
    return outline, rip, tw, top, pb

def wordmark_G(mono=False):
    outline, rip, tw, top, bot = stone_G()
    # stone body edge (flat) to d's bowl (round): 40 units, matching the flat-to-round i-o gap
    # (38) and the d-i gap (44); the plinth tucks under the d below the baseline
    ov = tw * (1 - BW/TW) / 2                       # plinth overhang (stone keeps A's proportions)
    d_path, i_path, o_path, right = dio(tw - ov + 40)
    pad = 12
    vb = f"{-pad} {f(top-pad)} {f(right+2*pad)} {f(bot-top+2*pad)}"
    if mono:
        body = (f'  <title>RIPdio</title>\n'
                f'  <path fill="{WHITE}" fill-rule="evenodd" d="{outline} {rip}"/>\n'
                f'  <path fill="{WHITE}" d="{d_path}"/>\n  <path fill="{WHITE}" d="{i_path}"/>\n'
                f'  <path fill="{WHITE}" fill-rule="evenodd" d="{o_path}"/>')
    else:
        body = (f'  <title>RIPdio</title>\n'
                f'  <path fill="{GREY}" d="{outline}"/>\n'
                f'  <path fill="{WHITE}" fill-rule="evenodd" d="{rip}"/>\n'
                f'  <g fill="{BLUE}">\n    <path d="{d_path}"/>\n    <path d="{i_path}"/>\n'
                f'    <path fill-rule="evenodd" d="{o_path}"/>\n  </g>')
    return svg(vb, body)

def stone_G_icon(target_h=560, with_rip=True):
    outline, rip, tw, top, bot = stone_G()
    s = target_h / (bot - top)
    ox = 512 - tw*s/2; oy = 512 - (top + bot)/2*s + 4
    d = translate_path(outline, ox, oy, s)
    if with_rip: d += " " + translate_path(rip, ox, oy, s)
    return d

# ---------------- squircle (figma-style smoothed corners) --------------------
def squircle(x, y, w, h, r, sm=0.6):
    p = (1 + sm) * r
    arc_measure = 90 * (1 - sm)
    arc_len = math.sin(math.radians(arc_measure / 2)) * r * math.sqrt(2)
    alpha = (90 - arc_measure) / 2
    p34 = r * math.tan(math.radians(alpha / 2))
    beta = 45 * sm
    c = p34 * math.cos(math.radians(beta))
    d = c * math.tan(math.radians(beta))
    b = (p - arc_len - c - d) / 3
    a = 2 * b
    F = f
    return (f"M{F(x+w-p)},{F(y)} "
            f"c{F(a)},0 {F(a+b)},0 {F(a+b+c)},{F(d)} "
            f"a{F(r)},{F(r)} 0 0 1 {F(arc_len)},{F(arc_len)} "
            f"c{F(d)},{F(c)} {F(d)},{F(b+c)} {F(d)},{F(a+b+c)} "
            f"L{F(x+w)},{F(y+h-p)} "
            f"c0,{F(a)} 0,{F(a+b)} {F(-d)},{F(a+b+c)} "
            f"a{F(r)},{F(r)} 0 0 1 {F(-arc_len)},{F(arc_len)} "
            f"c{F(-c)},{F(d)} {F(-b-c)},{F(d)} {F(-a-b-c)},{F(d)} "
            f"L{F(x+p)},{F(y+h)} "
            f"c{F(-a)},0 {F(-a-b)},0 {F(-a-b-c)},{F(-d)} "
            f"a{F(r)},{F(r)} 0 0 1 {F(-arc_len)},{F(-arc_len)} "
            f"c{F(-d)},{F(-c)} {F(-d)},{F(-b-c)} {F(-d)},{F(-a-b-c)} "
            f"L{F(x)},{F(y+p)} "
            f"c0,{F(-a)} 0,{F(-a-b)} {F(d)},{F(-a-b-c)} "
            f"a{F(r)},{F(r)} 0 0 1 {F(arc_len)},{F(-arc_len)} "
            f"c{F(c)},{F(-d)} {F(b+c)},{F(-d)} {F(a+b+c)},{F(-d)} Z")

def icon(small=False, variant=None, small_with_note=True):
    defs = ('  <defs>\n'
            '    <linearGradient id="g" x1="0" y1="100" x2="0" y2="924" gradientUnits="userSpaceOnUse">\n'
            '      <stop offset="0" stop-color="#1AA0E6"/>\n      <stop offset="1" stop-color="#0083C8"/>\n'
            '    </linearGradient>\n'
            '    <filter id="sh" filterUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024">\n'
            '      <feGaussianBlur in="SourceAlpha" stdDeviation="10"/>\n'
            '      <feOffset dy="10" result="b"/>\n'
            '      <feComponentTransfer><feFuncA type="linear" slope="0.3"/></feComponentTransfer>\n'
            '      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>\n'
            '    </filter>\n  </defs>')
    body_path = squircle(100, 100, 824, 824, 185.4)
    if small and (variant or VARIANT) == "G":
        # 32 px and below: the G stone alone, larger, no lettering
        stone_el = f'  <path fill="{WHITE}" d="{stone_G_icon(target_h=600, with_rip=False)}"/>'
    elif small:
        # bigger, simpler stone: no lettering, chunkier plinth
        # hand-placed on a 64-unit grid so edges land on whole pixels at 16 and 32 px
        stone = ("M256,768 V704 H320 V448 A192,192 0 0 1 512,256 "
                 "A192,192 0 0 1 704,448 V704 H768 V768 Z")
        if small_with_note: stone += " " + small_note()
        stone_el = f'  <path fill="{WHITE}" fill-rule="evenodd" d="{stone}"/>'
    else:
        s = 1.2
        tw, th = TW * s, TH * s
        ox = 512 - tw / 2; oy = 512 + th / 2 + 4
        if (variant or VARIANT) == "G":
            stone = stone_G_icon()
        else:
            stone = tomb(ox, oy, s) + " " + translate_path(engraving(variant or VARIANT), ox, oy, s)
        stone_el = f'  <path fill="{WHITE}" fill-rule="evenodd" d="{stone}"/>'
    body = (f'  <title>RIPdio</title>\n{defs}\n'
            f'  <path fill="url(#g)" filter="url(#sh)" d="{body_path}"/>\n{stone_el}')
    return svg("0 0 1024 1024", body, 1024, 1024)

if __name__ == "__main__":
    files = {
        "ripdio-wordmark.svg": wordmark(),
        "ripdio-wordmark-white.svg": wordmark(mono=True),
        "ripdio-icon.svg": icon(),
        "ripdio-icon-small.svg": icon(small=True),   # 32 px and below: plain stone
    }
    for n, c in files.items():
        open(os.path.join(OUT, n), "w").write(c)
        print("wrote", n)
