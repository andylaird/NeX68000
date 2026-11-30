"""MIDI OUT adapter for the X68000 core on the ZX Spectrum Next: Gerbers, drill files, BOM and a preview.

A small card that plugs onto the Next's expansion edge connector (a Spectrum-style 2 x 28-way 0.1" edge with its key at
position 5) through a female straddle-mount card-edge connector, and gives a 5-pin DIN MIDI OUT socket:

    +5 V (edge 3B) --[R1 220R]-- DIN pin 4
    A15  (edge 1A) --[R2 220R]-- DIN pin 5       (the core's MIDI out: docs/x68000-next-midi.md)
    GND  (edge 6B, 7B) --------- DIN pin 2

Every other contact of the edge connector has a pad (the connector's tails are soldered to all of them, for strength)
but is connected to nothing.

Orientation (two tested Spectrum plug-in boards agree, and the Spectrum pinout puts A15, D7, D0 on the component side
and A14, +5 V, GND underneath): with the card's top (component) side up and the edge connector towards you, position 1
is the leftmost contact and the key is at position 5; top contacts are the "A15" row, bottom contacts the "A14" row.

Board: 76.2 x 34 mm, 2 layers, 1.6 mm (to suit straddle-mount connectors). Coordinates in mm, origin at the board's
bottom-left corner seen from the top, the edge-connector edge along y = 0.

Usage: python make_board.py          (writes gerbers/, MIDI-OUT-gerbers.zip, bom.csv, preview_top.png, preview_bottom.png)
"""
import csv
import math
import zipfile
from pathlib import Path

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
OUT = HERE / "gerbers"
NAME = "X68K-NEXT-MIDI-OUT"

W, H = 76.2, 34.0                      # board
PITCH = 2.54
X0 = (W - 27 * PITCH) / 2              # edge position 1 (3.81)
EDGE_PAD = (1.5, 5.0)                  # straddle pad: width x length
EDGE_Y0 = 0.4                          # pads start 0.4 mm in from the edge
TRACE = 0.6

def edge_x(p):
    return X0 + (p - 1) * PITCH

EDGE_YC = EDGE_Y0 + EDGE_PAD[1] / 2

# ---- the DIN socket: Pro Signal PSG03463 (footprint as TuDo-Makerspace/MIDI-Breakouts' MIDI_DIN5, built and used),
# rotated so its mating face is on the board's top edge (y = H). Footprint coordinates (KiCad, y towards the face) ->
# board: (cx - kx, cy + ky).
DIN_C = (38.1, H - 9.5)
def din(kx, ky):
    return (round(DIN_C[0] - kx, 4), round(DIN_C[1] + ky, 4))
DIN_PINS = {1: din(7.498, -2.997), 2: din(0.0, -3.0), 3: din(-7.498, -2.997),
            4: din(4.996, -5.499), 5: din(-4.996, -5.499)}
DIN_PEGS = [din(5.001, 6.998), din(-5.001, 6.998)]          # unplated location pegs
DIN_PAD, DIN_DRILL, DIN_PEG_DRILL = 2.5, 1.4, 1.4

# ---- resistors (axial 0207, 10.16 mm pitch) and the optional wire header
R1 = [(8.89, 15.0), (19.05, 15.0)]     # +5 V -> DIN 4
R2 = [(24.13, 11.0), (34.29, 11.0)]    # A15 -> DIN 5
R_PAD, R_DRILL = 1.8, 0.8
J2 = [(19.05, 26.0), (21.59, 26.0), (24.13, 26.0)]   # 1: DIN 4 side, 2: GND, 3: DIN 5 side (off-board socket)
J2_PAD, J2_DRILL = 1.7, 1.0
HOLES = [(4.5, 29.5), (W - 4.5, 29.5)]               # M3, unplated
HOLE_DRILL = 3.2

