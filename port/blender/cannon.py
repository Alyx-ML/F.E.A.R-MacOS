"""The repeating cannon. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'cannon', 2.8
UPPER, LOWER = 5.65, -4.8                                                       # the two bores
STOCK = [(-41.7, -5, [(0, -3.4), (2.4, -3.8), (2.7, -7.2), (0, -7.6)]), (-38, -3, [(0, 2.4), (1.6, 2.1), (2.7, 1.2), (2.8, -7.4), (1.3, -7.8), (0, -8.1)]), (-37, -1, [(0, 5.2), (1.6, 4.9), (2.65, 4.2), (2.75, -7.2), (1.3, -7.6), (0, -7.9)]), (-30, -1, [(0, 5.3), (1.6, 5), (2.5, 4.4), (2.6, -6.3), (1.3, -6.7), (0, -7.1)]),
         (-20, -1, [(0, 4.7), (1.5, 4.4), (2.3, 3.7), (2.4, -5.2), (1.4, -5.7), (0, -6.1)]), (-15.8, -1, [(0, 4.2), (1.4, 3.9), (2.2, 3.1), (2.3, -5.4), (1.2, -6), (0, -6.3)]), (-11.3, -2, [(0, 2.55), (1.1, 2.3), (1.8, 1.6), (1.9, -5.8), (1, -7.2), (0, -8)]), (-8, 0, [(0, 3.2), (1.1, 2.9), (1.8, 1.9), (1.8, -1.6), (1.1, -3), (0, -3.5)]),
         (-4, 3, [(0, 6.4), (1.2, 6.1), (2.1, 5.2), (2.6, 2.7), (2.0, .4), (1, 0), (0, -.2)]), (0, 5, [(0, 9), (1.4, 8.6), (2.6, 7.6), (3.6, 5), (3.2, 1.3), (1.6, .7), (0, .55)]), (3, 5, [(0, 9.95), (1.7, 9.5), (2.9, 8.4), (4.3, 5.4), (4.1, 1.4), (2, .8), (0, .8)])]
BODY = [(2.2, 1, [(0, 9.85), (1.7, 9.4), (2.95, 8.3), (4.25, 5.4), (4.1, -.2), (3.9, -4.6), (3, -7.3), (2, -9.5), (1.8, -12.2), (1.3, -14), (0, -14.8)]), (8, 0, [(0, 10), (1.8, 9.6), (3.1, 8.5), (3.45, 7.6), (4.4, 5.3), (4.3, -.2), (4.1, -4.8), (3.3, -7.3), (2.3, -9.5), (2.2, -12.2), (1.6, -14), (0, -14.8)]),
        (14, 0, [(0, 10.2), (1.9, 9.7), (3.2, 8.6), (3.8, 6.6), (4.4, 5.3), (4.4, -2.2), (4.3, -4.8), (3.6, -7.2), (2.5, -9.5), (2.4, -12.3), (1.8, -14.2), (0, -15)]), (23.2, 0, [(0, 10.3), (1.9, 9.9), (3.5, 8.8), (4.5, 5.4), (4.6, -4.8), (4.1, -7.2), (2.8, -9.5), (2.8, -12.4), (2.1, -14.4), (0, -15.25)])]
SIDE = [(2.3, .8), (2.3, 9.9), (4, 10.2), (22.3, 10.35), (23.15, 9.7), (23.15, -10), (21, -15.2), (7.6, -14.85), (7.1, -14.0), (5.5, -9.5), (3.7, -7.2), (3.0, -4.9)]
BLOCK = [(0, 10.45), (2.6, 9.65), (4.25, 7.7), (4.62, 5.5), (4.62, -4.6), (4.2, -6.85), (2.55, -8.75), (0, -9.5), (-2.55, -8.75), (-4.2, -6.85), (-4.62, -4.6), (-4.62, 5.5), (-4.25, 7.7), (-2.6, 9.65)]
MUZZLE = [(0, 11.25), (2.95, 10.45), (4.6, 8.4), (5.12, 5.75), (5.12, -4.85), (4.55, -7.55), (2.95, -9.6), (0, -10.35), (-2.95, -9.6), (-4.55, -7.55), (-5.12, -4.85), (-5.12, 5.75), (-4.6, 8.4), (-2.95, 10.45)]


def stock(x, y, z, fine):
    ax = np.abs(x); d = both(loft(x, y, z, STOCK), flat([(-41.65, -7.5), (-39.0, -1.6), (-37.3, 5.25), (-27.1, 5.35), (-15.8, 4.25), (-11.3, 2.5), (-9.0, 2.6), (-5.8, 4.7), (-2.3, 7.9), (2.7, 10.05), (2.7, .8), (-1.5, .8), (-4.2, -.3), (-7.0, -2.0), (-11.4, -8.05), (-15.8, -6.35), (-20.9, -6.05), (-40.6, -8.35)], .3)(z, y), .2)
    if fine:
        w = .8 - ax; panel = flat([(-14.8, .4), (-16.5, 1.3), (-30, 2.3), (-33.9, 2.6), (-35.4, -3.9), (-33, -4.2), (-17, -3.0), (-15.1, -2.7)], .6)(z, y); ring = np.hypot(z + 33.0, y - 1.2)
        d = engraved(d, both(without(panel, ring - 1.5), w), .14, .06); d = grain(d, both(without(panel + .35, ring - 1.8), w), z, y, .44, .05); d = seam(d, ring - 1.15, w, .06, .12); d = screw(d, z, y, w, -33.0, 1.2, .62, 0)
        d = seam(d, line(z, y, [(-35.9, 6), (-38.0, -2.2), (-39.9, -9)], 0), 0 * z - 1, .07, .13); d = engraved(d, both(both(bars(y + z * 0, -7.4, .8, 16, .15), z + 37.4 + (y + 1.6) * -.27), ax - 1.9), .12, .05); d = screw(d, z, y, w, -1.4, 5.0, .42); d = screw(d, z, y, w, -12.6, -2.2, .4)
        d = seam(d, line(z, y, [(-6.4, -2.2), (-3.4, 1.2), (-3.0, 6.0), (-4.0, 7.2)], 0), w, .05, .1); d = engraved(d, both(both(bars(z, -20.5, .9, 4, .16), slab(y, 2.4, 4.6), .1), w), .08, .06)
    return d


def body(x, y, z, fine):
    ax = np.abs(x); d = both(loft(x, y, z, BODY), flat(SIDE, .3)(z, y), .25); box_ = box(x, y, z, (-10.15, -8.6, 6.0), (-3, -.15, 21.65), .3); box_ = without(box_, box(x, y, z, (-12, -7.95, 7.1), (-9.2, -.95, 20.6), .1), .1); d = either(d, box_, .12)
    if fine:
        L, R = x + 2, 2 - x; d = engraved(d, both(strip(z, y, 7.1, 7.4, 18.6, .22), L), .2, .06); d = engraved(d, both(slots(z, y, 2.9, .55, 5, .11, 6.3, 8.1), L), .16, .04); d = engraved(d, both(strip(z, y, 8.3, 7.4, 18.6, .12), L), .1, .04)
        d = seam(d, line(z, y, [(21.6, 5.6), (12.6, 5.6), (11.2, 4.2), (6.2, 4.2), (4.6, 1.6)], 0), L, .06, .11); d = seam(d, line(z, y, [(5.4, -9.0), (12, -9.6), (13, -11.2), (22.6, -11.2)], 0), 1.5 - ax, .06, .11); d = seam(d, flat([(7.2, -8.0), (7.2, -.8), (20.5, -.8), (20.5, -8.0)], .2)(z, y), x + 9.9, .05, .1)
        d = raised(d, both(box(z, y, x, (8.2, -5.6, 0), (19.0, 1.6, 9), .3), R), .10, .05); d = engraved(d, both(box(z, y, x, (9.6, -1.3, 0), (11.6, .3, 9), .15), R), .16, .05)
        d = engraved(d, both(strip(z, y, 7.4, 6.4, 12.4, .3), R), .16, .06); d = engraved(d, both(slots(z, y, 13.6, .55, 14, .10, 6.9, 7.9), R), .12, .04); d = raised(d, both(flat([(4.6, 2.6), (8.0, 2.6), (6.4, 5.4), (4.6, 5.4)], .2)(z, y), 2 - ax), .1, .05)
        d = seam(d, flat([(9.4, -7.4), (14.6, -7.4), (14.6, -9.0), (18.4, -9.0), (18.4, -13.0), (9.4, -13.0)], .3)(z, y), 1.2 - ax, .06, .11); d = seam(d, z - 22.0, 0 * z - 1, .06, .11)
        for u, v in ((21.2, 8.0), (21.2, -8.4), (3.6, 4.4), (20.2, -12.6), (8.4, -11.6)): d = screw(d, z, y, 1.5 - ax, u, v, .42)
        d = engraved(d, both(both(slab(z, 1.0, 11.6), ax - 1.7, .4), 8 - y), .1, .05)
    return d


def axle(x, y, z, fine): r = np.hypot(x, y - .45); d = both(r - 2.5, np.minimum(slab(z, 22.6, 24.4), slab(z, 38.6, 40.8)), .05); return d


def loader(x, y, z, fine):
    ax = np.abs(x); d = both(flat(BLOCK, 1.3)(x, y), slab(z, 23.7, 39.5), .75); gap = slab(z, 26.5, 34.85)
    d = without(d, both(both(np.hypot(x, y - 5.6) - 3.45, 0 * x - 9), gap), .1); d = without(d, both(both(ax - 3.4, 5.6 - y), gap), .1); d = without(d, both(6.85 - y, gap), .12)
    d = without(d, both(both(np.hypot(x, y + 4.75) - 3.45, 0 * x - 9), gap), .1); d = without(d, both(both(ax - 3.4, y + 4.75), gap), .1); d = without(d, both(y + 5.95, gap), .12)
    for c in (UPPER, LOWER): d = without(d, np.hypot(x, y - c) - 2.75, .08)
    if fine:
        w = 2 - ax; d = engraved(d, both(slots(z, y, 27.4, 1.83, 5, .3, -1.75, 2.65), w), .5, .07); d = seam(d, flat([(26.0, 4.9), (35.6, 4.9), (35.6, -4.0), (26.0, -4.0)], .5)(z, y), w, .06, .11); d = seam(d, z - 37.4, 0 * z - 1, .06, .1); d = seam(d, z - 25.0, 0 * z - 1, .06, .1)
        for u in (25.75, 38.45): d = screw(screw(d, z, y, w, u, 7.2, .4), z, y, w, u, -6.3, .4)
    return d


def shell(a, b):
    def f(x, y, z, fine):
        r = np.hypot(x, y - LOWER); d = turned(r, z, [(a, 2.35), (.35, 2.62), (1.3, 2.62), (1.45, 2.4), (1.75, 2.4), (1.9, 2.58), (b - 2.6, 2.55), (b - .9, 2.2), (b, 1.3)])
        return engraved(engraved(d, both(np.abs(r - 1.1) - .07, z - a - .5), .1, .04), both(bars(z, b - 4.6, .5, 3, .08), 2 - r), .07, .03) if fine else d
    return f


def turner(x, y, z, fine):
    ax = np.abs(x); d = both(flat(BLOCK, 1.3)(x, y), slab(z, 40.0, 51.25), .75); lug = both(circle(ax, y, 6.05, .42, 1.95), flat([(51, 0), (51, 7.0), (49.85, 8.05), (46.7, 7.95), (44.8, 7.4), (43.3, 4.4), (42, 0)], .25)(z, ax), .25); d = either(d, lug, .35)
    for c in (UPPER, LOWER): d = without(d, both(np.hypot(x, y - c) - 2.75, 42 - z), .05)
    if fine:
        w = 2 - ax
        for h in (7.1, -6.35): d = engraved(d, both(strip(z, y, h, 42.6, 48.8, .2), w), .28, .06)
        d = seam(d, z - 50.0, 0 * z - 1, .06, .1); d = seam(d, z - 41.4, 0 * z - 1, .06, .1); d = engraved(d, both(both(np.abs(y - 4.3) - .06, slab(z, 41.4, 50)), w), .07, .03); d = engraved(d, both(both(np.abs(y + 3.4) - .06, slab(z, 41.4, 50)), w), .07, .03)
        d = screw(d, z, y, 7 - ax, 48.3, .42, .5)
    return d


def pipes(x, y, z, fine):
    r = np.minimum(np.hypot(x, y - UPPER), np.hypot(x, y - LOWER)); d = without(both(r - 3.52, slab(z, 47.3, 66), .1), r - 2.6, .05)
    return seam(seam(d, z - 52.4, 3 - r, .06, .1), z - 58.1, 3 - r, .06, .1) if fine else d


def rods(x, y, z, fine): r = np.hypot(np.abs(x) - 6.45, y - .43); return both(r - 1.15, slab(z, 49.5, 65.4), .08)


def caps(x, y, z, fine):
    ax = np.abs(x); r = np.hypot(ax - 6.1, y - .43); d = both(both((r - np.interp(z, [64.8, 66.8, 68.35], [1.95, 1.9, .1]).astype('f4')) * .75, slab(z, 64.95, 68.4), .15), 4.95 - ax); return d


def slam(x, y, z, fine):
    ax = np.abs(x); d = both(flat(MUZZLE, 1.4)(x, y), slab(z, 59.2, 75.2), .95); lug = both(circle(ax, y, 6.25, .43, 1.98), slab(z, 60.7, 64.7), .2); d = either(d, lug, .3)
    for c in (UPPER, LOWER): r = np.hypot(x, y - c); d = without(d, r - 2.35 - np.maximum(0, z - 74.6) * .7, .08); d = without(d, both(r - 3.6, z - 64), .05)
    if fine:
        w = 2 - ax
        for u in (65.9, 63.2):
            d = engraved(d, both(both(np.abs(z - u) - .27, 6.2 - y, .1), 0 * z - 1), .3, .06); d = engraved(d, both(both(np.abs(z - u) - .27, y + 5.3, .1), 0 * z - 1), .3, .06)
        for u, v in ((72.8, 3.7), (72.8, .45), (72.8, -2.85), (70.0, 2.1), (70.0, -1.2)): d = engraved(d, both(circle(z, y, u, v, .66), w), .45, .08)
        d = seam(d, z - 74.0, 0 * z - 1, .06, .1); d = seam(d, z - 60.3, 0 * z - 1, .06, .1); d = seam(d, circle(x, y, 0, .45, 1.0), 74 - z, .06, .1); d = screw(d, x, y, 74 - z, 0, .45, .6, 0)
        for s in (-1, 1): d = screw(screw(d, x, y, 74 - z, s * 3.4, .45, .4), x, y, 74 - z, s * 3.4, 8.2, .36)
        d = seam(d, line(z, y, [(74, 5.6), (68.6, 5.6), (67.4, 4.4), (67.4, -3.4), (68.6, -4.6), (74, -4.6)], 0), w, .06, .11)
    return d


def fins(x, y, z, fine):
    ax = np.abs(x); up = flat([(71.4, 10.4), (71.5, 11.3), (72.6, 12.4), (73.95, 12.4), (73.95, 10.4)], .1)(z, y); down = flat([(71.4, -9.4), (71.5, -10.4), (72.6, -11.5), (73.95, -11.5), (73.95, -9.4)], .1)(z, y); return both(np.minimum(up, down), ax - .62 + np.maximum(0, np.abs(y - .4) - 10.9) * .4, .08)


def tube_grip(x, y, z, fine):
    ax = np.abs(x); f = flat([(0, -9.7), (1.6, -9.9), (2.1, -11.2), (1.75, -13.9), (1.4, -14.6), (0, -15.3), (-1.4, -14.6), (-1.75, -13.9), (-2.1, -11.2), (-1.6, -9.9)], .5)(x, y); d = both(f, slab(z, 21.0, 45), .1)
    return engraved(d, both(both(bars(z, 25.2, 1.35, 14, .2), f + 1), 0 * z - 1), .16, .08) if fine else d


def knob(x, y, z, fine):
    s = [(44.0, -12.6, [(0, -10.2), (2, -10.4), (2.7, -11.2), (2.6, -13.6), (1.6, -14.5), (0, -14.6)]), (46.4, -12.6, [(0, -10), (2.1, -10.1), (2.9, -11), (2.7, -13.8), (1.7, -14.6), (0, -14.7)]), (48.6, -12.6, [(0, -9.9), (2.3, -10.0), (3.4, -10.9), (3.15, -14.6), (2, -15.75), (0, -15.8)]), (50.9, -12.6, [(0, -9.9), (2.3, -10.0), (3.35, -11), (3.1, -14.5), (2, -15.7), (0, -15.8)]), (52.3, -12.7, [(0, -10.3), (1.7, -10.4), (2.4, -11.2), (2.2, -14.3), (1.5, -15.3), (0, -15.4)]), (52.85, -12.8, [(0, -11.2), (1.1, -11.3), (1.4, -12), (1.3, -13.7), (.9, -14.2), (0, -14.4)])]
    d = both(loft(x, y, z, s), slab(z, 44.0, 52.8), .15); return seam(seam(d, z - 47.6, 0 * z - 1, .06, .1), circle(x, y, 0, -12.8, .9), 52 - z, .06, .1) if fine else d


def guard(x, y, z, fine):
    o = flat([(-3.6, .1), (-4.1, 1.3), (2.35, 1.3), (1.95, -.7), (1.1, -1.85), (-1.0, -2.25), (-2.25, -1.35), (-2.95, -.3)], .3)(z, y); i = flat([(-2.75, 1.6), (-2.1, -.8), (-.85, -1.6), (.8, -1.3), (1.45, -.4), (1.75, 1.6)], .25)(z, y); return both(without(o, i), np.abs(x) - .4, .1)


def trigger(x, y, z, fine): return both(stroke(z, y, [(-.7, 1.6, .5), (-.85, .7, .36), (-1.0, .1, .26), (-.75, -.6, .18), (-.52, -1.05, .1)]), np.abs(x) - .26, .07)


def hammer(x, y, z, fine): r = np.hypot(z - 19.5, y - 7.05); d = either(both(r - .67, slab(x, -7.2, -4.7), .16), both(r - .4, slab(x, -5, -3.4)), .05); return engraved(d, both(bars(x, -6.9, .36, 6, .08), .4 - r), .07, .03) if fine else d


def clip(x, y, z, fine):
    d = box(x, y, z, (-35.1, -7.92, 7.2), (-2.6, -.98, 20.5), .35)
    if fine:
        side_ = np.minimum(np.abs(y + .98), np.abs(y + 7.92)) - .5; d = engraved(d, both(both(slab(x, -32.6, -11.6), slab(z, 8.7, 19.0), .5), side_), .14, .07); d = raised(d, both(both(bars(x, -29.8, 3.8, 5, .45), slab(z, 9.6, 18.1), .2), side_ - .2), .12, .06)
        ends = np.minimum(np.abs(z - 7.2), np.abs(z - 20.5)) - .5; d = engraved(d, both(both(slab(x, -33, -11.6), np.minimum(np.abs(y + 2.6), np.abs(y + 6.3)) - .22, .1), ends), .14, .06); d = seam(d, x + 33.9, 0 * z - 1, .06, .11)
    return d


def sight(x, y, z, fine):
    """the counter; its screen is the game's own"""
    ax = np.abs(x); back = .585 * y - .811 * z; d = both(flat([(14.7, 10.9), (14.35, 12.35), (15.7, 14.25), (17.6, 14.55), (19.8, 14.65), (20.15, 14.2), (20.75, 12.2), (20.1, 10.9)], .15)(z, y), flat([(0, 14.7), (1.75, 14.65), (2.1, 14.2), (2.35, 12.5), (2.15, 10.8), (0, 10.8), (-2.15, 10.8), (-2.35, 12.5), (-2.1, 14.2), (-1.75, 14.65)], .15)(x, y), .12)
    d = without(d, both(both(ax - 1.5, np.abs(.811 * (y - 13.2) + .585 * (z - 15.28)) - .93, .1), -(back + 4.98)), .06); d = either(d, both(circle(z, y, 16.6, 13.05, .82), slab(x, -2.82, -2), .1), .04); d = either(d, both(circle(x, z, 0, 17.9, .62), slab(y, 14, 15.1), .1), .04); d = either(d, box(x, y, z, (-2.5, 11.3, 14.8), (-2, 11.9, 15.5), .06), .04)
    if fine:
        w = 1 - ax; d = seam(d, z - 18.6, 0 * z - 1, .05, .09); d = seam(d, y - 11.75, 0 * z - 1, .05, .09); d = engraved(d, both(both(ax - 1.2, slab(y, 12.0, 13.7), .2), 20 - z), .14, .05); d = screw(d, z, y, w, 19.6, 13.2, .3); d = screw(d, z, y, x + 2, 16.6, 13.05, .5, 0); d = engraved(d, both(strip(z, y, 13.4, 16.6, 18.0, .14), 1 - x), .1, .04)
    return d


