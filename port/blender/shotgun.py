"""The shotgun. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'shotgun', 2.1
BORE, TUBE = 7.62, 3.85


def dash(z, first, pitch, count, long): return np.maximum(np.abs(z - first - np.clip(np.round((z - first) / pitch), 0, count - 1) * pitch) - long / 2, 0)


def receiver(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(-4, 1.28), (0, 1.28), (1.02, 1.42), (2.0, 3.0), (2.0, 8.4), (1.12, 9.5), (0, 9.8), (-4, 10.2)], .2)(ax, y), flat([(-.6, 1.25), (18.75, 1.25), (18.75, 9.82), (-4.9, 9.82), (-4.2, 6.6)], .06)(z, y), .05)
    if fine:
        w = 1 - ax; d = engraved(d, both(np.hypot(np.maximum(slab(z, 3.8, 15.4), 0), y - 7.4) - .5, w), .10, .05); d = engraved(d, both(both(ax - .13, slab(z, -1.5, 15.9)), 9 - y), .10, .04)
        d = seam(d, flat([(4.8, 2.4), (11.0, 2.4), (13.1, 4.9), (18.2, 4.9), (18.2, 1.6), (4.8, 1.6)], .3)(z, y), w, .05, .08); d = seam(d, z - 17.9, 0 * z - 1, .05, .09)
        for u, v in ((13.6, 5.7), (2.4, 5.7)): d = screw(d, z, y, w, u, v, .3)
    return d


GRIP = [(-.7, 1.25), (-.95, -1.6), (-1.35, -1.85), (-3.3, -5.5), (-3.95, -10.1), (-3.2, -10.9), (-3.3, -11.6), (-11.75, -10.62), (-12.12, -10.3), (-12.12, -9.0), (-10.5, -5.6), (-7.5, -1.9, .9), (-7.8, .5), (-11.2, 2.3), (-11.6, 4.4), (-11.7, 7.3), (-10.7, 8.7), (-8.6, 9.4), (-5.4, 9.8), (-4.85, 9.8), (-4.15, 6.6)]


def grip(x, y, z, fine):
    ax = np.abs(x); p = flat(GRIP, .22)(z, y); d = both(p, ax - np.interp(y, [-11, -4.6, -2, 2, 6, 9.8], [2.0, 1.98, 1.9, 1.92, 1.95, 1.95]).astype('f4'), np.float32(.75))
    d = both(d, flat([(-4, -13), (2.05, -13), (2.05, 8.3), (1.12, 9.5), (0, 9.8), (-4, 10.2)], .2)(ax, y), .05)
    if fine:
        w = .8 - ax; d = engraved(d, both(both(bars(y, -8.0, 1.48, 5, .12), p + .75, .08), w), .13, .05); d = seam(d, y + 10.35 + (z + 7.5) * .115, 0 * z - 1, .05, .09); d = screw(d, z, y, w, -9.2, 3.6, .4)
    return d


def guard(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(8.4, 1.5), (7.7, .4), (4.9, -.3), (1.15, -2.38), (.2, -2.32), (-1.2, -1.6), (-1.6, 1.5)], .2)(z, y), ax - .86, .16)
    return without(d, flat([(3.5, 1.32), (3.62, -.4), (1.05, -1.88), (.1, -1.8), (-1.0, -.9), (-1.3, 0), (-.9, 1.4)], .2)(z, y), .08)


def trigger(x, y, z, fine): return both(stroke(z, y, [(.8, 1.9, .5), (.6, 1.0, .32), (.55, .4, .24), (.8, -.2, .2), (1.2, -.82, .13)]), np.abs(x) - .42, .12)


def side_slots(z, y):
    p = 3.43; return np.minimum(np.minimum(np.hypot(dash(z, 21.6, p, 9, 2.0), y - 8.85), np.hypot(dash(z, 23.4, p, 8, 2.0), y - 5.0)), np.minimum(np.hypot(dash(z, 21.6, p, 9, 2.0), y - 4.2), np.hypot(dash(z, 23.4, p, 8, 2.0), y - 3.4))) - .19


def top_slots(z, x): p, ax = 3.43, np.abs(x); return np.minimum(np.hypot(dash(z, 35.4, p, 5, 2.0), ax - 1.1), np.hypot(dash(z, 33.6, p, 5, 2.0), ax)) - .19


def shield(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(-4, .9), (0, .9), (1.12, 1.2), (2.22, 2.32), (2.22, 13), (-4, 13)], .3)(ax, y), flat([(18.75, .85), (52.0, .85), (53.1, 1.1), (53.1, 9.2), (52.0, 9.82), (32.1, 9.82), (29.9, 10.7), (19.5, 10.7), (18.75, 10.4)], .1)(z, y), .28)
    d = engraved(d, both(side_slots(z, y), 1.6 - ax), .32, .05); d = engraved(d, both(top_slots(z, x), 9.2 - y), .32, .05)
    d = engraved(d, both(np.hypot(np.maximum(slab(z, 21.2, 50.8), 0), np.maximum(np.abs(y - 6.95) - .45, 0)) - .42, 1.6 - ax), .12, .06)
    if fine: d = engraved(d, both(both(ax - 1.2, slab(z, 20.7, 29.0), .3), 9.9 - y), .10, .05); d = seam(d, z - 52.2, 0 * z - 1, .05, .09)
    return d


def pump(x, y, z, fine):
    ax = np.abs(x); side = flat([(55.4, -1.0), (52.9, -1.0), (50.0, -2.12), (44.2, -2.12), (41.0, -1.02), (29.1, -1.02), (26.45, -2.0), (26.0, -1.8), (26.0, 8.25), (49.0, 8.25), (53.1, 5.9), (53.1, 2.9), (55.4, 1.8)], .18)(z, y)
    low = np.interp(z, [26, 29.1, 41, 44.2, 50, 52.9], [-1.0, 0, 0, -1.1, -1.1, 0]).astype('f4'); wide = np.interp(z, [26, 53.1, 55.4], [3.08, 2.84, 2.62]).astype('f4')
    d = both(both(side, both(ax - wide, (2.75 - y) * .95 * .31 + (ax - wide) * .95, .3), .22), both((-.98 + low - y) * .95 + ax * .31 - .0, ax - 4, 0), .3)
    d = without(d, both(both(ax - 2.24, .95 - y), z - 53.2), .06)
    if fine:
        w = 1.2 - ax; d = engraved(d, both(both(bars(z, 28.28, 1.355, 13, .13), slab(y, 1.1, 7.9), .1), w), .13, .05); d = engraved(d, both(bars(z, 26.75, .8, 1, .13), w), .13, .05); d = engraved(d, both(np.abs(circle(z, y, 44.7, .35, .42)) - .06, w), .09, .03); d = seam(d, z - 52.4, 0 * z - 1, .05, .08)
        d = raised(d, both(both(slab(z, 46.6, 51.2), slab(y, 1.4, 5.8), .5), w), .05, .04)
    return d


def tubes(x, y, z, fine):
    a, b = np.hypot(x, y - BORE), np.hypot(x, y - TUBE); d = both(either(a - 1.6, b - 1.58, .1), slab(z, 50, 67.5), .05); d = either(d, both(a - 1.6, slab(z, 60, 73.5), .1), .05)
    d = either(d, both(b - 2.02 + np.maximum(0, z - 71.4) * .8, slab(z, 66.6, 72.0), .16), .05); d = without(d, both(a - 1.02 - np.maximum(0, z - 73.2) * .6, 66 - z), .04)
    if fine:
        d = seam(d, z - 72.7, y * 0 + 5.6 - y, .05, .08); t = np.arctan2(x, y - TUBE); d = engraved(d, both(both(np.abs(((t / (2 * np.pi) * 26) % 1) - .5) * .48 - .07, slab(z, 67.4, 70.6), .05), both(1.6 - b, y - 5.4)), .08, .03); d = seam(d, z - 64.4, 0 * z - 1, .05, .08)
    return d


def bead(x, y, z, fine):
    ax = np.abs(x); base = both(flat([(66.1, 8.6), (66.7, 10.1), (71.6, 10.1), (72.2, 8.6)], .12)(z, y), ax - .72, .14); blade = both(flat([(67.4, 9.5), (68.7, 11.5), (69.9, 11.2), (71.2, 9.9), (71.2, 9.5)], .1)(z, y), ax - .24, .06); d = either(base, blade, .08)
    return screw(engraved(d, both(bars(z, 68.0, .28, 5, .05), .1 - ax), .04, .02), z, y, .4 - ax, 69.2, 9.65, .26) if fine else d


ARM = [(-8.2, 6.9), (-7.4, 8.9), (7.2, 14.0), (35.3, 14.08), (35.3, 10.82), (8.4, 10.92), (-6.5, 5.9)]


def round_holes(z, y): return np.minimum.reduce([circle(z, y, u, 12.45, .72) for u in (10.0, 13.05, 16.1, 19.1)])


def arms(x, y, z, fine):
    ax = np.abs(x); d = both(flat(ARM, .3)(z, y), slab(ax, 1.68, 2.5), .12)
    d = engraved(d, both(round_holes(z, y), 2.2 - ax), .3, .05)
    if fine:
        w = 2.2 - ax; d = engraved(d, both(flat([(-6.9, 7.1), (-6.4, 8.45), (6.3, 13.0), (7.4, 11.6), (-6.1, 6.7)], .4)(z, y), w), .12, .05); d = screw(d, z, y, w, -5.6, 7.65, .5); d = engraved(d, both(np.minimum.reduce([np.abs(circle(z, y, u, 12.45, .95)) for u in (10.0, 13.05, 16.1, 19.1)]) - .05, w), .06, .02)
    return d


def pads(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(23.9, 14.12), (35.35, 14.12), (35.35, 10.78), (23.9, 10.78)], .4)(z, y), slab(ax, 1.52, 2.62), .22)
    return engraved(d, both(flat([(24.6, 13.5), (34.7, 13.5), (34.7, 11.4), (24.6, 11.4)], .3)(z, y), 2.3 - ax), .08, .05) if fine else d


def sight(x, y, z, fine):
    ax = np.abs(x); d = box(ax, y, z, (-2, 10.55, 19.65), (1.02, 11.32, 22.5), .1); leaf = both(both(flat([(-4, 10.6), (1.02, 10.6), (1.02, 12.9), (.7, 13.22), (-4, 13.22)], .1)(ax, y), slab(z, 19.65, 20.2), .06), circle(x, y, 0, 12.3, .67) * -1, .05); d = either(d, leaf, .06)
    return seam(screw(d, -x, z, 11.1 - y, 0, 21.5, .32), y - 11.55, 1e-3 + both(z - 19.8, .5 - ax), .03, .05) if fine else d


HAND = 'offset'
PARTS = [('receiver', receiver, HAND, 1.05), ('grip', grip, HAND, .9), ('guard', guard, HAND, .8), ('trigger', trigger, HAND, .9), ('shield', shield, HAND, 1.), ('pump', pump, 'pump', .9), ('tubes', tubes, HAND, .75), ('bead', bead, HAND, 1.1),
         ('arms', arms, HAND, 1.05), ('pads', pads, HAND, 1.), ('sight', sight, HAND, 1.7)]
BOX = dict(receiver=((-2.2, 1, -5.2), (2.2, 10, 19)), grip=((-2.2, -11.9, -12.4), (2.2, 10, -.4)), guard=((-1.1, -2.6, -1.9), (1.1, 1.7, 8.7)), trigger=((-.6, -1.2, .1), (.6, 2.6, 1.6)), shield=((-2.4, .7, 18.5), (2.4, 10.9, 53.3)),
           pump=((-3.3, -2.3, 25.8), (3.3, 8.5, 55.6)), tubes=((-2.2, 1.6, 49.8), (2.2, 9.4, 73.7)), bead=((-.9, 8.4, 65.9), (.9, 11.7, 72.4)), arms=((-2.7, 5.7, -8.4), (2.7, 14.3, 35.5)), pads=((-2.8, 10.6, 23.7), (2.8, 14.3, 35.6)), sight=((-1.2, 10.4, 19.5), (1.2, 13.4, 22.7)))
COUNT = dict(receiver=(1500, 280, 70), grip=(2000, 360, 90), guard=(700, 130, 30), trigger=(340, 60, 14), shield=(7200, 700, 90), pump=(2600, 460, 110), tubes=(2400, 420, 110), bead=(600, 110, 20), arms=(2600, 380, 80), pads=(700, 140, 40), sight=(1000, 180, 30))
DARK = ((49, 50, 53), (54, 55, 59), 146, 'steel')
LOOKS = dict(receiver=((46, 48, 52), (56, 59, 65), 160, 'ground'), grip=((40, 41, 43), (38, 39, 41), 100, 'plastic'), guard=DARK, trigger=BLACK, shield=((128, 132, 137), (92, 95, 100), 160, 'ground'), pump=((44, 45, 47), (42, 43, 46), 108, 'plastic'),
             tubes=((62, 64, 68), (74, 76, 82), 168, 'ground'), bead=DARK, arms=((58, 59, 62), (64, 65, 69), 150, 'steel'), pads=RUBBER, sight=BLACK)


def marks(name, x, y, z, n):
    return [(both(both(np.abs(x) - .36, np.abs(y - 11.42) - .1), z - 19.75), (232, 122, 40), 1., .7)] if name == 'sight' else []


def shade(name, x, y, z):
    ax = np.abs(x)
    if name == 'tubes': return 1 - .92 * (np.hypot(x, y - BORE) < 1.08) * np.clip((73.3 - z) / .8, 0, 1)
    if name == 'arms': return 1 - .94 * np.clip(.5 - round_holes(z, y) / .03, 0, 1) * (ax > 2.1)
    if name == 'shield': return 1 - .92 * np.clip(.5 - np.minimum(both(side_slots(z, y), 1.6 - ax), both(top_slots(z, x), 9.2 - y)) / .03, 0, 1)
    return 1.
