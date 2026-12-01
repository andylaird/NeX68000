"""Make core.nxi, the picture the Next's firmware shows for an extra core, from a photo of the machine.

Usage: python next/tools/make_nxi.py PHOTO [--out core.nxi] [--preview preview.png] [options]
       python next/tools/make_nxi.py --decode FILE.nxi --preview out.png

The format, taken from the firmware's own machines/next/core.nxi and machines/ql/core.nxi (28,376 bytes each):
  - 512 bytes of palette: 256 entries of two bytes, as nextreg 0x44 takes them (RRRGGGBB, then the low blue bit in
    bit 0 of the second byte). Entries 0-15 are the boot screen's fixed colours and entry 227 is E3 01 (the
    transparent colour); both are copied unchanged. The picture's own colours start at entry 16. The firmware's
    pictures use up to entry 84, so --colours defaults to 69 (entries 16-84).
  - 27,864 bytes of pixels: 258 x 108, column by column, each column from the top, one palette index a byte.
The backdrop is the firmware's: index 5 (dark blue) above the floor line, index 1 below it (from row 80 down,
as in the Next's picture; the QL's starts at row 81).

A PNG with transparency is used as it is: its alpha is the machine's outline (partly transparent edge pixels are
blended onto the backdrop). Otherwise the photo's background (a light, nearly grey backdrop, reached from the
photo's edges) is taken out. Either way the machine is scaled to fit and stood on the floor.
"""
import argparse
import sys
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image, ImageEnhance, ImageFilter

W, H = 258, 108
FIXED = bytes.fromhex("0000 0100 2a01 ff01 9201 2501 7b01 e401 5900 0301 fd00 f000 fc01 b700 5500 1700".replace(" ", ""))
SKY, FLOOR = 5, 1          # backdrop palette indices
FIRST_OWN = 16


def nxt_to_rgb(b0, b1):
    r, g, b = b0 >> 5, (b0 >> 2) & 7, ((b0 & 3) << 1) | (b1 & 1)
    return tuple(round(c * 255 / 7) for c in (r, g, b))


def rgb_to_nxt(rgb):
    r, g, b = (min(7, round(c * 7 / 255)) for c in rgb)
    return bytes([(r << 5) | (g << 2) | (b >> 1), b & 1])


def decode(path):
    d = Path(path).read_bytes()
    if len(d) != 512 + W * H:
        sys.exit(f"{path}: {len(d)} bytes, not {512 + W * H}")
    pal = [nxt_to_rgb(d[2 * i], d[2 * i + 1]) for i in range(256)]
    im = Image.new("RGB", (W, H))
    px = d[512:]
    for x in range(W):
        for y in range(H):
            im.putpixel((x, y), pal[px[x * H + y]])
    return im


def flood(ok):
    """Boolean array: the True cells of ok reachable from the edges (4-connected)."""
    h, w = ok.shape
    seen = np.zeros_like(ok)
    q = deque((y, x) for y in range(h) for x in (0, w - 1) if ok[y, x])
    q.extend((y, x) for x in range(w) for y in (0, h - 1) if ok[y, x])
    for yx in q:
        seen[yx] = True
    while q:
        y, x = q.popleft()
        for n in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1)):
            if 0 <= n[0] < h and 0 <= n[1] < w and ok[n] and not seen[n]:
                seen[n] = True
                q.append(n)
    return seen


def smooth(a, weight, radius):
    """Weighted blur (normalised convolution): a's local mean over the cells where weight is set."""
    def box(v):
        k = 2 * radius + 1
        p = np.pad(v, (radius + 1, radius)).cumsum(0).cumsum(1)     # a leading zero row/column, then the sums
        return p[k:, k:] - p[:-k, k:] - p[k:, :-k] + p[:-k, :-k]

    num, den = box((a * weight).astype(np.float64)), box(weight.astype(np.float64))
    return np.where(den > 1e-3, num / np.maximum(den, 1e-3), np.nan)


