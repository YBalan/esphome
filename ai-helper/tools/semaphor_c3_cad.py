"""Generates the enclosure of the USB semaphore (semaphore-usb-device.yaml): an ESP32-C3 SuperMini plugged
into the PC by USB-C, a 3-LED WS2812 strip and a 12 mm passive buzzer.

It is the WiFi semaphore's enclosure (stl/Semaphor - Sem Bottom.stl and Sem Top.stl) redesigned for the C3:
same wall/lid style, same three Ø10 LED windows on the strip pitch with the slanted light tubes, same four
corner screws, same 15 x 15 mm holder pattern in the floor (so "Semaphor - Holder.stl" and "Semaphor - Screw.stl"
fit unchanged). What is different: the box is 10 mm longer to make room for the board, a USB-C opening in the end
wall, a pocket for the board, and the buzzer sits inside the box on the floor (a ring at the end opposite the
board, sound hole through the floor, dropped in from the top) like in the WiFi box, so the lid is a plain
three-window panel with the visors facing out.

The board has its own zone at the USB-C end: nothing is above it while it is installed (the strip bar ends before
it and the strip, which hangs a little over the board, goes in afterwards), so it drops straight in, and there is
1 mm of play along its length; across it the guide ribs are only 0.1 mm wider than the board (measured: 17.88).

It builds the variants listed in VARIANTS:
    "Semaphor C3"            USB-C on the right (+X) end, 22 mm deep like the WiFi box
    "Semaphor C3 Left Thin"  mirrored: USB-C on the left (-X) end, 14 mm deep

Run it with FreeCAD's command line (no GUI needed):
    "C:\\Program Files\\FreeCAD 1.1\\bin\\FreeCADCmd.exe" ai-helper\\tools\\semaphor_c3_cad.py
For each variant it writes into ai-helper/stl/ (NAME is the variant's name):
    NAME.FCStd                     the FreeCAD project (print parts + an assembly preview with the electronics)
    NAME - Sem Bottom.stl          the box, as printed (floor on the bed, open side up)
    NAME - Sem Top.stl             the lid, as printed (face on the bed, visors up)
    NAME - Sem Clamp.stl           the hold-down post for the board, as printed (standing on its flat end)

The board has no mounting holes, so a small post holds it: it stands on the board (on the chip, at the middle of
the board) and is screwed to the lid from outside with one of the corner screws (Ø2.8 hole in the lid, Ø2.1 pilot
hole in the post). Screw it to the lid first, then close the box: the post's flat end touches the board and the
board can no longer rattle or lift. The post is CLAMP_PRELOAD longer than the gap, so closing the lid presses it
on lightly (the 1 mm lid gives a little).

All lengths are millimetres. Box coordinates: origin at the centre of the box in X/Y, Z = 0 on the inside of
the floor, the floor is Z -2..0 and the walls end at Z = H (the lid closes the box at Z = H..H+1).
"""
import math
import os

import FreeCAD
import Part
from FreeCAD import Placement, Rotation, Vector

try:
    import MeshPart
except Exception:  # pragma: no cover - FreeCAD builds without the Mesh modules
    MeshPart = None

# --------------------------------------------------------------------------------------------- parameters
L, W = 74.0, 29.0            # outside length x width (the WiFi box is 64 x 29)
WALL = 2.0
FLOOR = 2.0
# Per variant, set by configure(): H (inside depth, the walls end at Z = H), MIRROR, PILOT_DEPTH, TAB_T, TAB_GUSSET,
# STRIP_TOP_Z and BAR_TOP_Z. The model is always built with the USB-C at +X and mirrored at the end if wanted.
CAV_L, CAV_W = L - 2 * WALL, W - 2 * WALL

# Lid: 1 mm plate, three Ø10 windows with Ø13 visors. Pitch and visors are copied from the WiFi lid. The visors
# point OUT of the box (the lid is printed with them up and mounted the same way up, the printed face on the box).
PLATE = 1.0
LED_PITCH = 16.72            # WS2812 strip with 60 LED/m
LED_FIRST_FROM_END = 11.86   # distance from the left end of the lid to the first window centre
WINDOW_D, TUBE_D = 10.0, 13.0
TUBE_LEN = 5.5               # visor length at the lid centre line; the top is slanted 1:5 (11.3 deg), tall side +Y
TUBE_SLOPE = 0.2
TILT = math.degrees(math.atan(TUBE_SLOPE))
N_LED = 3
LED_X = [-L / 2 + LED_FIRST_FROM_END + i * LED_PITCH for i in range(N_LED)]

