"""The hand grenade. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'stun', .8


def around(x, z, count, shift=0.):
    """the angle to the middle of the nearest of `count` places, in radians"""
    a = np.arctan2(z, x) / (2 * np.pi) * count - shift; return (a - np.round(a)) / count * 2 * np.pi


def body(x, y, z, fine):
    r = np.hypot(x, z); f = flat([(-1, -4.35), (3.5, -4.35, .35), (4.42, -3.0), (4.9, -1.75), (5.04, -.45), (4.9, .95), (4.42, 2.1), (3.6, 3.3, .45), (-1, 3.3)], 9)(r, y); d = f
    for h in (.12, -1.12): d = engraved(d, both(np.abs(y - h) - .09, 3 - r), .10, .05)
    d = engraved(d, both(slab(y, -1.0, .0), 3 - r), .04, .03)
    if fine:
        a = around(x, z, 8, .5) * r; d = engraved(d, both(np.hypot(np.maximum(np.abs(a) - .92, 0), y - .86) - .31, 3 - r), .13, .05); d = seam(d, y - 2.95, 3 - r, .025, .05); d = seam(d, y + 3.9, 3 - r, .025, .05)
        for h in (.24, -1.24): d = seam(d, y - h, 3 - r, .02, .035)
    return d


def cap(x, y, z, fine):
    r = np.hypot(x, z); wave = 3.62 + .14 * np.abs(np.sin(4 * np.arctan2(z, x))); d = both(flat([(-1, 3.0), (2.72, 3.0), (2.72, 3.5), (2.93, 3.55), (2.93, 4.88), (2.5, 5.2), (-1, 5.2)], .12)(r, y), 0 * r - 1); d = either(d, both(r - 1.42, slab(y, 5, 5.48), .1), .04)
    d = without(d, both(both(wave - .0 - y, 0 * r - 1) * -1, 2.76 - r, .04), .03)
    d = without(d, np.hypot(r, (y - 6.05) * 1.0) - .78, .05)
    if fine:
        a = around(x, z, 4, .32); d = engraved(d, both(both(np.hypot(np.maximum(np.abs(a) - .42, 0) * r, r - 2.08) - .13, 5 - y), 0 * r - 1), .09, .04); d = seam(d, r - 1.55, 5 - y, .03, .05); d = seam(d, y - 4.72, 2 - r, .02, .04); d = seam(d, r - .98, 5.2 - y, .025, .04)
        b = around(x, z, 32) * r; d = engraved(d, both(both(np.abs(b) - .05, slab(y, 4.0, 4.6)), 2 - r), .045, .02)
    return d


def base(x, y, z, fine): r = np.hypot(x, z); d = flat([(-1, -4.1), (2.93, -4.1), (2.93, -4.98), (2.45, -5.42), (-1, -5.42)], .1)(r, y); return seam(seam(engraved(d, both(r - 1.7, y + 5.2), .1, .06), y + 4.62, 2 - r, .025, .05), r - 2.15, y + 5.2, .025, .05) if fine else d


def lever(x, y, z, fine):
    az = np.abs(z); s = stroke(x, y, [(2.5, 3.42, .17), (3.35, 3.42, .17), (3.95, 3.2, .16), (4.35, 2.45, .15), (4.95, 1.15, .14), (5.18, .2, .13)]); half = np.interp(y, [.2, 3.0, 3.1], [.72, .6, .6]).astype('f4'); d = both(both(s, az - half, .08), .2 - y, .05)
    d = either(d, both(both(flat([(2.6, 3.08), (2.66, 3.42), (2.85, 3.78), (3.75, 3.52), (3.95, 3.2), (3.62, 3.06)], .08)(x, y), az - 1.1 + np.maximum(0, y - 3.4) * .5, .08), 0 * x - 1), .05)
    if fine: d = raised(d, both(both(az - .2, slab(y, .55, 3.0), .1), s - .5), .06, .04); d = seam(d, az - .46, both(y - 3.0, .5 - y), .02, .04); d = screw(d, x, y, 1.0 - az, 3.2, 3.36, .18, 0)
    return d


PARTS = [('body', body, 'joint1', 1.), ('cap', cap, 'joint1', 1.), ('base', base, 'joint1', .8), ('lever', lever, 'joint1', 1.2)]
BOX = dict(body=((-5.3, -4.6, -5.3), (5.3, 3.6, 5.3)), cap=((-3.2, 2.8, -3.2), (3.2, 5.7, 3.2)), base=((-3.2, -5.7, -3.2), (3.2, -3.9, 3.2)), lever=((2.3, 0, -1.3), (5.6, 4, 1.3)))
COUNT = dict(body=(3400, 560, 130), cap=(2600, 380, 80), base=(700, 130, 40), lever=(900, 150, 40))
LOOKS = dict(body=((74, 78, 74), (66, 69, 67), 148, 'ground'), cap=((168, 171, 168), (122, 124, 123), 162, 'ground'), base=((122, 126, 123), (98, 100, 99), 158, 'ground'), lever=((112, 114, 112), (90, 92, 92), 156, 'steel'))


def marks(name, x, y, z, n):
    r = np.hypot(x, z); green = (64, 128, 58)
    if name == 'body': return [(both(np.hypot(np.maximum(np.abs(around(x, z, 8, .5) * r) - .92, 0), y - .86) - .27, 3 - r), green, .95, 1.), (both(slab(y, -.98, -.02), 3 - r), (30, 32, 31), .5)]
    if name == 'cap': return [(both(r - 1.0, 5 - y), (34, 36, 35), .9), (both(r - .46, 5 - y), green, .95, 1.1)]
    if name == 'base': return [(both(np.abs(r - 1.05) - .07, y + 5.1), (16, 17, 17), .95), (both(r - .34, y + 5.1), green, .95, .9)]
    return []
def shade(name, x, y, z): return 1 - .9 * np.clip((.62 - np.hypot(x, z)) / .2, 0, 1) * (y > 5) if name == 'cap' else 1.
