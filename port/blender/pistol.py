"""The pistol, also one for each hand. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME = 'pistol'


# ---------------------------------------------------------------- the parts. fine: with what only the maps show
BORE, ROD = 5.8, 3.1


def slide(x, y, z, fine):
    ax = np.abs(x)
    s = outline('slide', [(-4, 3.86), (1.98, 3.86), (2.2, 4.1), (2.2, 6.2), (1.46, 7.22), (-4, 7.22)], .10)(ax, y)
    rear = (-12.85 + (y - 3.86) * .328 - z) * .95
    d = both(both(s, rear, .13), z - 12.25, .13)
    lower = both(both(1.9 - ax, 5.02 - y, .10), (-.9 - z) * .83 - (ax - 1.9) * .55, .10); d = without(d, lower, .05)     # slimmer towards the muzzle
    flute = both(slab(y, 4.36, 4.62), -.2 - z, .1); d = engraved(d, both(flute, z - 11.4, .1), .07, .03)
    tongue = both(both(both(ax - 1.1, 2.2 - y, .9), slab(z, 11.35, 12.25), .07), y - 4.4); d = either(d, tongue, .04)
    d = without(d, both(circle(x, y, 0, BORE, 1.08), 11.2 - z), .08); d = without(d, both(circle(x, y, 0, ROD, .64), 11.2 - z), .05)
    port = both(both(-1.36 - x, 5.28 - y, .15), slab(z, -1.15, 2.32), .10); d = without(d, port, .05)
    d = without(d, both(both(ax - 1.38, slab(y, 4.2, 6.92), .1), slab(z, -1.15, 5)), .03)
    d = without(d, both(both(ax - .68, y - 6.32, .12), z + 5.5), .06)                                 # the hammer's slot
    lean = z + .27 * (y - 5.3)
    grip = both(both(bars(lean, -10.95, .58, 8, .13), slab(y, 4.22, 6.86), .06), 1.3 - ax)
    d = engraved(d, grip, .13, .035)
    if fine:
        top = both(bars(x, -.63, .18, 8, .045), 6.9 - y); runs = np.minimum(slab(z, -8.75, -1.75), slab(z, 3.0, 9.9))
        d = engraved(d, both(top, runs), .05, .015)
        d = engraved(d, both(both(np.abs(z - 2.62) - .022, 6.4 - y), 9 - 9 * np.ones_like(y)), .03, .01)
        claw = outline('claw', [(-1.0, 5.62), (-1.0, 6.18), (-4.6, 6.18), (-4.95, 5.9), (-4.6, 5.62)], .08)(z, y)
        d = engraved(d, both(np.abs(claw) - .028, 1 - x), .09, .015); d = engraved(d, both(both(claw + .12, slab(z, -4.5, -3.1)), 1 - x), .05, .03)
        plate = outline('plate', [(-4, 4.35), (1.62, 4.35), (1.62, 6.1), (1.1, 6.78), (-4, 6.78)], .15)(ax, y)
        d = engraved(d, both(np.abs(plate) - .028, z + 11.2), .07, .015)
        d = engraved(d, both(letters('left', -z, y, 'P-45 TACTICAL', (-7.35, 5.78), .92), x), .045, .012)
        d = engraved(d, both(letters('cal', -z, y, '.45 AUTO', (-1.55, 5.78), .62), x), .045, .012)
    return d


STRAP = [(-2.9, 3), (-3.35, .4), (-3.9, -1.9), (-4.25, -2.3), (-5.93, -8.1), (-5.85, -9.0), (-5.8, -14), (-15, -14), (-13.95, -10.3), (-13.45, -7.6), (-12.7, -5.3), (-10.8, -.8, .7), (-11.1, .4), (-11, 3)]
GUARD, HOLE = [(5.3, 2.4), (5.2, 1.6), (4.42, -1.9), (4.1, -2.2), (-1, -2.2), (-2.5, -1.9), (-4.4, -2.0), (-4.4, 2.4)], [(4.1, 1.78), (4.6, 1.1), (3.6, -1.6), (3.3, -1.78), (.8, -1.72), (-.8, -1.98), (-2.05, -1.7), (-3.42, .4), (-3.0, 1.4), (-2.6, 1.78)]
PANEL = [(-4.75, .95), (-6.9, 1.15, .8), (-8.6, .6, 1.5), (-9.75, -.7), (-12.42, -8.45), (-7.15, -8.45)]


def frame(x, y, z, fine):
    ax = np.abs(x)
    upper = outline('upper', [(12.2, 3.8), (12.2, 2.2), (11.75, 1.76), (-2.5, 1.76), (-4.5, 1.1), (-9.8, .3), (-11.2, .1), (-13.35, 1.18), (-13.52, 1.7), (-13.42, 2.3), (-12.9, 3.8)], .12)(z, y)
    body = both(both(upper, both(ax - 1.95, 1.6 - y - np.maximum(0, -2 - z) * .4, .45), .05), ax - 1.95, .10)
    strap = both(outline('strap', STRAP, .35)(z, y), ax - 1.64, .85)
    heel = outline('heel', [(0, 6), (0, -9.62), (-12.5, -9.62), (-12.78, -10.6), (-17, -10.6), (-17, 6)], .10)(z, y); d = either(body, both(strap, heel, .07), .35)
    guard = without(both(flat(GUARD, .22)(z, y), ax - .66, .13), flat(HOLE, .3)(z, y), .1); d = without(d, both(flat(HOLE, .3)(z, y), -3.2 - z), .1)
    d = both(d, flat([(-4, 1.7), (.7, 1.7), (1.62, 2.22), (1.93, 3.1), (1.95, 9), (-4, 9)], .12)(ax, y) - 40 * np.clip((-.8 - z) / 1.5, 0, 1), .05)                     # narrower below, in front
    d = either(d, guard, .22)
    d = without(d, both(both(both(ax - 1.17, 2.12 - y, .9), 11.25 - z), y - 9), .04)
    d = without(d, both(both(ax - .64, 2.3 - y, .1), z + 9.5), .06)
    d = without(d, both(both(ax - 1.2, np.abs(z - .33 * (y + 9) + 9.45) - 2.62, .3), y + 4), .06)                                 # the magazine's well
    d = without(d, both(both(ax - .56, slab(z, -1.6, 1.3), .1), y - 3), .05)
    panel = outline('panel', PANEL, .35)(z, y); d = engraved(d, both(panel, 1 - ax), .055, .03)
    scoop = circle(z, y, -9.5, -10.1, 1.55); d = engraved(d, both(scoop, .9 - ax), .22, .15)
    if fine:
        side = lambda s: np.where(s > 0, x, -x)
        seat = outline('seat', [(1.5, 3.62), (1.5, 2.15), (-1, 2.02), (-5.85, 2.42), (-5.85, 3.62)], .25)(z, y); d = engraved(d, both(np.abs(seat) - .03, 1 - ax), .05, .02)
        for u, v, r, s in ((.5, 2.9, .4, 1), (-9.05, 2.75, .24, 0), (-3.9, 2.95, .17, 1), (-11.35, 3.1, .52, 1)):
            w = 1 - (side(1) if s else ax); d = engraved(d, both(np.abs(circle(z, y, u, v, r)) - .03, w), .07, .02)
            if s: d = engraved(d, both(both(np.abs(y - v) - .045, np.abs(z - u) - r * .72), w), .07, .02)
        d = engraved(d, both(letters('number', z, y, 'FR 051018', (5.0, 2.22), .42), 1 - x), .03, .01)
        d = d - knurls(x, y, z)
    return d


def knurls(x, y, z):
    """the raised pattern of the grip: checkering on the straps, fine grain on the panels"""
    ax = np.abs(x); back = z < -.33 * (-y) - 8.0
    along = y * 1.055; p = .30
    a = np.abs(((x + along) / p) % 1 - .5) * 2; b = np.abs(((x - along) / p) % 1 - .5) * 2
    tip = np.minimum(1 - a, 1 - b); front = both(ax - 1.02, slab(y, -7.7, -2.6)); rear = both(ax - 1.02, slab(y, -8.5, -1.1))
    strap = np.where(back, rear, front); on = np.clip(-strap / .06, 0, 1) * (np.abs(outline('strap', STRAP, .35)(z, y)) < .45)
    panel = outline('panel', PANEL, .35)(z, y); on2 = np.clip((-panel - .13) / .06, 0, 1) * (ax > 1.2)
    q = .20; row = np.round(y / (q * .866)); u = (z / q + .5 * (row % 2)); dot = np.hypot((u - np.round(u)) * q, y - row * q * .866)
    return on * (tip * .085 - .035) + on2 * .034 * np.sqrt(np.clip(1 - (dot / .082) ** 2, 0, 1))


def hammer(x, y, z, fine):
    arm = either(stroke(z, y, [(-10.88, 3.09, .72), (-11.5, 4.2, .55), (-12.2, 5.0, .52), (-12.95, 5.5, .52)]), stroke(z, y, [(-12.8, 5.6, .42), (-13.45, 5.86, .24)]), .2)
    d = both(arm, np.abs(x) - .46, .07); d = engraved(d, both(circle(z, y, -12.52, 5.12, .23), .2 - np.abs(x)), .1, .04)
    if fine:
        s = (z + 13) * .35 + (y - 5.8) * .94
        d = engraved(d, both(both(bars((z + 13.6) * .94 - (y - 5.8) * .35, 0, .16, 7, .035), .12 - s), np.abs(x) - .36), .05, .015)
    return d


def trigger(x, y, z, fine):
    d = both(stroke(z, y, [(.1, 2.6, .5), (-.35, 1.9, .42), (-.78, .9, .27), (-.82, .1, .23), (-.45, -.8, .2), (.15, -1.25, .17), (.72, -1.46, .13)]), np.abs(x) - .47, .11)
    if fine: d = engraved(d, both(bars(x, -.27, .18, 4, .035), slab(y, -1.05, 1.3)), .04, .015)
    return d


def magazine(x, y, z, fine):
    ax = np.abs(x)
    d = both(outline('base', [(-5.85, -9.68), (-12.42, -9.68), (-12.72, -10.66), (-12.9, -11.1), (-4.45, -11.7), (-4.55, -11.32), (-5.1, -11.15)], .12)(z, y), ax - 1.6, .22)
    lean = z - .33 * (y + 9) + 9.45
    body = both(both(ax - 1.08, np.abs(lean) - 2.5, .3), slab(y, -9.8, .1), .06); feed = both(both(ax - .62, y + 0. - 2, .05), np.abs(lean) - 2.2)
    body = without(body, both(feed, -.65 - y), .04); d = np.minimum(d, body)
    if fine:
        d = engraved(d, both(both(np.abs(y + 10.05 + (z + 12) * -.02) - .03, y + 9.7), .5 - ax), .06, .02)
        d = engraved(d, both(both(bars(y, -7.4, 1.35, 5, 9) * 0 + np.hypot(lean + 1.5, y - (np.clip(np.round((y + 7.4) / 1.35), 0, 4) * 1.35 - 7.4)) - .16, .8 - ax), y + .5), .12, .03)
    return d


def cartridge(x, y, z):
    s = z - .33 * (y + 9) + 9.45; r = np.hypot(x, y + .28)
    return either(both(r - .56, slab(z, -8.75, -6.4), .05), both(both(r - .54, slab(z, -6.9, -5.0), .4), s - 9), .02)


def barrel(x, y, z, fine):
    ax = np.abs(x); r = np.hypot(x, y - BORE)
    tube = both(r - 1.0, slab(z, -.5, 12.42), .10)
    hood = both(outline('hood', [(-3, 4.5), (1.31, 4.5), (1.31, 6.5), (.78, 7.1), (-3, 7.1)], .08)(ax, y), slab(z, -1.12, 2.28), .05)
    d = np.minimum(tube, hood); d = without(d, both(r - .60 - np.maximum(0, z - 12.2) * .6, 9.5 - z), .03)
    if fine:
        turn = np.arctan2(x, y - BORE) + z * .5
        d = d + .03 * (np.cos(turn * 6) > .2) * (r < .7) * (z > 9.6)
        d = engraved(d, both(both(np.abs(z - 11.75) - .03, .8 - r), z - 12), .04, .015)
        d = engraved(d, both(letters('chamber', z, -x, '.45 ACP', (-.72, 0), .62), 6.95 - y), .04, .012)
    return d


def catch(x, y, z, fine):
    p = either(circle(z, y, .5, 2.92, .78), outline('catch', [(.6, 3.68), (-2.3, 3.36), (-5.5, 3.42), (-5.5, 2.86), (-2.3, 2.76), (.3, 2.2)], .12)(z, y), .1)
    d = both(p, slab(x, -2.22, -1.7), .06)
    pad = both(outline('pad', [(-2.75, 3.36), (-5.46, 3.42), (-5.46, 2.86), (-2.75, 2.82)], .10)(z, y), both(slab(x, -2.66, -1.8), -x - 2.2 - (-2.6 - z) * .6, .1), .08)
    d = either(d, pad, .05)
    if fine:
        d = engraved(d, both(both(bars(z, -5.15, .24, 9, .05), 2.25 + x), slab(y, 2.7, 3.6)), .06, .02)
        d = engraved(d, np.abs(circle(z, y, .5, 2.92, .42)) - .03, .06, .02)
        d = engraved(d, both(np.abs(z - .5) - .3, np.abs(y - 2.92) - .055), .08, .02)
    return d


def safety(x, y, z, fine):
    p = either(circle(z, y, -11.35, 3.1, .74), outline('lever', [(-11.3, 3.82), (-8.0, 3.62), (-7.65, 3.3), (-7.8, 2.8), (-11.3, 2.4)], .16)(z, y), .1)
    d = both(p, slab(x, -2.58, -1.7), .08)
    wing = both(outline('wing', [(-10.9, 3.42), (-7.95, 3.4), (-7.95, 2.98), (-10.9, 2.88)], .14)(z, y), slab(x, -3.2, -2) + np.maximum(0, -8.4 - z) * .3, .13); d = either(d, wing, .12)
    if fine:
        d = engraved(d, both(both(bars(z, -10.3, .24, 10, .05), 2.75 + x), slab(y, 2.6, 3.7)), .055, .02)
        d = engraved(d, both(np.abs(circle(z, y, -11.35, 3.1, .36)) - .03, 9 - 9 * np.ones_like(x)), .06, .02)
    return d


def sights(x, y, z, fine):
    ax = np.abs(x)
    rear = both(outline('rear', [(-10.65, 6.8), (-10.25, 7.82), (-9.4, 7.78), (-9.2, 6.8)], .06)(z, y), ax - 1.36 + np.maximum(0, y - 6.85) * .34, .07)
    rear = without(rear, both(ax - .33, 7.38 - y), .02)
    front = both(outline('front', [(10.4, 6.9), (10.68, 8.46), (11.75, 8.44), (11.92, 8.2), (12.02, 6.9)], .07)(z, y), ax - .4, .05)
    d = np.minimum(rear, front)
    if fine:
        d = engraved(d, dots(x, y, z) - .02, .035, .012)
        d = engraved(d, both(both(bars(y, 7.32, .11, 6, .02), z + 10.3), -np.minimum(circle(ax, y, .74, 7.55, .2), 9)), .02, .008)
    return d


def dots(x, y, z):
    """the white dots of the sights, seen from behind"""
    return np.minimum(both(circle(np.abs(x), y, .74, 7.55, .135), z + 10.2), both(both(circle(x, y, 0, 8.05, .17), 9 - z), z - 11.2))


def rod(x, y, z, fine):
    r = np.hypot(x, y - ROD); d = both(r - .58, slab(z, 6, 12.36), .07); d = without(d, both(r - .26, 12.2 - z), .04)
    return d


# name: function, joint, how much of the texture it gets
PARTS = [('slide', slide, 'Pistol_Top', 1.25), ('frame', frame, 'Pistol_Offset', .84), ('hammer', hammer, 'Pistol_Hammer', 1.5), ('trigger', trigger, 'Pistol_Trigger', .9),
         ('magazine', magazine, 'Pistol_Clip', .62), ('cartridge', lambda x, y, z, fine: cartridge(x, y, z), 'Pistol_Clip', .8), ('barrel', barrel, 'Pistol_Barrel', 1.0),
         ('catch', catch, 'Pistol_Lever1', 1.4), ('safety', safety, 'Pistol_Lever2', 1.4), ('sights', sights, 'Pistol_Top', 1.7), ('rod', rod, 'Pistol_Offset', .8)]
BOX = dict(slide=((-2.3, 2.1, -13), (2.3, 7.35, 12.4)), frame=((-2.1, -10.8, -14.1), (2.1, 3.95, 12.35)), hammer=((-.6, 2.2, -13.9), (.6, 6.4, -10)), trigger=((-.6, -1.75, -1.4), (.6, 3.2, 1)),
           magazine=((-1.75, -11.8, -13.1), (1.75, .3, -3)), cartridge=((-.65, -.95, -9), (.65, .4, -4.2)), barrel=((-1.45, 4.35, -1.25), (1.45, 7.25, 12.55)),
           catch=((-2.8, 2, -5.7), (-1.6, 3.8, 1.45)), safety=((-3.35, 2.2, -12.2), (-1.6, 3.95, -7.5)), sights=((-1.55, 6.7, -10.85), (1.55, 8.6, 12.2)), rod=((-.7, 2.4, 5.9), (.7, 3.8, 12.5)))


# triangles of the three levels of detail
COUNT = dict(slide=(9000, 1500, 260), frame=(10500, 1700, 330), hammer=(1300, 220, 40), trigger=(700, 120, 24), magazine=(1500, 260, 60), cartridge=(260, 60, 0), barrel=(1500, 260, 50),
             catch=(1100, 160, 30), safety=(1300, 180, 30), sights=(700, 160, 40), rod=(400, 60, 16))
WEAR, EVEN, SHEEN = .25, .85, 1.6                              # a well kept one: few scratches, one tone for each part, more of a mirror than the old one
LOOKS = dict(slide=STEEL, frame=PLASTIC, hammer=((56, 59, 66), (74, 78, 87), 174, 'ground'), trigger=((44, 46, 50), (60, 62, 67), 160, 'steel'), magazine=((33, 33, 35), (32, 32, 34), 78, 'plastic'),
             cartridge=BRASS, barrel=BRIGHT, catch=BLUED, safety=BLUED, sights=((36, 37, 40), (44, 46, 51), 146, 'steel'), rod=((92, 92, 91), (84, 84, 82), 174, 'plain'))


def marks(name, x, y, z, n):
    if name == 'slide':
        lo = lambda a, side: np.where(side, a, 9.); tint = (176, 177, 178)
        return [(lo(letters('left', -z, y, 'P-45 TACTICAL', (-7.35, 5.78), .92), (x < -1) & (y < 6.6)), tint, .95), (lo(letters('cal', -z, y, '.45 AUTO', (-1.55, 5.78), .62), (x < -1) & (y < 6.6)), tint, .95)]
    if name == 'sights': return [(dots(x, y, z), (228, 230, 226), 1.)]
    if name == 'frame':
        out = np.where((np.abs(n[:, 0]) > .7) & (np.abs(x) > 1.5), 0, 9); return [(circle(z, y, -12.5, 3.32, .115) + out, (214, 214, 210), 1.), (circle(z, y, -12.5, 2.88, .115) + out, (188, 26, 20), 1.)]
    return []


def shade(name, x, y, z): return 1 - .9 * np.clip((9.9 - z) / .5, 0, 1) * (np.hypot(x, y - BORE) < .7) if name == 'barrel' else 1.