# Corner screws (the same 29.5 x 12.1 offsets as the WiFi box, from the centre): Ø2.8 in the lid, Ø2.1 pilot holes.
SCREW_DX, SCREW_DY = L / 2 - 2.5, W / 2 - 2.4
SCREW_LID_D, SCREW_PILOT_D = 2.8, 2.1
POST_R = 2.7
# (PILOT_DEPTH, the blind pilot hole in each corner post from the rim down, is per variant)

# Holder: four bosses on a 15 x 15 mm square around the centre, Ø2.2 holes through floor and boss (as the WiFi box).
BOSS_PITCH, BOSS_D, BOSS_H, BOSS_HOLE_D = 15.0, 5.2, 7.0, 2.2

# ESP32-C3 SuperMini: 22.52 x 17.88 mm (width measured on the real board), 1.2 mm PCB, USB-C on one short edge. Its
# USB-C is at the +X end wall. The guide ribs leave BOARD_CLEAR each side of the board; BOARD_SLACK is the play along
# the board between its far end and the end wall of the strip bar (that is what makes room for the print tolerance).
BOARD_L, BOARD_W, BOARD_T = 22.52, 17.88, 1.2
BOARD_PAD_H = 2.0            # four rests under the PCB
BOARD_CLEAR = 0.1
BOARD_SLACK = 1.0
BOARD_X = CAV_L / 2 - BOARD_L / 2 - 0.1
USB_PORT_Z = BOARD_PAD_H + BOARD_T + 1.6      # centre of the receptacle above the floor
USB_CUT_W, USB_CUT_H = 12.4, 7.6              # room for the plug's overmould, not just the receptacle
RIB_H = BOARD_PAD_H + BOARD_T + 1.5
# The chip (an estimate: 7.0 x 6.4 x 1.0 mm, its middle CHIP_DX from the board's middle towards the antenna end) is
# what the hold-down post stands on. If it is somewhere else on your board, change CHIP_DX/CHIP_H and run again.
CHIP_DX, CHIP_L, CHIP_W, CHIP_H = -2.5, 7.0, 6.4, 1.0
CLAMP_X = BOARD_X + CHIP_DX
CLAMP_D = 6.0                # post diameter; its flat end is the bearing face
CLAMP_BEAR_Z = BOARD_PAD_H + BOARD_T + CHIP_H # Z of the surface the post stands on
CLAMP_PRELOAD = 0.1          # the printed post is this much longer than the gap (the lid flexes a hair)
CLAMP_PILOT_DEPTH = 8.0      # pilot hole for the lid screw, from the post's top (never deeper than length - 2)

# LED strip: flat, just behind the lid plate with the LEDs (1.6 mm bodies) poking into the windows. It lies on a bar
# that rises from the floor between the holder bosses; its left tip rests on a small gusseted tab on the end wall.
STRIP_W, STRIP_T, STRIP_LED = 10.0, 0.8, 1.6
STRIP_GAP = 0.8                              # strip top face below the inner face of the lid
BAR_W = 9.4                                  # STRIP_TOP_Z = H - STRIP_GAP, BAR_TOP_Z = STRIP_TOP_Z - STRIP_T (per variant)
STRIP_X0 = LED_X[0] - LED_PITCH / 2          # a strip cut to 3 LEDs, 50.2 mm long
STRIP_X1 = LED_X[-1] + LED_PITCH / 2
# The bar is a plain block that stops BOARD_SLACK before the board's far end (it is the board's end stop). The strip's
# last 5 mm hangs over the board, 6+ mm above its parts; the strip goes in after the board.
BAR_X1 = CAV_L / 2 - 0.1 - BOARD_L - BOARD_SLACK
# (BAR_PILLAR_X, the left end of the bar, and BUZ_X, the buzzer's x, are set by configure())
TAB_X1 = STRIP_X0 + 2.0                      # the shelf under the strip's tip, from the end wall to here
# (TAB_T, the thickness of that shelf, and whether it has a 45 deg gusset under it are per variant)