def background_mask(photo, tol, dev):
    """Alpha mask: 0 for the photo's background, 255 for the machine.

    A first fill takes everything light from the edges. That is too much (a light reflection on the machine passes
    too), but it is mostly backdrop, so it gives the backdrop's local brightness: a wide weighted blur, refined by
    dropping the pixels far from it. The final fill from the edges then takes only pixels within dev of that.
    """
    rgb = np.asarray(photo, np.float32)
    lum = rgb.mean(axis=2)
    grey = rgb.max(axis=2) - rgb.min(axis=2) <= 48
    bg = flood((rgb.min(axis=2) >= 255 - tol) & grey)
    for radius in (12, 8, 6):
        model = smooth(lum, bg.astype(np.float32), radius)
        bg &= np.abs(lum - np.nan_to_num(model, nan=-1e3)) <= dev
    model = smooth(lum, bg.astype(np.float32), 6)
    # where the backdrop is hidden for more than the blur reaches, carry the nearest row's model across
    for _ in range(64):
        if not np.isnan(model).any():
            break
        fill = smooth(np.nan_to_num(model), (~np.isnan(model)).astype(np.float32), 2)
        model = np.where(np.isnan(model), fill, model)
    near = np.abs(lum - np.nan_to_num(model, nan=-1e3)) <= dev
    final = flood(near & grey & (rgb.min(axis=2) >= 255 - tol))
    return Image.fromarray(np.where(final, 0, 255).astype(np.uint8)).filter(ImageFilter.MedianFilter(3))  # JPEG specks


def diffuse(rgb, inside, pal, strength):
    """Palette index for each pixel inside: Floyd-Steinberg, serpentine, with only strength of each pixel's error
    passed on (0: none, the nearest colour; 1: full). Error is not passed to or from pixels outside."""
    img = rgb.copy()
    h, w, _ = img.shape
    out = np.zeros((h, w), np.int32)
    for y in range(h):
        xs = range(w) if y % 2 == 0 else range(w - 1, -1, -1)
        d = 1 if y % 2 == 0 else -1
        for x in xs:
            if not inside[y, x]:
                continue
            v = img[y, x]
            i = int(((pal - v) ** 2).sum(axis=1).argmin())
            out[y, x] = i
            err = (v - pal[i]) * strength
            for dx, dy, k in ((d, 0, 7), (-d, 1, 3), (0, 1, 5), (d, 1, 1)):
                nx, ny = x + dx, y + dy
                if 0 <= nx < w and ny < h and inside[ny, nx]:
                    img[ny, nx] += err * (k / 16)
    return out


