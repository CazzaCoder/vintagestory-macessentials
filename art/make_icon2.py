"""Draws the Mac Essentials mod icon: a MacBook Pro seen front-on, its notched display filled edge to edge
with a voxel landscape. Drawn from scratch; no game art.

Usage: python3 make_icon2.py <outdir>   writes modicon.png (512), modicon-128.png, logo-480.png
"""
import math, os, random, sys
from PIL import Image, ImageDraw, ImageFilter

S = 2048  # draw big, downsample for smooth edges


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def vgrad(w, h, stops):
    """Vertical gradient image from [(pos 0..1, rgb), ...]."""
    im = Image.new('RGBA', (w, h))
    px = ImageDraw.Draw(im)
    for y in range(h):
        t = y / max(1, h - 1)
        for (p0, c0), (p1, c1) in zip(stops, stops[1:]):
            if p0 <= t <= p1:
                px.line([(0, y), (w, y)], fill=lerp(c0, c1, (t - p0) / max(1e-6, p1 - p0)) + (255,))
                break
    return im


def rounded_mask(w, h, radii):
    """Mask with per-corner radii (tl, tr, br, bl)."""
    m = Image.new('L', (w, h), 0)
    d = ImageDraw.Draw(m)
    tl, tr, br, bl = radii
    d.rectangle((0, 0, w, h), fill=255)
    for (cx, cy, r, box) in ((0, 0, tl, (0, 0)), (w, 0, tr, (w - tr, 0)), (w, h, br, (w - br, h - br)), (0, h, bl, (0, h - bl))):
        if r <= 0:
            continue
        x, y = box
        d.rectangle((x, y, x + r, y + r), fill=0)
        ex = x if x == 0 else x - r
        ey = y if y == 0 else y - r
        d.ellipse((ex, ey, ex + 2 * r, ey + 2 * r), fill=255)
    return m