# Buzzer: Ø12 x 6.5 mm (HXD type with the "+" seal; Ø12 is measured, the height is taken from the photo and rounded
# up) inside the box at the left end, sound face down on a Ø3 hole in the floor, held by a ring that is just
# 1 mm thick and 0.1 mm bigger than the buzzer on each side. Nothing is above it, so it drops in from the top; the
# ring has a slot (towards +Y) for the wires.
BUZ_D, BUZ_H = 12.0, 6.5
BUZ_RING_CLEAR = 0.1
BUZ_RING_ID = BUZ_D + 2 * BUZ_RING_CLEAR
BUZ_RING_OD, BUZ_RING_H = BUZ_RING_ID + 2.0, 3.0
BUZ_BAR_GAP = 0.1                                    # from the inside of the ring to the end of the strip holder (the bar)
BAR_PILLAR_X0 = -CAV_L / 2 + 15.0                    # where the bar would start; the ring is put next to it (configure())
BUZ_X_MIN = -CAV_L / 2 - 0.2 + BUZ_RING_OD / 2       # the ring may dip 0.2 mm into the end wall, no further
BUZ_HOLE_D = 3.0
BUZ_SLOT_W = 3.2
BUZ_CLEAR = 0.4                              # air between the buzzer top and whatever is above it
BAR_X0 = -CAV_L / 2 - 0.5                    # 0.5 mm into the end wall so the tab fuses with it

VARIANTS = [
    # H = 20 like the WiFi box; the shelf has a 45 deg gusset, the pilot holes are deep.
    dict(name="Semaphor C3", h=20.0, mirror=False, pilot_depth=12.0, tab_t=2.0, tab_gusset=True),
    # H = 12: the buzzer sits under the strip's tip, so the shelf above it is thin (1.4 mm) and the buzzer is moved
    # away from the wall if the shelf's 45 deg gusset would touch it (see configure()).
    dict(name="Semaphor C3 Left Thin", h=12.0, mirror=True, pilot_depth=8.0, tab_t=1.4, tab_gusset=True),
]


def configure(v):
    global H, MIRROR, PILOT_DEPTH, TAB_T, TAB_GUSSET, STRIP_TOP_Z, BAR_TOP_Z, BUZ_X, BAR_PILLAR_X
    H, MIRROR, PILOT_DEPTH, TAB_T, TAB_GUSSET = v["h"], v["mirror"], v["pilot_depth"], v["tab_t"], v["tab_gusset"]
    STRIP_TOP_Z = H - STRIP_GAP
    BAR_TOP_Z = STRIP_TOP_Z - STRIP_T
    # The ring sits next to the strip holder: the inside of the ring is BUZ_BAR_GAP from the end of the bar (the ring's
    # wall on that side runs into the bar). The shelf under the strip's tip may have a 45 deg gusset down to the end wall,
    # which is over the buzzer if the buzzer is close to the wall: then the ring (and with it the bar's end) moves on
    # until the gusset is BUZ_CLEAR above the buzzer's top.
    BUZ_X = max(BUZ_X_MIN, BAR_PILLAR_X0 - BUZ_BAR_GAP - BUZ_RING_ID / 2)
    if TAB_GUSSET:
        z_under_tip = BAR_TOP_Z - TAB_T
        x_edge = TAB_X1 - (z_under_tip - (BUZ_H + BUZ_CLEAR))     # x where the gusset's underside is BUZ_H + BUZ_CLEAR
        BUZ_X = max(BUZ_X, x_edge + BUZ_D / 2)
    BAR_PILLAR_X = BUZ_X + BUZ_RING_ID / 2 + BUZ_BAR_GAP          # the bar is solid down to the floor from here


HERE = os.path.dirname(os.path.abspath(__file__)) if "__file__" in globals() else r"d:\esphome\ai-helper\tools"
OUT = os.path.normpath(os.path.join(HERE, "..", "stl"))


