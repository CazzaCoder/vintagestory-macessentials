"""Draws the Mac Display mod icon (modicon.png): a MacBook-style screen with the notch, showing a blocky
landscape that reaches the top edge on both sides of the notch. Drawn from scratch; no game art."""
import random, sys
from PIL import Image, ImageDraw, ImageFilter

S = 2048  # draw big, downsample for smooth edges
img = Image.new('RGBA', (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)

# rounded tile background (warm dark brown, like the game's UI panels)
d.rounded_rectangle((0, 0, S - 1, S - 1), radius=S // 6, fill=(52, 40, 30, 255))

# laptop screen bezel
bx0, by0, bx1, by1 = int(S * .08), int(S * .14), int(S * .92), int(S * .80)
d.rounded_rectangle((bx0, by0, bx1, by1), radius=S // 22, fill=(18, 18, 20, 255))
# screen area
m = int(S * .018)
sx0, sy0, sx1, sy1 = bx0 + m, by0 + m, bx1 - m, by1 - m
W, H = sx1 - sx0, sy1 - sy0
screen = Image.new('RGBA', (W, H))
sd = ImageDraw.Draw(screen)
# sky gradient
top, bot = (98, 140, 214), (186, 214, 240)
for y in range(H):
    t = y / H
    sd.line([(0, y), (W, y)], fill=tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)) + (255,))
# sun
sd.ellipse((int(W * .72), int(H * .14), int(W * .84), int(H * .14) + int(W * .12)), fill=(255, 236, 170, 255))
# blocky hills: columns of voxels
rnd = random.Random(7)
bs = W // 22  # block size
cols = W // bs + 2
h = H * .58
heights = []
for c in range(cols):
    h += rnd.choice([-1, 0, 0, 1]) * bs
    h = max(H * .48, min(H * .66, h))
    heights.append(h)
# far hills (bluish)
for c in range(cols):
    y = int(heights[(c * 3 + 5) % cols] - bs * 1)
    sd.rectangle((c * bs, y, c * bs + bs, H), fill=(120, 150, 150, 255))
# near terrain
for c in range(cols):
    y = int(heights[c] + bs * 2)
    x = c * bs
    sd.rectangle((x, y, x + bs, H), fill=(121, 85, 58, 255))            # soil
    sd.rectangle((x, y, x + bs, y + bs // 2), fill=(96, 158, 66, 255))  # grass top
    for yy in range(y + bs, H, bs):                                     # block grid
        sd.line([(x, yy), (x + bs, yy)], fill=(104, 72, 49, 255), width=max(2, bs // 14))
    sd.line([(x, y), (x, H)], fill=(104, 72, 49, 255), width=max(2, bs // 14))
# a tree
tx = int(W * .26); ty = int(heights[tx // bs] + bs * 2)
sd.rectangle((tx, ty - bs * 3, tx + bs, ty), fill=(92, 64, 40, 255))
sd.rectangle((tx - bs, ty - bs * 6, tx + bs * 2, ty - bs * 3), fill=(62, 120, 50, 255))
img.paste(screen, (sx0, sy0))

# the notch, flush with the top of the screen, picture visible either side of it
nw, nh = int(W * .17), int(H * .085)
nx0 = sx0 + (W - nw) // 2
r = nh // 2
d.rounded_rectangle((nx0, sy0 - r, nx0 + nw, sy0 + nh), radius=r, fill=(18, 18, 20, 255))  # rounded bottom corners
d.rectangle((nx0, sy0 - m, nx0 + nw, sy0 + r), fill=(18, 18, 20, 255))                       # square top, joins the bezel

# laptop base
d.rounded_rectangle((int(S * .03), by1 + int(S * .015), int(S * .97), by1 + int(S * .07)), radius=S // 40, fill=(160, 162, 168, 255))
d.rounded_rectangle((int(S * .42), by1 + int(S * .015), int(S * .58), by1 + int(S * .035)), radius=S // 90, fill=(120, 122, 128, 255))

out = sys.argv[1] if len(sys.argv) > 1 else 'modicon.png'
img.resize((512, 512), Image.LANCZOS).save(out)
img.resize((128, 128), Image.LANCZOS).save(out.replace('.png', '-128.png'))
# mod site card logo: uploaded as a screenshot, must be 480x480 or 480x320; square corners (no transparency)
card = Image.new('RGBA', (S, S), (52, 40, 30, 255)); card.alpha_composite(img)
card.convert('RGB').resize((480, 480), Image.LANCZOS).save(out.replace('modicon.png', '../docs/logo-480.png') if out.endswith('modicon.png') else out.replace('.png', '-480.png'))
print('wrote', out)