def base(x, y, z, fine): d = both(flat([(13.3, 9.4), (13.35, 10.4), (13.7, 10.65), (14.3, 10.65), (14.5, 11.05), (21.0, 11.05), (21.35, 10.4), (21.3, 9.4)], .08)(z, y), np.abs(x) - 1.32, .1); return engraved(d, both(bars(z, 14.2, 1.1, 7, .22), 1 - np.abs(x)), .16, .05) if fine else d


HAND = 'Cannon_Offset'
PARTS = [('stock', stock, HAND, .7), ('body', body, HAND, .9), ('axle', axle, HAND, .4), ('loader', loader, 'Cannon_Loader', .9), ('shell1', shell(23.5, 37.6), 'Cannon_Shell1', .7), ('shell2', shell(8.1, 22.2), 'Cannon_Shell2', .5), ('turner', turner, 'Cannon_Barrel_Turn', .85), ('pipes', pipes, 'Cannon_Barrel_Turn', .55), ('rods', rods, 'Cannon_Barrel_Turn', .55),
         ('caps', caps, 'Cannon_Barrel_Turn', .7), ('slam', slam, 'Cannon_Barrel_Slam', .85), ('fins', fins, 'Cannon_Barrel_Slam', .7), ('grip', tube_grip, HAND, .6), ('knob', knob, HAND, .65), ('guard', guard, HAND, .7), ('trigger', trigger, HAND, .7), ('hammer', hammer, 'Cannon_Hammer', .9), ('clip', clip, 'Cannon_Clip', .55), ('sight', sight, HAND, 1.5), ('base', base, HAND, 1.)]