# ---- tracks: (layer, width, [points])
TRACKS = [
    # A15 (top): edge 1A -> R2 -> DIN 5; DIN 5 -> J2-3
    ("A15", "top", TRACE, [(edge_x(1), EDGE_Y0 + EDGE_PAD[1]), (edge_x(1), 11.0), R2[0]]),
    ("MIDI5", "top", TRACE, [R2[1], (43.1, 11.0), DIN_PINS[5]]),
    ("MIDI5", "top", TRACE, [DIN_PINS[5], (DIN_PINS[5][0], 28.0), (J2[2][0], 28.0), J2[2]]),
    # +5 V: edge 3B (bottom) -> R1; R1 -> DIN 4 (top); R1 -> J2-1 (top)
    ("+5V", "bottom", TRACE, [(edge_x(3), EDGE_Y0 + EDGE_PAD[1]), R1[0]]),
    ("MIDI4", "top", TRACE, [R1[1], (DIN_PINS[4][0], 15.0), DIN_PINS[4]]),
    ("MIDI4", "top", TRACE, [R1[1], J2[0]]),
    # GND (bottom): edge 6B + 7B -> DIN 2; a branch up to J2-2
    ("GND", "bottom", 0.8, [(edge_x(6), EDGE_Y0 + EDGE_PAD[1]), (edge_x(6), 8.0), (edge_x(7), 8.0)]),
    ("GND", "bottom", 0.8, [(edge_x(7), EDGE_Y0 + EDGE_PAD[1]), (edge_x(7), 8.0), (DIN_PINS[2][0], 8.0), DIN_PINS[2]]),
    ("GND", "bottom", 0.8, [(J2[1][0], 8.0), J2[1]]),
]

# ---------------------------------------------------------------------------------------------- text (outlines)
def text_polys(s, x, y, h, anchor="left", mirror=False, rot=0):
    """Polygons (lists of (x, y)) of string s, cap height h mm, at (x, y) = baseline start (or centre / end)."""
    from matplotlib.font_manager import FontProperties
    from matplotlib.textpath import TextPath
    fp = FontProperties(family="DejaVu Sans", weight="bold")
    tp = TextPath((0, 0), s, size=h / 0.729, prop=fp)
    polys = [p for p in tp.to_polygons() if len(p) >= 3]
    xs = [pt[0] for p in polys for pt in p]
    wdt = max(xs) - min(xs) if xs else 0
    dx = {"left": 0, "centre": -wdt / 2, "right": -wdt}[anchor]
    out = []
    for p in polys:
        q = []
        for px, py in p:
            px += dx
            if mirror:
                px = -px
            if rot == 90:
                px, py = -py, px
            q.append((x + px, y + py))
        out.append(q)
    return out


def area(p):
    return sum(p[i][0] * p[(i + 1) % len(p)][1] - p[(i + 1) % len(p)][0] * p[i][1] for i in range(len(p))) / 2


def text_layers(polys):
    """Split polygons into solids and holes (TrueType: holes wind the other way from outlines)."""
    if not polys:
        return [], []
    big = max(polys, key=lambda p: abs(area(p)))
    sign = area(big) > 0
    return [p for p in polys if (area(p) > 0) == sign], [p for p in polys if (area(p) > 0) != sign]

# ---------------------------------------------------------------------------------------------- silkscreen
def rect_lines(x0, y0, x1, y1):
    return [[(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)]]

SILK_W = 0.2
silk_top_lines = []
silk_top_text = []
silk_bot_text = []

def ttop(*a, **k):
    silk_top_text.extend(text_polys(*a, **k))

def tbot(s, x, y, h, anchor="left"):
    silk_bot_text.extend(text_polys(s, x, y, h, anchor={"left": "right", "right": "left"}.get(anchor, anchor),
                                    mirror=True))

# resistors
for (a, b), name in ((R1, "R1 220R"), (R2, "R2 220R")):
    cx = (a[0] + b[0]) / 2
    silk_top_lines += rect_lines(cx - 3.3, a[1] - 1.35, cx + 3.3, a[1] + 1.35)
    silk_top_lines += [[(a[0] + 1.1, a[1]), (cx - 3.3, a[1])], [(cx + 3.3, a[1]), (b[0] - 1.1, a[1])]]
    ttop(name, cx, a[1] + 1.9, 1.1, anchor="centre")