# --------------------------------------------------------------------------------------------- helpers
def box(x0, x1, y0, y1, z0, z1):
    return Part.makeBox(x1 - x0, y1 - y0, z1 - z0, Vector(x0, y0, z0))


def cyl(x, y, z0, z1, d):
    return Part.makeCylinder(d / 2.0, z1 - z0, Vector(x, y, z0), Vector(0, 0, 1))


def above_plane(z_at_centre):
    """Everything above the plane z = z_at_centre + y * TUBE_SLOPE."""
    cutter = Part.makeBox(300, 300, 60, Vector(-150, -150, 0))
    cutter.rotate(Vector(0, 0, 0), Vector(1, 0, 0), TILT)
    cutter.translate(Vector(0, 0, z_at_centre))
    return cutter


def fuse_all(shapes):
    out = shapes[0]
    for s in shapes[1:]:
        out = out.fuse(s)
    return out.removeSplitter()


# --------------------------------------------------------------------------------------------- the lid
def make_lid():
    """As printed: the plate is Z -1..0 (face on the bed), the light tubes stand up from Z = 0."""
    plate = box(-L / 2, L / 2, -W / 2, W / 2, -PLATE, 0)
    tubes = [cyl(x, 0, 0, TUBE_LEN + 4, TUBE_D) for x in LED_X]
    tubes = [t.cut(above_plane(TUBE_LEN)) for t in tubes]
    lid = fuse_all([plate] + tubes)
    for x in LED_X:
        lid = lid.cut(cyl(x, 0, -PLATE - 1, TUBE_LEN + 5, WINDOW_D))
    for sx in (-1, 1):
        for sy in (-1, 1):
            lid = lid.cut(cyl(sx * SCREW_DX, sy * SCREW_DY, -PLATE - 1, 1, SCREW_LID_D))
    lid = lid.cut(cyl(CLAMP_X, 0, -PLATE - 1, 1, SCREW_LID_D))          # the screw of the board's hold-down post
    return lid.removeSplitter()