def make(args):
    src = Image.open(args.photo)
    transparent = src.mode in ("RGBA", "LA", "PA") or "transparency" in src.info
    if transparent:     # a cut-out: its alpha is the mask, and its edges are as the artist left them
        src = src.convert("RGBA")
        photo, mask = src.convert("RGB"), src.getchannel("A")
        erode = args.erode is True
    else:
        photo = src.convert("RGB")
        mask = background_mask(photo, args.tolerance, args.deviation)
        erode = args.erode is not False
    if args.saturation != 1:      # a slight tint becomes a whole step of colour in 3 bits a channel
        photo = ImageEnhance.Color(photo).enhance(args.saturation)
    if args.gamma != 1:           # a dark machine has only the bottom 2 or 3 of 8 levels: lift them
        photo = photo.point(lambda v: round(255 * (v / 255) ** (1 / args.gamma)))
    box = mask.getbbox()
    if not box:
        sys.exit("the whole photo was taken as background: lower --tolerance")
    photo, mask = photo.crop(box), mask.crop(box)

    # fit inside the picture, standing on the floor
    bottom = args.floor + args.stand
    scale = min((W - 2 * args.margin) / photo.width, (bottom - args.margin) / photo.height)
    sw, sh = max(1, round(photo.width * scale)), max(1, round(photo.height * scale))
    photo = photo.resize((sw, sh), Image.LANCZOS)
    mask = mask.filter(ImageFilter.MinFilter(3)) if erode else mask   # trim a photo's light fringe
    mask = mask.resize((sw, sh), Image.LANCZOS)
    ox, oy = (W - sw) // 2, bottom - sh

    fixed_pal = [nxt_to_rgb(FIXED[2 * i], FIXED[2 * i + 1]) for i in range(16)]
    sky, floor = fixed_pal[SKY], fixed_pal[FLOOR]
    back = Image.new("RGB", (W, H), sky)
    back.paste(floor, (0, args.floor, W, H))
    alpha = Image.new("L", (W, H), 0)
    alpha.paste(mask, (ox, oy))
    comp = back.copy()
    comp.paste(photo, (ox, oy), mask)

    # the machine's own colours: median cut over its pixels, then snapped to the Next's 9 bits
    a = alpha.load()
    c = comp.load()
    subject = [c[x, y] for x in range(W) for y in range(H) if a[x, y]]
    strip = Image.new("RGB", (len(subject), 1))
    strip.putdata(subject)
    # many dark colours fall on the same 9-bit value, so cut finely, snap, and keep the most used
    q = strip.quantize(colors=256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    flat = q.getpalette()
    use = {}
    for n, i in q.getcolors(256):
        e = rgb_to_nxt(flat[3 * i:3 * i + 3])
        use[e] = use.get(e, 0) + n
    for e in (rgb_to_nxt(sky), rgb_to_nxt(floor)):
        use.pop(e, None)
    own = sorted(use, key=use.get, reverse=True)[:args.colours]

    # map the machine onto backdrop + own colours, with error diffusion at --dither's strength
    cand = [rgb_to_nxt(sky), rgb_to_nxt(floor)] + own
    mp = diffuse(np.asarray(comp, np.float32), np.asarray(alpha) > 0,
                 np.array([nxt_to_rgb(*e) for e in cand], np.float32), args.dither)
    to_index = [SKY, FLOOR] + [FIRST_OWN + i for i in range(len(own))]

    pal = bytearray(512)
    pal[0:32] = FIXED
    pal[2 * 227:2 * 227 + 2] = b"\xe3\x01"
    for i, e in enumerate(own):
        pal[2 * (FIRST_OWN + i):2 * (FIRST_OWN + i) + 2] = e
    px = bytearray(W * H)
    for x in range(W):
        for y in range(H):
            if a[x, y] == 0:
                px[x * H + y] = SKY if y < args.floor else FLOOR
            else:
                px[x * H + y] = to_index[mp[y, x]]
    out = bytes(pal) + bytes(px)
    Path(args.out).write_bytes(out)
    print(f"wrote {args.out}: {len(out)} bytes, machine {sw}x{sh} at ({ox},{oy}), "
          f"{len(own)} own colours (entries {FIRST_OWN}-{FIRST_OWN + len(own) - 1})")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("photo", nargs="?", help="the photo (JPEG, PNG, ...) on a white background")
    ap.add_argument("--out", default="core.nxi")
    ap.add_argument("--preview", help="also write the result as a PNG (4x size) to look at")
    ap.add_argument("--decode", metavar="NXI", help="only turn an existing .nxi into --preview")
    ap.add_argument("--colours", type=int, default=69, help="the machine's own colours, at most (default 69)")
    ap.add_argument("--floor", type=int, default=80, help="first row of the floor (default 80)")
    ap.add_argument("--stand", type=int, default=14, help="rows the machine's bottom sits below the floor line")
    ap.add_argument("--margin", type=int, default=4, help="pixels kept clear at the top and the sides")
    ap.add_argument("--tolerance", type=int, default=96,
                    help="how far below white the background may be (0-255; default 96: a light studio backdrop)")
    ap.add_argument("--deviation", type=int, default=16,
                    help="how far a background pixel may be from the backdrop's local brightness (default 16)")
    ap.add_argument("--erode", dest="erode", action="store_true", default=None,
                    help="trim one pixel off the edge (the default for a photo, not for a transparent PNG)")
    ap.add_argument("--no-erode", dest="erode", action="store_false", help="keep the edge pixels")
    ap.add_argument("--dither", type=float, default=0.4,
                    help="error diffusion strength: 0 none, 1 full Floyd-Steinberg (default 0.4)")
    ap.add_argument("--no-dither", dest="dither", action="store_const", const=0.0, help="the same as --dither 0")
    ap.add_argument("--saturation", type=float, default=1.0, help="colour: 0 grey, 1 as it is (default)")
    ap.add_argument("--gamma", type=float, default=1.0, help="above 1 lightens the dark parts (default 1)")
    args = ap.parse_args()
    if not 1 <= args.colours <= 211:
        sys.exit("--colours: 1 to 211 (entries 16-226)")
    if args.decode:
        if not args.preview:
            sys.exit("--decode needs --preview")
    elif not args.photo:
        ap.error("a photo is needed (or --decode)")
    else:
        make(args)
    if args.preview:
        im = decode(args.decode or args.out)
        im.resize((W * 4, H * 4), Image.NEAREST).save(args.preview)
        print(f"wrote {args.preview}")


if __name__ == "__main__":
    main()