# DIN socket body (19 x 18 mm, face on the top edge)
silk_top_lines += [[(DIN_C[0] - 9.0, H - 0.3), (DIN_C[0] - 9.0, DIN_C[1] - 9.5), (DIN_C[0] + 9.0, DIN_C[1] - 9.5),
                    (DIN_C[0] + 9.0, H - 0.3)]]
ttop("J1  MIDI OUT", 61.5, 26.0, 1.2, anchor="centre")
for n in (2, 4, 5):
    x, y = DIN_PINS[n]
    ttop(str(n), x, y - 2.9, 1.0, anchor="centre")
# J2 (optional: an off-board DIN socket)
silk_top_lines += rect_lines(J2[0][0] - 1.4, 24.6, J2[2][0] + 1.4, 27.4)
ttop("4", J2[0][0], 28.1, 1.0, anchor="centre")
ttop("2", J2[1][0], 28.1, 1.0, anchor="centre")
ttop("5", J2[2][0], 28.1, 1.0, anchor="centre")
ttop("J2 (opt.)", J2[1][0], 30.0, 1.0, anchor="centre")
# edge connector
ttop("A15", edge_x(1) + 1.0, 6.4, 1.0)
silk_top_lines += [[(edge_x(5) - 0.9, 7.6), (edge_x(5), 6.2), (edge_x(5) + 0.9, 7.6), (edge_x(5) - 0.9, 7.6)]]
ttop("KEY", edge_x(5), 8.2, 1.0, anchor="centre")
ttop("J3  NEXT EXPANSION PORT  (2x28 0.1in, key at 5)", 20.5, 7.0, 1.0)
ttop("TOP = A15 SIDE", W - 2.0, 9.0, 1.0, anchor="right")
# title
ttop("X68000 MIDI OUT", 61.5, 21.5, 1.8, anchor="centre")
ttop("for the X68000 core on the", 61.5, 18.8, 1.0, anchor="centre")
ttop("ZX Spectrum Next (midi=on)", 61.5, 17.0, 1.0, anchor="centre")
ttop("v1.0", 61.5, 13.8, 1.0, anchor="centre")
# bottom
tbot("+5V", edge_x(3), 6.4, 1.0, anchor="centre")
tbot("GND", (edge_x(6) + edge_x(7)) / 2, 9.0, 1.0, anchor="centre")
tbot("BOTTOM = A14 SIDE", W / 2 + 8, 14.0, 1.2, anchor="centre")
tbot("X68000 MIDI OUT v1.0", W / 2 + 8, 11.5, 1.0, anchor="centre")

# ---------------------------------------------------------------------------------------------- pads per layer
edge_positions = [p for p in range(1, 29) if p != 5]
tht = ([(xy, "c", DIN_PAD, DIN_DRILL) for xy in DIN_PINS.values()] +
       [(xy, "c", R_PAD, R_DRILL) for xy in R1 + R2] +
       [(J2[0], "s", J2_PAD, J2_DRILL)] + [(xy, "c", J2_PAD, J2_DRILL) for xy in J2[1:]])

# ---------------------------------------------------------------------------------------------- Gerber writer
def fmt(v):
    return f"{int(round(v * 1e6))}"


class Gerber:
    def __init__(self, function, polarity="Positive"):
        self.lines = ["%FSLAX46Y46*%", "%MOMM*%", f"%TF.GenerationSoftware,X68000-Next,make_board.py,1.0*%",
                      f"%TF.FileFunction,{function}*%", f"%TF.FilePolarity,{polarity}*%", "%LPD*%"]
        self.aps = {}
        self.body = []
        self.cur = None

    def ap(self, kind, *dims):
        key = (kind,) + tuple(round(d, 4) for d in dims)
        if key not in self.aps:
            n = 10 + len(self.aps)
            self.aps[key] = n
            spec = "X".join(f"{d:.4f}" for d in dims)
            self.lines.append(f"%ADD{n}{kind},{spec}*%")
        return self.aps[key]

    def use(self, n):
        if self.cur != n:
            self.body.append(f"D{n}*")
            self.cur = n

    def flash(self, xy, kind, *dims):
        self.use(self.ap(kind, *dims))
        self.body.append(f"X{fmt(xy[0])}Y{fmt(xy[1])}D03*")

    def path(self, pts, width):
        self.use(self.ap("C", width))
        self.body.append(f"X{fmt(pts[0][0])}Y{fmt(pts[0][1])}D02*")
        for x, y in pts[1:]:
            self.body.append(f"X{fmt(x)}Y{fmt(y)}D01*")

    def region(self, poly, clear=False):
        if clear:
            self.body.append("%LPC*%")
        self.body.append("G36*")
        self.body.append(f"X{fmt(poly[0][0])}Y{fmt(poly[0][1])}D02*")
        for x, y in poly[1:] + [poly[0]]:
            self.body.append(f"X{fmt(x)}Y{fmt(y)}D01*")
        self.body.append("G37*")
        if clear:
            self.body.append("%LPD*%")

    def text(self, polys):
        solid, holes = text_layers(polys)
        for p in solid:
            self.region(p)
        for p in holes:
            self.region(p, clear=True)

    def write(self, path):
        path.write_text("\n".join(self.lines + ["G01*"] + self.body + ["M02*"]) + "\n", encoding="ascii",
                        newline="\n")