# --------------------------------------------------------------------------------------------- the box
def make_box():
    """As printed: the floor is Z -2..0 (on the bed), the walls go up to Z = H, the open side is up."""
    outer = box(-L / 2, L / 2, -W / 2, W / 2, -FLOOR, H)
    shell = outer.cut(box(-CAV_L / 2, CAV_L / 2, -CAV_W / 2, CAV_W / 2, 0, H + 1))

    parts = [shell]
    for sx in (-1, 1):                                # corner posts for the lid screws
        for sy in (-1, 1):
            post = cyl(sx * SCREW_DX, sy * SCREW_DY, 0, H, 2 * POST_R).common(outer)
            parts.append(post)
    for sx in (-1, 1):                                # holder bosses
        for sy in (-1, 1):
            parts.append(cyl(sx * BOSS_PITCH / 2, sy * BOSS_PITCH / 2, 0, BOSS_H, BOSS_D))

    # strip bar: a plain block with a flat top, solid down to the floor between the holder bosses. It ends before the
    # board (BOARD_SLACK from its far end), so nothing overhangs the board and the board drops straight in.
    parts.append(box(BAR_PILLAR_X, BAR_X1, -BAR_W / 2, BAR_W / 2, 0, BAR_TOP_Z))
    # shelf on the left end wall under the strip's tip, with a 45 deg gusset under it if the variant has room for one
    if TAB_GUSSET:
        tab = [Vector(BAR_X0, -BAR_W / 2, BAR_TOP_Z), Vector(TAB_X1, -BAR_W / 2, BAR_TOP_Z),
               Vector(TAB_X1, -BAR_W / 2, BAR_TOP_Z - TAB_T),
               Vector(BAR_X0, -BAR_W / 2, BAR_TOP_Z - TAB_T - (TAB_X1 - BAR_X0))]
        tab.append(tab[0])
        parts.append(Part.Face(Part.makePolygon(tab)).extrude(Vector(0, BAR_W, 0)))
    else:
        parts.append(box(BAR_X0, TAB_X1, -BAR_W / 2, BAR_W / 2, BAR_TOP_Z - TAB_T, BAR_TOP_Z))

    # buzzer ring on the floor
    parts.append(cyl(BUZ_X, 0, 0, BUZ_RING_H, BUZ_RING_OD))

    # board: four rests, two guide ribs per side
    bx0, bx1 = BOARD_X - BOARD_L / 2, BOARD_X + BOARD_L / 2
    for x0, x1 in ((bx0 + 1.0, bx0 + 4.0), (bx1 - 4.0, bx1 - 1.0)):
        for y0, y1 in ((-BOARD_W / 2 + 1.0, -BOARD_W / 2 + 4.0), (BOARD_W / 2 - 4.0, BOARD_W / 2 - 1.0)):
            parts.append(box(x0, x1, y0, y1, 0, BOARD_PAD_H))
    gy = BOARD_W / 2 + BOARD_CLEAR
    for x0, x1 in ((bx0 + 1.0, bx0 + 7.0), (bx1 - 10.0, bx1 - 4.0)):
        parts.append(box(x0, x1, gy, gy + 1.2, 0, RIB_H))
        parts.append(box(x0, x1, -gy - 1.2, -gy, 0, RIB_H))

    body = fuse_all(parts)
    body = body.cut(cyl(BUZ_X, 0, 0, BUZ_RING_H + 1, BUZ_RING_ID))                                  # buzzer seat
    body = body.cut(box(BUZ_X - BUZ_SLOT_W / 2, BUZ_X + BUZ_SLOT_W / 2,
                        BUZ_RING_ID / 2 - 1.0, BUZ_RING_OD / 2 + 1.0, 0, BUZ_RING_H + 1))           # wire slot (+Y)
    body = body.cut(cyl(BUZ_X, 0, -FLOOR - 1, 0.5, BUZ_HOLE_D))                                     # sound hole
    for sx in (-1, 1):
        for sy in (-1, 1):
            body = body.cut(cyl(sx * SCREW_DX, sy * SCREW_DY, H - PILOT_DEPTH, H + 1, SCREW_PILOT_D))
            body = body.cut(cyl(sx * BOSS_PITCH / 2, sy * BOSS_PITCH / 2, -FLOOR - 1, BOSS_H + 1, BOSS_HOLE_D))
    # USB-C opening in the +X end wall
    zc = USB_PORT_Z
    body = body.cut(box(CAV_L / 2 - 0.5, L / 2 + 1, -USB_CUT_W / 2, USB_CUT_W / 2, zc - USB_CUT_H / 2, zc + USB_CUT_H / 2))
    return body.removeSplitter()


# --------------------------------------------------------------------------------------------- the hold-down post
def make_clamp(length):
    """As printed: standing on its flat bearing end (Z = 0), the pilot hole for the lid screw open at the top."""
    post = cyl(0, 0, 0, length, CLAMP_D)
    depth = min(CLAMP_PILOT_DEPTH, length - 2.0)
    post = post.cut(cyl(0, 0, length - depth, length + 1, SCREW_PILOT_D))
    return post.removeSplitter()


# --------------------------------------------------------------------------------------------- reference parts
def ref_board():
    pcb = box(BOARD_X - BOARD_L / 2, BOARD_X + BOARD_L / 2, -BOARD_W / 2, BOARD_W / 2, BOARD_PAD_H, BOARD_PAD_H + BOARD_T)
    top = BOARD_PAD_H + BOARD_T
    usb = box(BOARD_X + BOARD_L / 2 - 7.3, BOARD_X + BOARD_L / 2 + 0.3, -4.47, 4.47, top, top + 3.2)
    chip = box(BOARD_X + CHIP_DX - CHIP_L / 2, BOARD_X + CHIP_DX + CHIP_L / 2, -CHIP_W / 2, CHIP_W / 2, top, top + CHIP_H)
    return fuse_all([pcb, usb, chip])


def ref_strip():
    """3-LED strip, flat on the bar; the LED bodies point up into the lid windows."""
    parts = [box(STRIP_X0, STRIP_X1, -STRIP_W / 2, STRIP_W / 2, STRIP_TOP_Z - STRIP_T, STRIP_TOP_Z)]
    parts += [box(x - 2.5, x + 2.5, -2.5, 2.5, STRIP_TOP_Z, STRIP_TOP_Z + STRIP_LED) for x in LED_X]
    return fuse_all(parts)