BOX = dict(stock=((-4.6, -8.7, -42), (4.6, 10.4, 3)), body=((-10.5, -15.6, 2), (5, 10.7, 23.5)), axle=((-2.8, -2.4, 22.3), (2.8, 3.3, 41.1)), loader=((-5, -9.9, 23.4), (5, 10.8, 39.9)), shell1=((-2.9, -7.7, 23.2), (2.9, -1.9, 37.9)), shell2=((-2.9, -7.7, 7.8), (2.9, -1.9, 22.5)), turner=((-8.4, -9.9, 39.7), (8.4, 10.8, 51.6)), pipes=((-3.9, -8.7, 47), (3.9, 9.5, 66.3)),
           rods=((-7.9, -1, 49.2), (7.9, 1.9, 65.7)), caps=((-8.4, -1.9, 64.6), (8.4, 2.8, 68.8)), slam=((-8.6, -10.7, 58.9), (8.6, 11.6, 75.5)), fins=((-.9, -11.8, 71.1), (.9, 12.7, 74.3)), grip=((-2.4, -15.6, 20.7), (2.4, -9.4, 45.3)), knob=((-3.7, -16.1, 43.7), (3.7, -9.6, 53.1)), guard=((-.7, -2.6, -4.4), (.7, 1.7, 2.7)), trigger=((-.5, -1.4, -1.6), (.5, 2.3, 0)),
           hammer=((-7.5, 6.1, 18.5), (-3.2, 8, 20.5)), clip=((-35.5, -8.3, 6.9), (-2.3, -.6, 20.9)), sight=((-3.1, 10.5, 14), (2.7, 15.4, 21.1)), base=((-1.6, 9.1, 13), (1.6, 11.3, 21.7)))