def copper(side):
    g = Gerber(f"Copper,L{1 if side == 'top' else 2},{'Top' if side == 'top' else 'Bot'}")
    for p in edge_positions:
        g.flash((edge_x(p), EDGE_YC), "R", *EDGE_PAD)
    for xy, shape, d, _ in tht:
        if shape == "s":
            g.flash(xy, "R", d, d)
        else:
            g.flash(xy, "C", d)
    for _, layer, w, pts in TRACKS:
        if layer == side:
            g.path(pts, w)
    return g


def mask(side):
    e = 0.1
    g = Gerber(f"Soldermask,{'Top' if side == 'top' else 'Bot'}", "Negative")
    for p in edge_positions:
        g.flash((edge_x(p), EDGE_YC), "R", EDGE_PAD[0] + e, EDGE_PAD[1] + e)
    for xy, shape, d, _ in tht:
        g.flash(xy, "R" if shape == "s" else "C", *((d + e, d + e) if shape == "s" else (d + e,)))
    for xy in DIN_PEGS:
        g.flash(xy, "C", DIN_PEG_DRILL + 0.2)
    for xy in HOLES:
        g.flash(xy, "C", HOLE_DRILL + 0.2)
    return g


def silk(side):
    g = Gerber(f"Legend,{'Top' if side == 'top' else 'Bot'}")
    if side == "top":
        for pts in silk_top_lines:
            g.path(pts, SILK_W)
        # one text item at a time, so its holes only clear itself
        g.text(silk_top_text)
    else:
        g.text(silk_bot_text)
    return g


def outline():
    g = Gerber("Profile,NP")
    g.path([(0, 0), (W, 0), (W, H), (0, H), (0, 0)], 0.1)
    return g


def drill(plated):
    if plated:
        holes = [(xy, dr) for xy, _, _, dr in tht]
    else:
        holes = [(xy, DIN_PEG_DRILL) for xy in DIN_PEGS] + [(xy, HOLE_DRILL) for xy in HOLES]
    tools = sorted({dr for _, dr in holes})
    lines = ["M48", f"; {NAME} {'plated' if plated else 'non-plated'} holes",
             f"; #@! TF.FileFunction,{'Plated' if plated else 'NonPlated'},1,2,{'PTH' if plated else 'NPTH'}",
             f";TYPE={'PLATED' if plated else 'NON_PLATED'}", "FMAT,2", "METRIC,TZ"]
    lines += [f"T{i + 1}C{d:.3f}" for i, d in enumerate(tools)]
    lines += ["%", "G90", "G05"]
    for i, d in enumerate(tools):
        lines.append(f"T{i + 1}")
        lines += [f"X{xy[0]:.3f}Y{xy[1]:.3f}" for xy, dr in holes if dr == d]
    lines.append("M30")
    return "\n".join(lines) + "\n"

