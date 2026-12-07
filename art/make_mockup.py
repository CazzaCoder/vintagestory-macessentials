"""Puts game captures into a drawn 16" MacBook Pro frame (3456x2234 panel, notch 1543-1913 px wide, 64 px tall).
  before: a vanilla capture (1920x1200 exclusive fullscreen) is shown the way the panel shows it: scaled into the
          16:10 area below the menu-bar strip, with the strip black.
  after:  a Mac Display capture (3456x2234, whole panel) shown as is, with the notch drawn over it.
Usage: make_mockup.py before.bmp after.bmp out.png [zoom box x0,y0,x1,y1 in panel px]
Every output is shrunk to fit 1920x1080 (the mod site's limit)."""
import sys
from PIL import Image, ImageDraw, ImageFont

PW, PH = 3456, 2234          # panel pixels
NOTCH = (1543, 1913, 64)     # x0, x1, height (px)
STRIP = PH - 2160            # menu-bar strip a 16:10 mode leaves black
MAX = (1920, 1080)           # largest image the mod site takes

def fit(im):
    s = min(1.0, MAX[0] / im.width, MAX[1] / im.height)
    return im if s == 1.0 else im.resize((round(im.width * s), round(im.height * s)), Image.LANCZOS)

def panel_before(src):
    im = Image.open(src).convert('RGB')
    p = Image.new('RGB', (PW, PH), 'black')
    p.paste(im.resize((PW, PH - STRIP), Image.BILINEAR), (0, STRIP))  # the display's scaler: soft upscale
    return p

def panel_after(src):
    im = Image.open(src).convert('RGB')
    return im if im.size == (PW, PH) else im.resize((PW, PH), Image.LANCZOS)

def laptop(panel, label, zoom=None, scale=0.5):
    bez, top_bez = 70, 70
    W, H = PW + 2 * bez, PH + top_bez + bez
    lid = Image.new('RGBA', (W, H + 140), (0, 0, 0, 0))
    d = ImageDraw.Draw(lid)
    d.rounded_rectangle((0, 0, W - 1, H - 1), radius=110, fill=(24, 24, 27, 255), outline=(70, 70, 76, 255), width=6)
    lid.paste(panel, (bez, top_bez))
    nx0, nx1, nh = NOTCH
    d.rounded_rectangle((bez + nx0, top_bez - 20, bez + nx1, top_bez + nh), radius=26, fill=(24, 24, 27, 255))
    d.rectangle((bez + nx0, top_bez - 20, bez + nx1, top_bez + 26), fill=(24, 24, 27, 255))
    d.ellipse((bez + (nx0 + nx1) // 2 - 9, top_bez + 22, bez + (nx0 + nx1) // 2 + 9, top_bez + 40), fill=(40, 44, 60, 255))
    # base
    d.rounded_rectangle((-60 + 0, H, W + 60, H + 110), radius=40, fill=(176, 178, 184, 255))
    d.rounded_rectangle((W // 2 - 280, H, W // 2 + 280, H + 40), radius=20, fill=(140, 142, 148, 255))
    base = Image.new('RGBA', (W + 120, H + 140), (0, 0, 0, 0)); base.paste(lid, (60, 0), lid)
    if zoom:  # magnified inset, bottom right of the screen
        x0, y0, x1, y1 = zoom
        crop = panel.crop(zoom).resize((int((x1 - x0) * 2.5), int((y1 - y0) * 2.5)), Image.NEAREST)
        ix, iy = 60 + bez + 80, top_bez + 180
        bd = ImageDraw.Draw(base)
        bd.rectangle((ix - 10, iy - 10, ix + crop.width + 10, iy + crop.height + 10), fill=(255, 255, 255, 255))
        base.paste(crop, (ix, iy))
        bd.rectangle((60 + bez + x0, top_bez + y0, 60 + bez + x1, top_bez + y1), outline=(255, 255, 255, 255), width=8)
    out = base.resize((int(base.width * scale), int(base.height * scale)), Image.LANCZOS)
    canvas = Image.new('RGBA', (out.width, out.height + 110), (0, 0, 0, 0))
    canvas.paste(out, (0, 110), out)
    cd = ImageDraw.Draw(canvas)
    try: font = ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial Bold.ttf', 64)
    except Exception: font = ImageFont.load_default()
    cd.text((canvas.width // 2, 50), label, font=font, fill=(30, 30, 30, 255), anchor='mm')
    return canvas

if __name__ == '__main__':
    before, after, out = sys.argv[1:4]
    zoom = tuple(int(v) for v in sys.argv[4].split(',')) if len(sys.argv) > 4 else None
    a = laptop(panel_before(before), 'Before: vanilla fullscreen (1920x1200, below the notch)', zoom)
    b = laptop(panel_after(after), 'After: Mac Essentials (3456x2234, whole display)', zoom)
    gap = 80
    sheet = Image.new('RGB', (a.width + b.width + gap * 3, max(a.height, b.height) + gap * 2), (245, 245, 247))
    sheet.paste(a, (gap, gap), a); sheet.paste(b, (a.width + gap * 2, gap), b)
    fit(sheet).save(out)
    for name, im in (('before', a), ('after', b)):
        single = Image.new('RGB', (im.width + gap * 2, im.height + gap * 2), (245, 245, 247)); single.paste(im, (gap, gap), im)
        fit(single).save(out.replace('.png', f'-{name}.png'))
    print('wrote', out)