COUNT = dict(stock=(2200, 420, 120), body=(3000, 560, 150), axle=(160, 40, 0), loader=(2600, 460, 120), shell1=(700, 120, 30), shell2=(420, 80, 0), turner=(1700, 340, 100), pipes=(1100, 220, 60), rods=(400, 80, 30), caps=(420, 80, 24), slam=(2900, 480, 140), fins=(160, 40, 12), grip=(500, 100, 30), knob=(800, 150, 40), guard=(500, 90, 20), trigger=(200, 40, 0), hammer=(260, 50, 12), clip=(500, 90, 24), sight=(1500, 240, 50), base=(160, 40, 12))
GRAY, OLIVE = ((68, 69, 70), (64, 66, 68), 146, 'ground'), ((80, 79, 67), (58, 58, 50), 112, 'paint')
LOOKS = dict(stock=((40, 40, 42), (38, 38, 41), 84, 'plastic'), body=GRAY, axle=((26, 27, 29), (36, 37, 40), 130, 'plain'), loader=((70, 71, 71), (66, 68, 69), 148, 'ground'), shell1=((104, 78, 46), (96, 78, 48), 160, 'plain'), shell2=((104, 78, 46), (96, 78, 48), 160, 'plain'), turner=OLIVE, pipes=((112, 113, 114), (98, 100, 103), 166, 'ground'), rods=((104, 105, 107), (100, 102, 106), 178, 'bright'),
             caps=((62, 62, 60), (62, 63, 63), 150, 'steel'), slam=OLIVE, fins=((56, 56, 54), (58, 59, 59), 146, 'steel'), grip=RUBBER, knob=((72, 72, 64), (54, 54, 48), 108, 'paint'), guard=BLACK, trigger=BLACK, hammer=BRIGHT, clip=((52, 53, 52), (52, 54, 55), 134, 'steel'), sight=((46, 47, 48), (50, 52, 54), 138, 'steel'), base=BLACK)