# ---------------------------------------------------------------------------------------------- preview
def preview(side, path, scale=20):
    img = Image.new("RGB", (int(W * scale) + 40, int(H * scale) + 40), (40, 40, 40))
    d = ImageDraw.Draw(img)

    def P(x, y):
        if side == "bottom":
            x = W - x
        return (20 + x * scale, 20 + (H - y) * scale)

    d.rectangle([P(0, H), P(W, 0)] if side == "top" else [P(W, H), P(0, 0)], fill=(20, 90, 40))
    for _, layer, w, pts in TRACKS:
        if layer == side:
            d.line([P(*p) for p in pts], fill=(200, 160, 60), width=int(w * scale))
    for p in edge_positions:
        x, y = edge_x(p), EDGE_YC
        a, b = P(x - EDGE_PAD[0] / 2, y + EDGE_PAD[1] / 2), P(x + EDGE_PAD[0] / 2, y - EDGE_PAD[1] / 2)
        d.rectangle([min(a[0], b[0]), a[1], max(a[0], b[0]), b[1]], fill=(230, 190, 80))
    for xy, shape, dd, dr in tht:
        cx, cy = P(*xy)
        r = dd / 2 * scale
        if shape == "s":
            d.rectangle([cx - r, cy - r, cx + r, cy + r], fill=(230, 190, 80))
        else:
            d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(230, 190, 80))
        r = dr / 2 * scale
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(10, 10, 10))
    for xy, dr in [(xy, DIN_PEG_DRILL) for xy in DIN_PEGS] + [(xy, HOLE_DRILL) for xy in HOLES]:
        cx, cy = P(*xy)
        r = dr / 2 * scale
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(10, 10, 10))
    if side == "top":
        for pts in silk_top_lines:
            d.line([P(*p) for p in pts], fill=(240, 240, 240), width=max(1, int(SILK_W * scale)))
    solid, holes = text_layers(silk_top_text if side == "top" else silk_bot_text)
    for p in solid:
        d.polygon([P(*q) for q in p], fill=(240, 240, 240))
    for p in holes:
        d.polygon([P(*q) for q in p], fill=(20, 90, 40))
    img.save(path)

# ---------------------------------------------------------------------------------------------- BOM
BOM = [
    ("J3", 1, "Female card-edge connector, 2 x 28 way (56), 0.1 in (2.54 mm) pitch, straddle mount for 1.6 mm PCB "
     "(a Spectrum expansion connector; often cut down from a longer one). Remove contact 5 on both rows and fit a "
     "polarising key there (a sliver of 1.6 mm PCB or plastic)", "Retro suppliers sell these as "
     "'ZX Spectrum edge connector'"),
    ("J1", 1, "5-pin 180 degree DIN socket, right angle, PCB mount", "Pro Signal PSG03463 (Farnell / CPC); the "
     "footprint is that part's"),
    ("R1, R2", 2, "220 ohm resistor, 0.25 W, axial (0207), 10.16 mm (0.4 in) lead spacing", "any"),
    ("J2", 0, "Optional: 1 x 3 pin header, 0.1 in, to wire a panel-mount DIN socket instead of J1 "
     "(J2-1 to DIN pin 4, J2-2 to DIN pin 2, J2-3 to DIN pin 5)", "any"),
    ("-", 2, "Optional: M3 nylon spacer / foot under the card's far corners, height to suit", "any"),
]


NETS = {"A15": [(edge_x(1), EDGE_YC), R2[0]], "MIDI5": [R2[1], DIN_PINS[5], J2[2]],
        "+5V": [(edge_x(3), EDGE_YC), R1[0]], "MIDI4": [R1[1], DIN_PINS[4], J2[0]],
        "GND": [(edge_x(6), EDGE_YC), (edge_x(7), EDGE_YC), DIN_PINS[2], J2[1]]}


def net_of(xy):
    for n, pts in NETS.items():
        if any(abs(xy[0] - p[0]) < 1e-6 and abs(xy[1] - p[1]) < 1e-6 for p in pts):
            return n
    return f"nc{xy}"


def seg_dist(p, a, b):
    ax, ay, bx, by, px, py = *a, *b, *p
    dx, dy = bx - ax, by - ay
    t = 0 if dx == dy == 0 else max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)))
    return math.hypot(px - ax - t * dx, py - ay - t * dy)