def ref_buzzer():
    return cyl(BUZ_X, 0, 0, BUZ_H, BUZ_D)


def lid_in_place(lid):
    """Same way up as printed (visors out); the printed face (Z = -PLATE) goes on the rim of the box (Z = H)."""
    out = lid.copy()
    out.translate(Vector(0, 0, H + PLATE))
    return out


def overlap(a, b):
    try:
        return a.common(b).Volume
    except Exception:
        return float("nan")


# --------------------------------------------------------------------------------------------- build
def build():
    lid = make_lid()
    body = make_box()
    board, strip, buzzer = ref_board(), ref_strip(), ref_buzzer()

    # Can the board be installed? It is lowered straight down (nothing may be above it) 0.5 mm from the end wall, then
    # pushed against the wall so the USB-C goes into the opening, and a plug pushes it back by up to BOARD_SLACK. Checked
    # on the shapes as built (USB-C at +X) before they are mirrored; every volume must be 0.
    bx0, bx1 = BOARD_X - BOARD_L / 2, BOARD_X + BOARD_L / 2
    sweep = box(bx0 - 0.5, bx1 - 0.5, -BOARD_W / 2, BOARD_W / 2, BOARD_PAD_H + 0.02, H + 10)    # the whole board column
    travel = box(bx0 - BOARD_SLACK + 0.02, bx1, -BOARD_W / 2, BOARD_W / 2, BOARD_PAD_H + 0.02, BOARD_PAD_H + BOARD_T + 1.0)
    usb_col = box(bx1 - 7.3 - 0.5, bx1 + 0.3, -4.47, 4.47, BOARD_PAD_H + BOARD_T, BOARD_PAD_H + BOARD_T + 3.2)
    install = {
        "board dropped in": overlap(body, sweep),
        "board travel": overlap(body, travel),
        "board USB in cut": overlap(body, usb_col),
    }
    bar_support = min(1.0, (min(BAR_X1, STRIP_X1) - (LED_X[-1] - 2.5)) / 5.0)   # share of the 3rd LED body on the bar

    # Hold-down post: its flat end stands on the board at CLAMP_BEAR_Z and its top is on the lid's inner face (Z = H).
    # Checked at the nominal length (just touching); the printed post is CLAMP_PRELOAD longer.
    clamp_len = H - CLAMP_BEAR_Z
    clamp_print = make_clamp(clamp_len + CLAMP_PRELOAD)
    clamp_placed = make_clamp(clamp_len)
    clamp_placed.translate(Vector(CLAMP_X, 0, CLAMP_BEAR_Z))
    under = board.common(cyl(CLAMP_X, 0, BOARD_PAD_H, H, CLAMP_D))            # what is under the post's flat end
    bear_z = under.BoundBox.ZMax if under.Volume > 0 else float("nan")

    if MIRROR:                                          # everything was built with the USB-C at +X
        lid, body, board, strip, buzzer, clamp_placed = [s.mirror(Vector(0, 0, 0), Vector(1, 0, 0))
                                                         for s in (lid, body, board, strip, buzzer, clamp_placed)]
    lid_placed = lid_in_place(lid)

    checks = {
        "box     x board": overlap(body, board),
        "box     x strip": overlap(body, strip),
        "box     x buzzer": overlap(body, buzzer),
        "lid     x box": overlap(lid_placed, body),
        "lid     x strip": overlap(lid_placed, strip),
        "lid     x buzzer": overlap(lid_placed, buzzer),
        "lid     x board": overlap(lid_placed, board),
        "board   x strip": overlap(board, strip),
        "board   x buzzer": overlap(board, buzzer),
        "clamp   x box": overlap(clamp_placed, body),
        "clamp   x lid": overlap(clamp_placed, lid_placed),
        "clamp   x board": overlap(clamp_placed, board),
        "clamp   x strip": overlap(clamp_placed, strip),
        "clamp   x buzzer": overlap(clamp_placed, buzzer),
    }
    checks.update(install)
    checks["3rd LED on the bar (share)"] = bar_support
    checks["clamp stands on Z (want %.1f)" % CLAMP_BEAR_Z] = bear_z
    checks["clamp length printed (mm)"] = clamp_len + CLAMP_PRELOAD
    return lid, body, board, strip, buzzer, lid_placed, checks, clamp_print, clamp_placed


