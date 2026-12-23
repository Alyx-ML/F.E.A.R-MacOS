"""The proximity mine. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'proxgrenade', 1.5
SECTION = [(-1, -4.5), (0, -4.5), (7.35, -3.62), (10.75, -2.27), (11.42, 0), (10.72, 2.2), (11.08, 3.0), (7.45, 4.35), (6.95, 3.62), (2.6, 4.28), (-1, 4.28)]
CLIP = [(2.75, 3.62), (7.32, 3.05), (7.95, 3.84), (10.32, 2.95), (10.18, 2.0), (10.5, 0), (10.2, -2.12), (7.0, -3.3), (6.9, -2.75), (9.35, -1.6), (9.7, -.1), (9.15, 1.7), (6.8, 2.42), (2.75, 3.1)]


def place(x, z, middle):
    """four times the same: the distance from the axis and the angle to the middle of the nearest quarter"""
    a = np.degrees(np.arctan2(-z, -x)) - middle; return np.hypot(x, z), np.radians((a + 45) % 90 - 45)


def shell(x, y, z):
    r, a = place(x, z, 30); return both(flat(SECTION, .18)(r, y), r * np.sin(np.clip(np.abs(a) - np.radians(29.7), -1, 1)), .12), r, a


def panel(x, y, z, fine):
    d, r, a = shell(x, y, z); green = both(2.32 - y, 6.8 - r, .1); d = both(d, -green + .02, .05)
    if fine:
        b = r * np.radians(30) - np.abs(a) * r; d = seam(d, y + 2.22, 9 - r, .04, .07); d = seam(d, y - 1.75, 9 - r, .035, .06); d = seam(d, y + 1.75, 9 - r, .035, .06); d = seam(d, both(np.abs(b - .55) - 0, 0 * r - 1), both(3 - y, slab(r, 3.6, 6.5)), .035, .06); d = seam(d, r - 6.35, both(3 - y, .55 - b), .035, .06); d = seam(d, r - 3.55, both(3 - y, .55 - b), .035, .06)
        for q, t in ((5.0, 0), (6.0, .33), (6.0, -.33)): d = screw(d, r * np.cos(a), r * np.sin(a), 3 - y, q * np.cos(t), q * np.sin(t), .3)
        for t in (-.36, 0, .36): d = engraved(d, both(np.hypot((a - t) * r, np.maximum(np.abs(y) - .7, 0)) - .22, 9 - r), .16, .05)
        k = np.round((r - 1.6) / .8); q = 1.6 + k * .8; n = np.maximum(np.round(q * 2 * np.pi / .8), 4); t = np.arctan2(z, x) / (2 * np.pi) * n; d = engraved(d, both(both(np.hypot((t - np.round(t)) / n * 2 * np.pi * q, r - q) - .17, y + 2.6), slab(r, 1.3, 9.6)), .12, .04)
    return d


def armor(x, y, z, fine):
    d, r, a = shell(x, y, z); green = both(2.32 - y, 6.8 - r, .1); d = both(d - .02, green + .03, .1)
    if fine:
        b = r * np.radians(30) - np.abs(a) * r; d = seam(d, r - 10.35, both(2.6 - y, .5 - b), .035, .06); d = seam(d, r - 7.9, both(2.6 - y, .5 - b), .035, .06); d = seam(d, b - .5, both(2.6 - y, slab(r, 7.9, 10.35)), .035, .06)
        for t in (-.42, .42): d = screw(d, r * np.cos(a), r * np.sin(a), 3 - y, 9.1 * np.cos(t), 9.1 * np.sin(t), .32)
        d = engraved(d, both(np.hypot(np.maximum(np.abs(a) - .16, 0) * r, r - 9.1) - .2, 3 - y), .1, .05)
    return d


def hold(x, y, z): r, a = place(x, z, -15); return both(flat(CLIP, .12)(r, y), r * np.sin(np.clip(np.abs(a) - np.radians(14.6), -1, 1)), .12), r, a


def clip(x, y, z, fine):
    d, r, a = hold(x, y, z); d = both(d, np.minimum(both(slab(y, -2.0, 1.95), 6 - r), r - 7.3), .05)
    if fine: d = engraved(d, both(both(np.abs(a) * r - 1.5, slab(y, -1.3, 1.3), .2), 8.5 - r), .07, .05); d = engraved(d, both(both(np.abs(a) * r - .55, slab(r, 4.2, 6.6), .2), 2.5 - y), .07, .05); d = engraved(d, both(both(bars(y, -.8, .4, 5, .08), np.abs(a) * r - 1.0), 8.5 - r), .1, .04)
    return d


def ends(x, y, z, fine):
    d, r, a = hold(x, y, z); d = both(d - .02, -np.minimum(both(slab(y, -2.0, 1.95), 6 - r), r - 7.3) + .03, .06)
    if fine:
        for s in (-1, 1): d = screw(d, r * np.cos(a), r * np.sin(a), 2.4 - y, 9.1, s * 1.5, .3)
        d = engraved(d, both(both(np.abs(a) * r - .8, np.abs(r - 9.1) - .16, .1), 2.4 - y), .1, .04)
    return d


def disc(x, y, z, fine):
    r = np.hypot(x, z); d = flat([(-1, 3.5), (2.92, 3.5), (2.92, 4.15), (2.6, 4.56), (0, 4.82), (-1, 4.82)], .1)(r, y); d = without(d, both(r - 1.32, 4.42 - y), .05); d = either(d, np.hypot(r, (y - 4.28) * 1.6) - .72, .08)
    return engraved(seam(seam(d, r - 2.55, 4.3 - y, .03, .05), r - 1.45, 4.3 - y, .03, .05), both(np.abs(r - 1.02) - .05, 4.2 - y), .05, .02) if fine else d


def drum(x, y, z, fine):
    r = np.hypot(x, z); d = flat([(-1, -2.68), (7.75, -2.68), (9.05, -2.35), (9.3, 0), (9.05, 2.2), (7.75, 2.5), (-1, 2.5)], .2)(r, y)
    if fine: k = np.round((r - 3) / .8); q = 3 + k * .8; n = np.maximum(np.round(q * 2 * np.pi / .8), 4); t = np.arctan2(z, x) / (2 * np.pi) * n; d = engraved(d, both(np.hypot((t - np.round(t)) / n * 2 * np.pi * q, r - q) - .17, 2 - np.abs(y)), .1, .04)
    return d


PARTS = [('panel', panel, 'joint2', .75), ('armor', armor, 'joint2', 1.1), ('disc', disc, 'joint2', 1.4), ('drum', drum, 'joint2', .4), ('clip', clip, 'joint3', .9), ('ends', ends, 'joint3', 1.1)]
BOX = dict(panel=((-11.8, -4.8, -11.8), (11.8, 4.6, 11.8)), armor=((-11.8, 2.1, -11.8), (11.8, 4.7, 11.8)), disc=((-3.2, 3.3, -3.2), (3.2, 5.1, 3.2)), drum=((-9.6, -2.9, -9.6), (9.6, 2.8, 9.6)), clip=((-10.8, -3.6, -10.8), (10.8, 4.1, 10.8)), ends=((-10.8, -3.6, -10.8), (10.8, 4.1, 10.8)))
COUNT = dict(panel=(3600, 620, 170), armor=(2000, 320, 90), disc=(900, 140, 40), drum=(320, 80, 30), clip=(1500, 240, 60), ends=(1500, 240, 60))
LOOKS = dict(panel=((64, 64, 63), (60, 61, 61), 140, 'steel'), armor=((66, 82, 66), (50, 56, 50), 112, 'paint'), disc=((60, 62, 60), (62, 64, 63), 150, 'steel'), drum=((58, 62, 57), (52, 55, 52), 130, 'steel'), clip=((54, 68, 54), (46, 52, 46), 108, 'paint'), ends=((104, 111, 106), (76, 80, 78), 136, 'steel'))


def marks(name, x, y, z, n):
    if name != 'disc': return []
    r, a = np.hypot(x, z), np.degrees(np.arctan2(z, x)); gap = 14 - np.abs((a - 25 + 90) % 180 - 90); return [(both(both(np.abs(r - 2.0) - .47, gap / 57 * r), 4 - y), (120, 134, 128), .92), (both(r - .62, 4 - y), (74, 26, 25), .9)]


def shade(name, x, y, z): return 1 - .6 * ((np.hypot(x, z) < 1.33) & (np.hypot(x, z) > .75) & (y < 4.68)) if name == 'disc' else 1.