def marks(name, x, y, z, n):
    if name != 'slam': return []
    ax = np.abs(x); white = (176, 176, 164); right = x > 0; h = y - .45; v = np.where(h > 0, y, .9 - y); u = np.where(right == (h > 0), z - 69.3, -z + 73.7)            # upside down below
    d = np.minimum.reduce([both(line(u, v, [(o, 10.05), (o, 8.35)], .17), 1 - ax) for o in (.35, 1.75)] + [both(np.minimum(line(u, v, [(2.75, 10.05), (2.75, 8.95), (4.1, 8.95)], .17), line(u, v, [(3.75, 10.05), (3.75, 8.35)], .17)), 1 - ax)] + [both(line(u, v, [(o - .4, 9.65), (o, 10.0)], .15), 1 - ax) for o in (.35, 1.75)])
    e = np.minimum(np.abs(z - 65.9), np.abs(z - 63.2)); tri = np.minimum(both(both(y - 6.05, (e * .85 - (y - 4.7) * .5) - .03), 4.7 - y), both(both(-5.15 - y, (e * .85 + (y + 3.8) * .5) - .03), y + 3.8)); return [(d, white, .8), (both(tri, 1 - ax), white, .8)]


def shade(name, x, y, z):
    if name in ('slam', 'pipes'): r = np.minimum(np.hypot(x, y - UPPER), np.hypot(x, y - LOWER)); return 1 - .92 * (r < 2.68) * np.clip((75 - z) / 1.2, 0, 1)
    if name == 'loader': return 1 - .5 * ((np.minimum(np.hypot(x, y - UPPER), np.hypot(x, y - LOWER)) < 2.8) & ((z < 26.4) | (z > 34.9)))
    return 1.