# ---------------------------------------------------------------- scene
def draw_scene(W, H):
    sc = vgrad(W, H, [(0, (74, 118, 190)), (.42, (132, 172, 220)), (.62, (214, 216, 206)), (1, (232, 214, 176))])
    d = ImageDraw.Draw(sc)

    # low sun with a soft glow
    sunx, suny, sunr = int(W * .74), int(H * .30), int(W * .040)
    glow = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((sunx - sunr * 5, suny - sunr * 5, sunx + sunr * 5, suny + sunr * 5), fill=(255, 232, 170, 70))
    glow = glow.filter(ImageFilter.GaussianBlur(sunr * 1.6))
    sc.alpha_composite(glow)
    d = ImageDraw.Draw(sc)
    d.ellipse((sunx - sunr, suny - sunr, sunx + sunr, suny + sunr), fill=(255, 244, 206, 255))

    # flat, blocky clouds (long thin slabs)
    cb = W // 60
    for (cx, cy, n) in ((.10, .20, 9), (.33, .13, 6), (.52, .24, 11), (.86, .17, 5)):
        x0, y0 = int(W * cx), int(H * cy)
        d.rectangle((x0, y0, x0 + n * cb, y0 + cb), fill=(246, 248, 250, 235))
        d.rectangle((x0 + cb * 2, y0 - cb, x0 + (n - 2) * cb, y0), fill=(250, 251, 252, 235))
        d.rectangle((x0, y0 + cb, x0 + n * cb, y0 + cb + cb // 3), fill=(206, 216, 230, 235))

    rnd = random.Random(11)

    def ridge(bs, base, amp, rough, seed):
        """Stepped height line: smooth hills quantised to whole blocks."""
        r = random.Random(seed)
        ph = [r.uniform(0, 6.28) for _ in range(3)]
        out = []
        for c in range(W // bs + 2):
            x = c * bs / W
            v = (math.sin(x * 5.1 + ph[0]) + .55 * math.sin(x * 11.3 + ph[1]) + .3 * math.sin(x * 23 + ph[2])) / 1.85
            out.append(int(round((base + amp * v) * H / bs + r.choice([0, 0, 0, rough, -rough]))) * bs)
        return out

    def pine(x, ground, bs, dark, light, trunk):
        """Stepped conifer: narrow rows widening downward."""
        d.rectangle((x, ground - bs * 2, x + bs - 1, ground), fill=trunk)
        rows = [1, 1, 3, 3, 5, 5, 7]
        y = ground - bs * 2 - len(rows) * bs
        for i, w in enumerate(rows):
            x0 = x - (w // 2) * bs
            d.rectangle((x0, y + i * bs, x0 + w * bs - 1, y + (i + 1) * bs - 1), fill=dark)
            d.rectangle((x0, y + i * bs, x0 + (w * bs) // 2 - 1, y + (i + 1) * bs - 1), fill=light)

    # far range: hazy blue-grey mountains
    bs = W // 64
    hs = ridge(bs, .47, .11, 1, 3)
    for c, y in enumerate(hs):
        d.rectangle((c * bs, y, c * bs + bs - 1, H), fill=(138, 158, 176, 255))
        d.rectangle((c * bs, y, c * bs + bs - 1, y + bs // 3), fill=(168, 184, 196, 255))

    # mid hills: muted forest green, scattered small pines
    bs = W // 44
    hs = ridge(bs, .62, .075, 1, 5)
    for c, y in enumerate(hs):
        d.rectangle((c * bs, y, c * bs + bs - 1, H), fill=(88, 118, 84, 255))
        d.rectangle((c * bs, y, c * bs + bs - 1, y + bs // 3), fill=(118, 146, 98, 255))
    ts = bs // 2
    for c in range(2, len(hs) - 1, 3):
        if rnd.random() < .75:
            pine(c * bs + rnd.randrange(bs), hs[c] + ts, ts, (52, 86, 62, 255), (66, 104, 72, 255), (70, 56, 44, 255))

    # near ground: golden grass over soil, block faces shaded
    bs = W // 22
    hs = ridge(bs, .77, .13, 0, 4)
    grass, grass_hi, soil, soil_dk, seam = (150, 156, 70), (184, 182, 92), (124, 92, 62), (100, 72, 48), (88, 62, 42)
    lw = max(2, bs // 16)
    for c, y in enumerate(hs):
        x = c * bs
        d.rectangle((x, y, x + bs - 1, H), fill=soil + (255,))
        for yy in range(y + bs, H, bs):
            d.line([(x, yy), (x + bs, yy)], fill=seam + (255,), width=lw)
        d.line([(x, y), (x, H)], fill=seam + (255,), width=lw)
        # a step down to the right shows this column's shaded side face
        if c + 1 < len(hs) and hs[c + 1] > y:
            d.rectangle((x + bs - bs // 6, y + bs // 3, x + bs - 1, hs[c + 1]), fill=soil_dk + (255,))
        d.rectangle((x, y, x + bs - 1, y + bs // 3), fill=grass + (255,))
        d.rectangle((x, y, x + bs - 1, y + bs // 9), fill=grass_hi + (255,))
        # a few stones in the soil
        if rnd.random() < .45:
            sx, sy, sz = x + rnd.randrange(bs // 2), y + bs + rnd.randrange(max(1, H - y - bs)), bs // 4
            d.rectangle((sx, sy, sx + sz, sy + sz), fill=(146, 132, 116, 255))

    # two foreground pines
    ts = bs // 2
    for fx in (.19, .31):
        c = int(W * fx) // bs
        pine(c * bs + bs // 4, hs[c] + lw, ts, (44, 82, 54, 255), (62, 106, 66, 255), (82, 60, 40, 255))
    return sc


# ---------------------------------------------------------------- laptop
img = Image.new('RGBA', (S, S), (0, 0, 0, 0))
tile = vgrad(S, S, [(0, (62, 48, 37)), (1, (40, 31, 24))])
img.paste(tile, (0, 0), rounded_mask(S, S, (S // 6,) * 4))
d = ImageDraw.Draw(img)

# lid: thin aluminium rim, black bezel, display with rounded top corners and tighter bottom corners
lx0, lx1 = int(S * .085), int(S * .915)
LW = lx1 - lx0
LH = int(LW / 1.5)                       # 16" MacBook Pro lid is about 3:2 with its bezel
ly0 = int(S * .165)
ly1 = ly0 + LH
rim = max(3, int(S * .0035))
lr = int(LW * .030)

shadow = Image.new('RGBA', (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle((lx0, ly0 + int(S * .02), lx1, ly1 + int(S * .06)), radius=lr, fill=(0, 0, 0, 150))
img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(S * .02)))
d = ImageDraw.Draw(img)

d.rounded_rectangle((lx0, ly0, lx1, ly1), radius=lr, fill=(150, 152, 158, 255))                       # rim
d.rounded_rectangle((lx0 + rim, ly0 + rim, lx1 - rim, ly1 - rim), radius=lr - rim, fill=(14, 14, 16, 255))  # bezel

bz = int(LW * .014)                      # bezel thickness
sx0, sy0, sx1, sy1 = lx0 + rim + bz, ly0 + rim + bz, lx1 - rim - bz, ly1 - rim - int(bz * 1.25)
W, H = sx1 - sx0, sy1 - sy0
scene = draw_scene(W, H)
rt, rb = int(W * .020), int(W * .008)
img.paste(scene, (sx0, sy0), rounded_mask(W, H, (rt, rt, rb, rb)))
d = ImageDraw.Draw(img)

# notch: part of the bezel, flat top, small rounded bottom corners, slightly larger than life so it reads small
nw, nh = int(W * .135), int(H * .058)
nx0 = sx0 + (W - nw) // 2
nr = int(nh * .34)
black = (14, 14, 16, 255)
d.rectangle((nx0, sy0 - bz, nx0 + nw, sy0 + nh - nr), fill=black)
d.rounded_rectangle((nx0, sy0, nx0 + nw, sy0 + nh), radius=nr, fill=black)
# camera
cr = max(3, int(nh * .13))
ccx, ccy = nx0 + nw // 2, sy0 + int(nh * .42)
d.ellipse((ccx - cr, ccy - cr, ccx + cr, ccy + cr), fill=(34, 36, 44, 255))
d.ellipse((ccx - cr // 3, ccy - cr // 3, ccx + cr // 3, ccy + cr // 3), fill=(58, 66, 92, 255))

# base: the front edge of the bottom case, a little wider than the lid, with the thumb scoop
bx0, bx1 = lx0 - int(LW * .06), lx1 + int(LW * .06)
by0 = ly1 + int(S * .004)
bh = int(S * .034)
base = vgrad(bx1 - bx0, bh, [(0, (214, 216, 220)), (.35, (176, 178, 184)), (1, (112, 114, 120))])
bm = rounded_mask(bx1 - bx0, bh, (bh // 8, bh // 8, int(bh * .75), int(bh * .75)))
bsh = Image.new('RGBA', (S, S), (0, 0, 0, 0))
ImageDraw.Draw(bsh).rounded_rectangle((bx0 + bh, by0 + bh // 2, bx1 - bh, by0 + bh + int(S * .012)), radius=bh // 2, fill=(0, 0, 0, 170))
img.alpha_composite(bsh.filter(ImageFilter.GaussianBlur(S * .012)))
img.paste(base, (bx0, by0), bm)
d = ImageDraw.Draw(img)
d.line([(lx0 + lr // 2, ly1 + 1), (lx1 - lr // 2, ly1 + 1)], fill=(20, 20, 22, 255), width=max(3, int(S * .004)))  # hinge gap
sw, sh = int(LW * .15), int(bh * .40)
scoop = vgrad(sw, sh, [(0, (96, 98, 104)), (1, (150, 152, 158))])
img.paste(scoop, (S // 2 - sw // 2, by0), rounded_mask(sw, sh, (0, 0, int(sh * .8), int(sh * .8))))

# ---------------------------------------------------------------- output
out = sys.argv[1] if len(sys.argv) > 1 else '.'
os.makedirs(out, exist_ok=True)
img.resize((512, 512), Image.LANCZOS).save(os.path.join(out, 'modicon.png'))
img.resize((128, 128), Image.LANCZOS).save(os.path.join(out, 'modicon-128.png'))
# mod site card logo: must be 480x480 with square corners and no transparency
card = vgrad(S, S, [(0, (62, 48, 37)), (1, (40, 31, 24))])
card.alpha_composite(img)
card.convert('RGB').resize((480, 480), Image.LANCZOS).save(os.path.join(out, 'logo-480.png'))
print('wrote', out)