def check():
    """Copper clearance between different nets on each layer (pads as circles / rectangles sampled along their
    outline, tracks as segments), holes against tracks, and copper against the board edge. Returns the minimum."""
    worst = []
    for side in ("top", "bottom"):
        items = []                                  # (net, kind, geometry)
        for p in edge_positions:
            n = net_of((edge_x(p), EDGE_YC))
            x, y = edge_x(p), EDGE_YC
            hw, hl = EDGE_PAD[0] / 2, EDGE_PAD[1] / 2
            pts = [(x + hw * i / 4, y + hl * j / 10) for i in range(-4, 5) for j in (-10, 10)] + \
                  [(x + hw * i, y + hl * j / 10) for i in (-1, 1) for j in range(-10, 11)]
            items.append((n, "pts", pts))
        for xy, shape, d, _ in tht:
            items.append((net_of(xy), "circle", (xy, d / 2 * (math.sqrt(2) if shape == "s" else 1))))
        for n, layer, w, pts in TRACKS:
            if layer == side:
                for a, b in zip(pts, pts[1:]):
                    items.append((n, "seg", (a, b, w / 2)))

        def dist(i, j):
            (_, ki, gi), (_, kj, gj) = i, j
            def samples(k, g):
                if k == "pts":
                    return [(p, 0) for p in g]
                if k == "circle":
                    (cx, cy), r = g
                    return [((cx + r * math.cos(t / 16 * math.pi), cy + r * math.sin(t / 16 * math.pi)), 0)
                            for t in range(32)]
                a, b, r = g
                return [((a[0] + (b[0] - a[0]) * t / 40, a[1] + (b[1] - a[1]) * t / 40), r) for t in range(41)]
            def to(p, k, g):
                if k == "seg":
                    return seg_dist(p, g[0], g[1]) - g[2]
                if k == "circle":
                    return math.hypot(p[0] - g[0][0], p[1] - g[0][1]) - g[1]
                return min(math.hypot(p[0] - q[0], p[1] - q[1]) for q in g)
            return min(to(p, kj, gj) - r for p, r in samples(ki, gi))

        for i in range(len(items)):
            for j in range(i + 1, len(items)):
                if items[i][0] != items[j][0]:
                    worst.append((dist(items[i], items[j]), side, items[i][0], items[j][0]))
        for n, k, g in items:                        # tracks against unplated holes
            if k == "seg":
                for xy, dr in [(xy, DIN_PEG_DRILL) for xy in DIN_PEGS] + [(xy, HOLE_DRILL) for xy in HOLES]:
                    worst.append((seg_dist(xy, g[0], g[1]) - g[2] - dr / 2, side, n, "hole"))
    worst.sort()
    return worst


def main():
    w = check()
    print("closest copper between nets: " + "; ".join(f"{d:.2f} mm ({s}: {a} / {b})" for d, s, a, b in w[:4]))
    if w[0][0] < 0.3:
        raise SystemExit("clearance below 0.3 mm")
    OUT.mkdir(exist_ok=True)
    files = {
        f"{NAME}-F_Cu.gtl": copper("top"), f"{NAME}-B_Cu.gbl": copper("bottom"),
        f"{NAME}-F_Mask.gts": mask("top"), f"{NAME}-B_Mask.gbs": mask("bottom"),
        f"{NAME}-F_Silkscreen.gto": silk("top"), f"{NAME}-B_Silkscreen.gbo": silk("bottom"),
        f"{NAME}-Edge_Cuts.gm1": outline(),
    }
    for n, g in files.items():
        g.write(OUT / n)
    (OUT / f"{NAME}-PTH.drl").write_text(drill(True), encoding="ascii", newline="\n")
    (OUT / f"{NAME}-NPTH.drl").write_text(drill(False), encoding="ascii", newline="\n")
    with zipfile.ZipFile(HERE / f"{NAME}-gerbers.zip", "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(OUT.iterdir()):
            z.write(f, f.name)
    with open(HERE / "bom.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["Ref", "Qty", "Description", "Part"])
        w.writerows(BOM)
    preview("top", HERE / "preview_top.png")
    preview("bottom", HERE / "preview_bottom.png")
    print("wrote", ", ".join(sorted(p.name for p in OUT.iterdir())))


if __name__ == "__main__":
    main()
