"""The remote bomb. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'remotecharge', .8
ROWS = [(3.85, 15), (2.42, 45), (1.2, 15), (-1.15, 45), (-2.42, 15), (-3.8, 45)]


def body(x, y, z, fine):
    r = np.hypot(x, z); d = flat([(-1, -4.42), (3.52, -4.42, .3), (4.42, -2.5), (4.99, 0), (4.42, 2.5), (3.52, 4.42, .3), (-1, 4.42)], 12)(r, y); d = engraved(d, both(np.abs(y) - .085, 3 - r), .2, .04)
    a = np.degrees(np.arctan2(z, -x))
    for h, first in ROWS:
        q = np.radians((a - first + 30) % 60 - 30) * r; slope = np.interp(abs(h), [0, 5], [1, .87]); e = np.hypot(q, (y - h) / slope); on = both(e - .42, 3 - r); d = engraved(d, on, .07, .07); d = engraved(d, both(e - .15, 3 - r), .30, .04)
        if fine: d = engraved(d, both(np.abs(e - .3) - .03, 3 - r), .10, .02)
    if fine:
        for h in (.55, -.55): d = seam(d, y - h, 3 - r, .02, .035)
        for h in (4.15, -4.15): d = seam(d, y - h, 3 - r, .02, .035)
        b = np.degrees(np.arctan2(z, x)) / 30; d = engraved(d, both(np.hypot(np.maximum(np.abs(b - np.round(b)) * .5236 * r - .35, 0), r - 3.0) - .07, 4.2 - np.abs(y)), .05, .03)
    return d


def caps(x, y, z, fine):
    r, h = np.hypot(x, z), np.abs(y); d = flat([(-1, 4.2), (2.5, 4.2), (2.46, 5.3), (-1, 5.3)], .1)(r, h)
    if fine: d = engraved(d, both(np.abs(r - 1.5) - .06, 5 - h), .08, .04); d = engraved(d, both(r - 1.44, 5 - h), .03, .03); d = seam(d, h - 4.6, 2 - r, .02, .04); d = seam(d, h - 5.12, 2 - r, .02, .04); b = np.arctan2(z, x) / (2 * np.pi) * 40; d = engraved(d, both(both(np.abs(b - np.round(b)) / 40 * 2 * np.pi * r - .05, slab(h, 4.7, 5.02)), 2 - r), .045, .02)
    return d


PARTS = [('body', body, 'joint1', 1.), ('caps', caps, 'joint1', 1.)]
BOX = dict(body=((-5.3, -4.7, -5.3), (5.3, 4.7, 5.3)), caps=((-2.8, -5.6, -2.8), (2.8, 5.6, 2.8)))
COUNT = dict(body=(6000, 800, 180), caps=(1000, 200, 60))
LOOKS = dict(body=((64, 66, 63), (62, 64, 63), 146, 'ground'), caps=((98, 111, 112), (82, 90, 92), 152, 'ground'))


def marks(name, x, y, z, n): return [(np.abs(y) - .06, (38, 66, 150), .95)] if name == 'body' else []


def shade(name, x, y, z):
    if name != 'body': return 1.
    a = np.degrees(np.arctan2(z, -x)); r = np.hypot(x, z); return 1 - .85 * (np.minimum.reduce([np.hypot(np.radians((a - f + 30) % 60 - 30) * r, y - h) for h, f in ROWS]) < .16)
