"""The assault rifle. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'assaultrifle', 2.2
MID, BORE = -.14, 7.3                                                       # the gun's middle in x, the height of its barrel
HOLE = [(-7.2, -1.2), (-6.7, .5), (-7.9, 2.2), (-10, 2.6), (-12, 2.0), (-12.9, -.2), (-11.4, -2.2), (-8.9, -2.4)]


def rivet(d, z, y, w, u, v, r): return screw(d, z, y, w, u, v, r)
def capsule(z, y, a, b, h, half): return np.hypot(np.maximum(slab(z, a + half, b - half), 0), y - h) - half


def receiver(x, y, z, fine):
    ax = np.abs(x - MID)
    side = flat([(-10.5, 7.25), (-5.4, 10.6), (-4.4, 10.98), (5.15, 10.98), (5.15, 8.8), (17.9, 8.8), (17.9, 2.4), (17.3, 1.3), (5, 1.1), (4.5, .9), (-3.75, .9), (-9.6, 5.5), (-10.7, 6.5)], .12)(z, y)
    half = np.interp(y, [.9, 2.5, 4.5, 8.5, 10.4, 11], [1.65, 1.68, 1.7, 1.6, 1.42, 1.38]).astype('f4'); swell = (np.clip((z - 4.5) / 11, 0, 1) * np.interp(y, [1.6, 3.7, 5.9, 9.4], [0, .95, .85, 0])).astype('f4')
    d = both(side, both(-(x - MID) - half, x - MID - half - swell, .1), .14)
    tube = both(circle(x, y, -.88, 6.42, 1.72), slab(z, -2.9, 17), .18); d = either(d, tube, .12)
    d = either(d, both(circle(x, y, -.88, 6.42, 1.86), slab(z, -2.95, -1.3), .12), .05)
    d = either(d, both(both(slab(y, 8.1, 9.52), (-x - 2.86 + .94 * np.abs(z - .2)) * .73, .06), both(-x - 2.7, x + 1), .06), .05)          # a wedge at the left
    d = without(d, both(both(x - .75, 7.0 - y, .1), 5.15 - z), .06)                                    # the bolt lies open
    if fine:
        down = -.835 * (z + 5.35) - .55 * (y - 10.62); on = both(ax - .86, slab(down, .75, 6.6)); d = engraved(d, on, .13, .06)
        d = raised(d, both(both(ax - .62, np.minimum(slab(down, 1.05, 2.05), slab(down, 2.45, 6.6)), .06), on), .1, .05)
        l, r = x + 1.1, 1 - x
        for w in (l, r): d = rivet(d, z, y, w, -7.4, 6.2, .8); d = engraved(d, both(np.abs(circle(z, y, -7.4, 6.2, 1.15)) - .05, w), .1, .03); d = seam(d, flat([(-3.3, 1.2), (4.7, 1.2), (4.7, 3.9), (.6, 4.3), (-6.5, 4.3)], .3)(z, y), w, .05, .09)
        d = engraved(d, both(capsule(z, y, -6.8, -3.3, 7.65, .55), l), .16, .06); d = raised(d, both(capsule(z, y, -6.4, -3.7, 7.65, .28), l), .02, .02)
        d = rivet(d, z, y, l, -4.6, 3.35, .32); d = raised(d, both(capsule(z, y, 1.6, 4.4, 2.1, .5), 1 - ax), .12, .04); d = rivet(d, z, y, 1 - ax, 2.2, 2.1, .3)
        d = seam(d, y - 8.4, both(slab(z, -5, 5), 1 - ax), .04, .08); d = seam(d, z - 4.9, both(1 - ax, 8.6 - y), .05, .09)
        d = raised(d, both(flat([(5.0, 8.55), (5.0, 10.2), (-1.9, 10.2), (-1.9, 8.55)], .15)(z, y), l), .06, .04); d = engraved(d, both(both(np.abs(side + .42) - .05, z + 3.6), w * 0 + both(1 - ax, 7.6 - y - 9 * (z < -4.4))), .07, .04)
        d = engraved(d, both(both(bars(z, 6.6, .95, 8, .16), slab(y, 7.75, 8.45), .08), 1 - x), .1, .04)
    return d


def selector(x, y, z, fine):
    p = stroke(z, y, [(-.55, 3.0, .5), (-1.2, 2.75, .34), (-2.2, 2.2, .2)]); d = both(p, slab(x, -2.05, -1.5), .09)
    return screw(d, z, y, x + 1.6, -.55, 3.0, .28, 0) if fine else d


def carrier(x, y, z, fine):
    d = either(both(circle(x, y, -.36, 7.9, .9), slab(z, 5.4, 12.8), .05), box(x, y, z, (-1.8, 7.0, 12.1), (1.08, 8.66, 21.85), .14), .06); d = either(d, box(x, y, z, (-2.28, 7.35, 12.2), (0, 8.62, 15.2), .16), .08)
    if fine: d = seam(d, z - 16.4, 0 * z - 1, .05, .09); d = engraved(d, both(bars(z, 12.8, .45, 5, .08), both(x + 1.9, slab(y, 7.55, 8.42))), .1, .03)
    return d


def bolt(x, y, z, fine):
    d = box(x, y, z, (-1.32, 8.58, 5.0), (1.12, 10.16, 20.9), .34); knob = both(circle(z, y, 16.42, 9.25, .5), slab(x, -3.38, -1.1), .16); neck = both(circle(z, y, 16.42, 9.25, .3), slab(x, -3, 0)); d = either(d, np.minimum(both(knob, x + 2.0, .1), neck), .08)
    if fine: d = engraved(d, both(both(bars(z, 6.2, .9, 9, .14), 1.0 - np.abs(x - MID)), slab(y, 8.9, 9.8)), .1, .04); d = engraved(d, both(bars(x, -3.1, .22, 5, .05), x + 2.1), .05, .02); d = seam(d, z - 15.2, 0 * z - 1, .05, .09)
    return d


GREEN = [(-4, -.85), (.95, -.85), (1.62, 0), (1.66, 2.55), (2.88, 4.4), (2.46, 7.45), (1.74, 9.95), (0, 10.45), (-4, 11.6)]


def handguard(x, y, z, fine):
    ax = np.abs(x - MID)
    side = flat([(15.0, 4.3), (17.85, 8.8), (23.3, 9.3), (23.5, 13), (27.2, 13), (27.6, 10.55), (47.35, 10.42), (49.2, 5.0), (48.5, .6), (47.35, -.72), (41.8, -.72), (41.5, 1.6), (38.55, 1.6), (38.2, .9), (19.3, .9), (18.9, 1.9), (17.6, 1.9)], .16)(z, y)
    d = both(side, flat(GREEN, .2)(ax, y), .14)
    neck = both(flat([(-4, 8), (2.1, 8), (2.12, 10.35), (1.8, 10.62), (1.4, 10.95), (1.4, 11.35), (-4, 11.35)], .1)(ax, y), slab(z, 23.3, 27.3), .15); d = either(d, neck, .1)
    d = without(d, both(both(ax - 1.38, slab(y, 7.05, 12)), z - 23.0), .05)
    d = engraved(d, both(slots(y, z, 8.6, 1, 1, .19, 0, 0) * 0 + np.hypot(np.maximum(np.abs(z - 29.5 - np.clip(np.round((z - 29.5) / 2.4), 0, 4) * 2.4) - .55, 0), y - 8.6) - .2, 1.2 - ax), .34, .06)
    if fine:
        w = 1 - ax; d = rivet(d, z, y, w, 46.4, 8.3, .3); d = rivet(d, z, y, w, 25.2, 9.6, .45)
        for u, v in ((22.6, 7.8), (24.3, 6.4), (44.6, 6.2)): d = engraved(d, both(circle(z, y, u, v, .16), w), .12, .04)
        d = engraved(d, both(capsule(z, y, 43.2, 44.6, 1.7, .24), w), .2, .05); d = engraved(d, both(capsule(z, y, 25.0, 26.6, 2.1, .22), w), .16, .05)
        d = seam(d, flat([(20.2, 3.2), (45.8, 3.2), (47.6, 5), (46.4, 9.3), (28.2, 9.3), (27.7, 8), (19, 8)], .5)(z, y), w, .05, .08)
        d = engraved(d, both(both(bars(z, 20.6, 1.1, 16, .2), slab(y, 1.35, 2.3), .1), w), .13, .05)
    return d


def cap(x, y, z, fine):
    ax = np.abs(x - MID); d = both(flat([(47.6, 8.6), (48.7, 9.2), (49.6, 9.1), (50.05, 8.7), (50.22, 7.5), (50.62, 7.1), (50.62, 4.4), (50.2, 4.2), (50.0, 2.7), (49.2, 1.6), (48.6, 1.5), (48.5, .5), (46.5, .5), (46.5, 8.6)], .12)(z, y), ax - 1.4, .22)
    d = np.minimum(d, box(x, y, z, (-1.3, 8.4, 20.85), (1.08, 10.1, 23.6), .12))
    if fine: d = rivet(d, z, y, 1 - ax, 49.3, 8.1, .36); d = seam(d, y - 4.3, 49 - z, .05, .09); d = engraved(d, both(np.abs(circle(x, y, MID, BORE, 1.25)) - .06, 50 - z), .1, .03)
    return d


def silencer(x, y, z, fine):
    r = np.hypot(x - MID, y - BORE); rad = np.interp(z, [49, 51.6, 52.0, 52.6, 53.1, 65.55, 66.2], [1.5, 1.5, 1.36, 1.4, 1.6, 1.6, 1.0]).astype('f4'); d = both((r - rad) * .9, slab(z, 49.5, 66.2), .06); d = without(d, both(r - .52 - np.maximum(0, z - 65.7) * .5, 60 - z), .04)
    if fine:
        for p in (54.0, 64.6): d = seam(d, z - p, 0 * z - 1, .06, .1)
        d = engraved(d, both(both(np.abs(z - 50.9) - .5, .5 - np.abs(np.cos(np.arctan2(x - MID, y - BORE) * 4))), 1 - r), .06, .03); d = engraved(d, both(bars(z, 64.95, .2, 2, .04), 1 - r), .05, .02)
    return d


def carry(x, y, z, fine):
    ax = np.abs(x - MID)
    side = flat([(-4.36, 10.9), (-4.37, 12.34), (-4.13, 12.7), (-3.8, 12.88), (-3.52, 13.25), (-3.45, 13.72), (-3.1, 14.2), (44.6, 14.2), (45.5, 12.3), (27.55, 11.6), (27.05, 11.0), (27.05, 10.3), (23.45, 10.3), (23.45, 11.0), (22.7, 12.1), (21.3, 12.1), (20.9, 11.6), (16.7, 11.6), (16.2, 12), (11.2, 12), (9.5, 10.7), (5.1, 10.6)], .1)(z, y)
    d = both(side, flat([(-4, 9), (1.46, 9), (1.46, 13.75), (.88, 14.2), (-4, 14.2)], .08)(ax, y), .08)
    d = without(d, both(slab(y, 12.88, 13.25), both(slab(z, -6, 1.85), np.minimum(1.07 - ax, z + 3.3))), .04)                    # the slot under the rail, open to the rear
    d = np.minimum(d, both(circle(x, y, MID, 13.06, .3), slab(z, -3.76, -3.0), .06))
    top = np.minimum(np.minimum(bars(z, 31.4, 1.8, 5, .42), bars(z, 13.4, 1.8, 9, .42)), bars(z, -.5, 1.8, 3, .42)); d = engraved(d, both(top, 13.55 - y), .2, .05)
    ears = both(flat([(38.75, 13.6), (39.6, 15.95), (41.3, 16.2), (41.9, 16.1), (43.7, 14.6), (44.3, 13.6)], .14)(z, y), ax - 1.38 + np.maximum(0, y - 14) * .2, .1); d = either(d, without(ears, both(ax - .6, 15.35 - y), .05), .08); d = either(d, both(both(ax - .11 - .1 * np.maximum(15.4 - y, 0), slab(y, 14, 15.98)), slab(z, 40.4, 41.0), .04), .04)
    if fine:
        w = 1 - ax
        for u, v, r in ((2.0, 11.85, .42), (-1.7, 11.85, .42), (41.1, 14.15, .42), (42.6, 13.5, .36)): d = rivet(d, z, y, w, u, v, r)
        rear = both(z + 4.0, slab(y, 11.0, 12.9)); d = seam(d, ax - .55, rear, .05, .08); d = engraved(d, both(ax - .27, both(z + 2.75, 13.3 - y)), .09, .04); d = engraved(d, both(circle(x, y, MID, 13.06, .13), z + 3.6), .1, .03)
        d = seam(d, y - 12.75, both(w, slab(z, 8, 40)), .04, .07); d = engraved(d, both(both(bars(z, 40.0, .3, 6, .06), 15.2 - y), slab(ax, .62, 1.2)), .05, .02); d = seam(d, z - 5.6, w, .04, .07)
    return d


def sight(x, y, z, fine):
    ax = np.abs(x - MID)
    foot = both(flat([(3.35, 12.54), (8.5, 12.54), (8.85, 13.05), (8.83, 14.05), (8.6, 14.3), (3.04, 14.3), (3.04, 13.02)], .06)(z, y), ax - 2.02 + .62 * np.clip(3.55 - z, 0, 1) + .55 * np.maximum(y - 13.85, 0), .08)
    top = both(flat([(3.04, 13.5), (3.04, 14.68), (3.5, 14.95), (3.5, 15.74), (4.77, 16.4), (8.6, 16.4), (8.86, 15.43), (8.86, 13.5)], .06)(z, y), flat([(-4, 12), (1.55, 12), (1.55, 15.15), (1.28, 15.85), (.98, 16.42), (-4, 16.42)], .06)(ax, y), .08); d = either(foot, top, .05)
    half = np.interp(z, [3.4, 5.8], [.56, .76]).astype('f4'); floor = np.interp(z, [3.5, 5.77, 6.6], [15.1, 15.9, 16.3]).astype('f4')
    drum = both(circle(z, y, 6.92, 15.6, 1.41), slab(ax, .86, 2.26), .16); d = either(d, drum, .05); d = without(d, both(both(ax - half, floor - y), slab(z, 2, 8.4)), .05)                 # a channel between the drums
    d = without(d, both(both(ax - 1.44, y - 14.1), slab(z, 2, 10)), .04)
    q = np.hypot(x - MID, y - 17.03); ring = both(both(q - .84, slab(z, 6.45, 7.0), .1), .33 + .5 * np.maximum(6.78 - z, 0) - q, .03); post = both(both(ax - .34, slab(y, 15.9, 16.5)), slab(z, 6.45, 7.0), .04); d = np.minimum(d, either(ring, both(post, .5 - q), .05))
    if fine:
        w = 1.8 - ax; r = np.hypot(z - 6.92, y - 15.6); t = np.arctan2(y - 15.6, z - 6.92); d = engraved(d, both(np.abs(r - 1.02) - .05, w), .09, .04); d = raised(d, both(r - .95, w), .05, .05); d = engraved(d, both(np.abs(r - .5) - .04, w), .06, .03)
        d = engraved(d, both(both(np.abs(((t / (2 * np.pi) * 24) % 1) - .5) * .33 - .05, 1.2 - r), slab(ax, 1.15, 1.95)), .05, .02)                                      # the grip of the drums
        d = rivet(d, z, y, 1.3 - ax, 4.25, 14.62, .34); d = rivet(d, z, y, w, 3.95, 13.35, .3); d = rivet(d, z, y, w, 8.15, 13.35, .3); d = seam(d, y - 12.95, both(w, slab(z, 3.4, 8.6)), .04, .06)
        rear = z - 3.3; d = seam(d, y - 14.05, rear, .05, .08); d = seam(d, ax - .98, both(rear, slab(y, 12.6, 14.05)), .04, .07); d = engraved(d, both(both(ax - .3, slab(y, 14.35, 14.72)), rear), .1, .03)
        for h in (4.3, 4.75, 5.2): d = engraved(d, both(both(np.abs(z - h) - .06, ax - .42), 14.8 - y), .05, .03)
    return d


def stock(x, y, z, fine):
    ax = np.abs(x - MID); hole = flat(HOLE, .6)(z, y)
    d = both(flat([(-9.4, 7.1), (-14.5, 7.1), (-33.7, 7.3), (-34.0, 6.3), (-32.8, -.3), (-33.5, -5.6), (-33.2, -6.8), (-24.9, -5.6), (-22.5, -3.3), (-18.9, -2.7), (-7.5, -6.1), (-3.8, -1.4), (-2.3, 1.4), (-4.2, 2.6), (-8.4, 6.0)], .2)(z, y), ax - 1.66 + np.clip((z + 7) / 3, 0, 1) * .12, 1.15); d = without(d, hole, .45)
    if fine:
        w = 1 - ax; d = seam(d, z + 31.6, 0 * z - 1, .06, .1); d = engraved(d, both(bars(y, -5.9, .62, 21, .12), z + 32.6), .12, .05)
        d = engraved(d, both(flat([(-23.0, 3.4), (-28.3, 3.4), (-28.3, -1.2), (-23.6, -1.2)], .6)(z, y), w), .1, .05)
        d = raised(d, both(circle(z, y, -25.4, 1.2, .95), w), .1, .04); d = raised(d, both(stroke(z, y, [(-24.3, 2.6, .2), (-25.4, 1.2, .34), (-26.4, -.2, .2)]), w), .2, .04); d = rivet(d, z, y, w, -25.4, 1.2, .24); d = rivet(d, z, y, w, -27.1, -.55, .34)
        skin = both(flat([(-22.4, 4.6), (-15, 4.6), (-13.8, 2.6), (-13.9, -1.2), (-11.8, -3.2), (-7.8, -5.1), (-19, -1.9), (-22, -2.3), (-23, 0)], .3)(z, y), w); d = grain(d, skin, z, y, .36, .03)
        front = both(both(-hole + 0 - .15, slab(hole, .15, 1.6)), both(w, slab(z, -8.2, -4.2))); d = grain(d, front, z, y, .36, .03)
    return d


def cheek(x, y, z, fine):
    ax = np.abs(x - MID); d = both(both(flat([(-14.5, 9.4), (-27.4, 9.4), (-27.4, 5.1), (-14.9, 5.1), (-14.5, 5.6)], .12)(z, y), (y - 9.28 + .36 * ax) * .94, .12), (ax - 1.8 + .07 * np.maximum(y - 6.3, 0)), .2)
    if fine: d = rivet(d, z, y, 1 - ax, -25.2, 6.1, .55); d = rivet(d, z, y, 1 - ax, -16.2, 6.1, .3); d = seam(d, flat([(-15.1, 11), (-26.8, 11), (-26.8, 5.6), (-15.1, 5.6)], .3)(z, y), 1 - ax, .04, .07)
    return d


def magazine(x, y, z, fine):
    ax = np.abs(x - MID); drum = circle(ax, y, 4.92, -.85, 3.06); mid = flat([(-4, 4.2), (1.15, 4.2), (2.1, 3.98), (3.5, 2.35), (4.9, 2.21), (4.9, -3.91), (2.4, -3.91), (-4, -3.91)], .15)(ax, y)
    d = both(either(drum, both(mid, y - 2.35), .25), slab(z, 3.92, 14.86), .28); d = either(d, both(mid, slab(z, 4.7, 14.0), .1), .1); d = either(d, both(both(ax - 1.93, slab(y, -5.08, -3), .12), slab(z, 4.6, 14.1), .12), .06)
    q = np.hypot(ax - 4.92, y + .85); face = np.maximum(4.6 - z, z - 14.2); face = np.minimum(z - 4.4, 14.4 - z)
    d = engraved(d, both(slab(q, 2.1, 2.55), face), .16, .06); d = engraved(d, both(both(slab(ax, 1.75, 2.1), slab(y, -3.3, 1.7), .1), face), .22, .06)
    if fine:
        w = 1 - 0 * z; d = seam(d, z - 5.3, 1.2 - ax, .06, .1); d = seam(d, z - 13.5, 1.2 - ax, .06, .1); d = raised(d, both(both(bars(z, 7.4, 2.0, 3, .32), 2.8 - ax), 0 * z - 1), .07, .04)
        d = engraved(d, both(np.abs(q - .72) - .06, face), .1, .03); d = raised(d, both(stroke(x - MID, y, [(4.1, -2.4, .26), (4.92, -.85, .5), (5.7, .75, .26)]), z - 4.4), .16, .05); d = raised(d, both(stroke(x - MID, y, [(-4.1, .7, .26), (-4.92, -.85, .5), (-5.7, -2.4, .26)]), z - 4.4), .16, .05)
        d = engraved(d, both(q - .22, face), .18, .04); d = seam(d, y + 4.35, both(ax - 2.1, 1.5 - ax), .05, .08)
    return d


def lower(x, y, z, fine):
    """trigger guard, and the block between it and the magazine"""
    ax = np.abs(x - MID); ring = both(flat([(3.2, 1.2), (3.2, -1.2), (2.05, -1.92), (-1.7, -2.42), (-4.0, -1.3), (-4.0, 1.2)], .2)(z, y), ax - .95, .16); ring = without(ring, flat([(2.4, 1.0), (2.3, -1.1), (2.0, -1.42), (-1.7, -1.92), (-3.5, -.8), (-2.1, .95)], .16)(z, y), .08)
    return either(ring, box(x, y, z, (-1.6, -1.95, 2.45), (1.36, 1.3, 4.9), .12), .1)


def trigger(x, y, z, fine): return both(stroke(z, y, [(-1.9, 1.6, .75), (-2.0, .7, .5), (-1.65, .1, .32), (-1.5, -.6, .25), (-1.25, -1.45, .14)]), np.abs(x + .1) - .32, .1)


def catch(x, y, z, fine):
    d = both(stroke(z, y, [(3.6, -.8, .55), (3.2, -1.9, .5), (2.75, -3.2, .4), (2.35, -4.15, .22)]), np.abs(x + .08) - .9, .12)
    return engraved(d, both(bars(y, -3.7, .3, 6, .07), 2.9 - z), .07, .03) if fine else d


HAND, MAG = 'Offset_Assault', 'Magazine_Assaut'
PARTS = [('receiver', receiver, HAND, 1.1), ('selector', selector, HAND, 1.4), ('carrier', carrier, 'Bolt1_Assault', .9), ('bolt', bolt, 'Bolt2_Assault', .9), ('handguard', handguard, HAND, 1.), ('cap', cap, HAND, .9), ('silencer', silencer, HAND, .8),
         ('carry', carry, HAND, 1.05), ('sight', sight, HAND, 1.5), ('stock', stock, HAND, .85), ('cheek', cheek, HAND, .9), ('magazine', magazine, MAG, .85), ('lower', lower, HAND, .8), ('trigger', trigger, HAND, .9), ('catch', catch, HAND, .9)]
BOX = dict(receiver=((-3.1, .7, -10.9), (2.9, 11.2, 18.1)), selector=((-2.2, 1.8, -2.6), (-1.4, 3.7, .1)), carrier=((-2.5, 6.8, 5.2), (1.3, 9, 22.1)), bolt=((-3.6, 8.4, 4.8), (1.3, 10.4, 21.1)), handguard=((-3.2, -1, 14.8), (2.95, 11.6, 49.4)),
           cap=((-1.8, .3, 20.6), (1.5, 10.3, 50.8)), silencer=((-2, 5.5, 49.3), (1.7, 9.1, 66.4)), carry=((-1.8, 10.1, -4.6), (1.5, 16.4, 45.7)), sight=((-2.7, 12.3, 2.8), (2.4, 18.1, 9.1)), stock=((-2, -7, -34.2), (1.7, 7.5, -2.1)),
           cheek=((-2.1, 4.9, -27.6), (1.8, 9.5, -14.3)), magazine=((-8.3, -5.3, 3.7), (8.1, 4.4, 15.1)), lower=((-1.8, -2.6, -4.2), (1.5, 1.5, 5.1)), trigger=((-.6, -1.8, -2.9), (.4, 2.6, -.9)), catch=((-1.2, -4.6, 1.9), (1, 0, 4.4)))
COUNT = dict(receiver=(4600, 740, 150), selector=(420, 60, 0), carrier=(700, 130, 40), bolt=(900, 150, 40), handguard=(4600, 700, 160), cap=(1100, 190, 50), silencer=(1100, 190, 60), carry=(3600, 580, 120), sight=(3000, 460, 80),
             stock=(2100, 420, 120), cheek=(420, 90, 24), magazine=(3300, 620, 130), lower=(700, 140, 30), trigger=(360, 60, 14), catch=(360, 60, 14))
GREY = ((60, 61, 64), (68, 69, 73), 154, 'ground')
LOOKS = dict(receiver=GREY, selector=BLACK, carrier=((96, 97, 99), (86, 87, 90), 166, 'steel'), bolt=((112, 112, 114), (96, 97, 100), 174, 'ground'), handguard=((58, 68, 40), (44, 48, 38), 112, 'paint'), cap=BLACK, silencer=((50, 52, 56), (62, 64, 70), 158, 'steel'),
             carry=GREY, sight=((52, 53, 56), (60, 61, 65), 152, 'steel'), stock=((43, 44, 45), (37, 38, 39), 88, 'plastic'), cheek=((47, 48, 50), (42, 43, 45), 104, 'plastic'), magazine=((46, 47, 50), (52, 53, 57), 140, 'steel'), lower=BLACK, trigger=BLACK, catch=BLACK)


def marks(name, x, y, z, n): return []


def shade(name, x, y, z):
    ax = np.abs(x - MID)
    if name == 'silencer': return 1 - .92 * (np.hypot(x - MID, y - BORE) < .56) * np.clip((66.0 - z) / .5, 0, 1)
    if name == 'handguard': return 1 - .92 * np.clip(.5 - both(np.hypot(np.maximum(np.abs(z - 29.5 - np.clip(np.round((z - 29.5) / 2.4), 0, 4) * 2.4) - .55, 0), y - 8.6) - .2, 1.2 - ax) / .03, 0, 1)
    if name == 'carry': return 1 - .7 * np.clip(.5 - both(both(slab(y, 12.86, 13.26), slab(z, -3.4, 1.9)), 1 - ax) / .03, 0, 1)
    return 1.