def save(name, lid, body, board, strip, buzzer, lid_placed, clamp_print, clamp_placed):
    os.makedirs(OUT, exist_ok=True)
    doc = FreeCAD.newDocument("SemaphorC3")
    doc.Label = name
    doc.Comment = ("USB semaphore enclosure for semaphore-usb-device.yaml (ESP32-C3 SuperMini, 3-LED WS2812 strip, "
                   "12 mm passive buzzer). Generated by ai-helper/tools/semaphor_c3_cad.py - edit the parameters "
                   "there and run it again, or edit the shapes here directly.")

    def add(obj_name, label, shape, group=None):
        o = doc.addObject("Part::Feature", obj_name)
        o.Label = label
        o.Shape = shape
        if group is not None:
            group.addObject(o)
        return o

    # The two print parts sit beside the assembly (not inside it), in the orientation they are printed in.
    gp = doc.addObject("App::DocumentObjectGroup", "PrintLayout")
    gp.Label = "Print parts (as printed)"
    add("PrintBottom", "Sem Bottom (as printed)", body, gp).Placement = Placement(Vector(0, -45, 0), Rotation())
    add("PrintTop", "Sem Top (as printed)", lid, gp).Placement = Placement(Vector(0, -80, 0), Rotation())
    add("PrintClamp", "Sem Clamp (as printed)", clamp_print, gp).Placement = Placement(Vector(0, -105, 0), Rotation())
    g = doc.addObject("App::DocumentObjectGroup", "Assembly")
    g.Label = "Assembly preview (not printed)"
    add("AsmBox", "Box", body, g)
    add("AsmLid", "Lid (visors out, on the box)", lid_placed, g)
    add("RefBoard", "ESP32-C3 SuperMini (reference)", board, g)
    add("RefStrip", "WS2812 strip, 3 LEDs (reference)", strip, g)
    add("RefBuzzer", "Passive buzzer 12 mm (reference)", buzzer, g)
    add("AsmClamp", "Board hold-down post (screwed to the lid)", clamp_placed, g)
    doc.recompute()
    fcstd = os.path.join(OUT, name + ".FCStd")
    if os.path.exists(fcstd):
        os.remove(fcstd)                     # otherwise FreeCAD leaves a dated .FCBak copy next to it
    doc.saveAs(fcstd)

    written = [fcstd]
    if MeshPart is not None:
        for fname, shape in ((name + " - Sem Bottom.stl", body), (name + " - Sem Top.stl", lid),
                             (name + " - Sem Clamp.stl", clamp_print)):
            mesh = MeshPart.meshFromShape(Shape=shape, LinearDeflection=0.03, AngularDeflection=0.25, Relative=False)
            path = os.path.join(OUT, fname)
            mesh.write(path)
            written.append(path)
    FreeCAD.closeDocument(doc.Name)
    return written


def main():
    results = []
    for v in VARIANTS:
        configure(v)
        print("=== %s (depth %.0f + floor %.0f, USB-C on the %s)" % (v["name"], H, FLOOR, "left" if MIRROR else "right"))
        lid, body, board, strip, buzzer, lid_placed, checks, clamp_print, clamp_placed = build()
        for part, shape in (("box", body), ("lid", lid), ("clamp", clamp_print)):
            bb = shape.BoundBox
            print("%-4s valid=%s solids=%d volume=%.0f mm3  size %.2f x %.2f x %.2f  z %.2f..%.2f" % (
                part, shape.isValid(), len(shape.Solids), shape.Volume, bb.XLength, bb.YLength, bb.ZLength, bb.ZMin, bb.ZMax))
        print("overlaps (mm3, 0 = no collision):")
        for k, val in checks.items():
            print("  %-18s %.3f" % (k, val))
        for p in save(v["name"], lid, body, board, strip, buzzer, lid_placed, clamp_print, clamp_placed):
            print("wrote", p)
        results.append((v["name"], lid, body, board, strip, buzzer, lid_placed, clamp_print))
    return results


_result = main()
