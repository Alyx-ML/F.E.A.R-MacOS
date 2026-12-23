"""The semi-automatic rifle. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'semiauto', 1.9
BORE, SCOPE = 8.7, 15.98
BODY = [(20.5, 11.8), (20.5, 5.5), (20.2, 4.8), (18.2, 5.5), (10.9, 2.6), (6.2, 2.4), (5.9, 1.2), (-6.6, 1.2), (-7.2, 2.5), (-15.6, 2.4), (-17.7, -1.5), (-24.7, -1.5), (-24.8, -2.05), (-25.8, -2.1), (-26.0, -1.4), (-27.5, .1), (-30.8, -.5), (-33.2, -2.0), (-35.1, -4.4), (-36.2, -8.2),
        (-42.2, -8.2), (-42.75, -7.4), (-42.75, 10.75), (-25.3, 10.75), (-22.9, 11.8), (-4.8, 11.8), (-3.3, 9.35), (4.0, 9.35), (6.9, 11.8)]
LOWER = [(4.4, 0), (4.3, 1.4), (2.0, 4.65), (-14.5, 4.65), (-15.6, 2.35), (-16.4, 0)]
REAR = [(-25.0, -6), (-25.0, 4.1), (-40.6, 3.9), (-38.3, -3.0), (-35.6, -4.45), (-34, -6)]
PAD = [(18.2, 10.8), (18.1, 5.6), (10.8, 2.75), (8.3, 4.7), (8.7, 10.8)]


def side(x, y, z):
    """how far outside the gun's flat sides"""
    a, b = np.interp(y, [-9, -2, 2.5, 4.8, 10.7, 11.8], [1.86, 1.6, 1.62, 1.97, 2.22, 2.2]), np.interp(y, [2.5, 11.8], [2.02, 2.32]); t = np.clip((z + 2) / 9, 0, 1); return np.abs(x) - (a + (b - a) * t).astype('f4')


def whole_body(x, y, z):
    ax = np.abs(x); d = both(flat(BODY, .12)(z, y), side(x, y, z), .16); return both(d, ((ax - 1.62) * .86 + (y - 11.8) * .5) - 20 * np.clip((z + 1) / 4, 0, 1), .1)


def body(x, y, z, fine):
    ax = np.abs(x); d = whole_body(x, y, z)
    for r in (LOWER, REAR, PAD): d = without(d, both(flat(r, .15)(z, y), 1.05 - ax), .05)
    d = without(d, both(both(ax - 1.36, 11.45 - y), z - 5.5), .06)
    d = np.minimum(d, both(slab(ax, 1.68, 2.22), both(slab(y, 11.4, 12.36), slab(z, 8.4, 18.65)), .08)); d = without(d, both(both(bars(z, 9.9, 1.8, 5, .28), 12.02 - y), 1.5 - ax), .05)
    lean = z + .75 * (y - 7.2); d = engraved(d, both(np.hypot(lean + 15.6 + np.clip(np.round((-15.6 - lean) / 2.36), 0, 3) * 2.36, np.maximum(np.abs(y - 7.2) - .62, 0)) * .85 - .36, 1.2 - ax), .5, .08)
    d = engraved(d, both(strip(z, y, 7.68, -11.8, 2.1, .16), 1.2 - ax), .5, .05)
    lip = both(both(slab(z, -24.75, -17.6), slab(y, -1.5, -.6), .15), ax - 2.22, .15); d = either(d, lip, .06)
    d = without(d, both(both(ax - 1.3, slab(z, -24.6, -18.2)), y + 1.0), .05)
    if fine:
        w = 1 - ax; d = engraved(d, both(np.abs(strip(z, y, 7.68, -12.25, 2.55, .52)) - .045, w), .07, .03); d = engraved(d, both(line(z, y, [(5.9, 3.0), (3.0, 6.35), (-12.6, 6.35), (-14.6, 9.2), (-27.4, 9.2), (-30.2, 6.4), (-42.5, 6.4)], .07), w), .10, .04)
        d = seam(d, flat([(-8.8, 10.25), (-12.6, 10.25), (-12.2, 8.7), (-9.2, 8.7)], .2)(z, y), w, .045, .08); d = screw(d, z, y, w, -11.4, 9.5, .3); d = seam(d, flat([(-18.4, 2.45), (-21.6, 2.45), (-21.6, 1.5), (-23.4, 1.5), (-23.4, .4), (-18.4, .4)], .15)(z, y), w, .045, .08); d = screw(d, z, y, w, -22.6, .95, .28)
        d = engraved(d, both(np.abs(np.hypot((z + 39.3) / 2.4, (y + 6.15) / 1.05) - 1) - .05, w), .10, .04); d = engraved(d, both(np.hypot((z + 39.3) / 2.1, (y + 6.15) / .8) - 1, w), .06, .05)
        d = screw(d, z, y, w, 4.9, 7.7, .55); d = screw(d, z, y, w, -15.6, 4.95 + .45, .28); d = seam(d, z - 7.2, both(w, 9.5 - y), .045, .08); d = seam(d, z - 19.6, w, .045, .08)
        d = engraved(d, both(both(slab(ax, 0, .75), slab(z, -19.6, -15.3), .2), 11.2 - y), .10, .04)
    return d


def lower(x, y, z, fine):
    ax = np.abs(x); d = both(whole_body(x, y, z), flat(LOWER, .15)(z, y) + .02, .06)
    if fine:
        w = 1 - ax; d = seam(d, z + 7.4, w, .045, .08); d = seam(d, flat([(1.2, 4.2), (-6.9, 4.2), (-6.9, 1.8), (2.9, 1.8)], .2)(z, y), w, .04, .06)
        for u, v in ((-2.6, 3.0), (-6.95, 3.0), (-13.6, 3.5)): d = screw(d, z, y, w, u, v, .24)
    return d


def rear(x, y, z, fine):
    ax = np.abs(x); d = both(whole_body(x, y, z), flat(REAR, .15)(z, y) + .02, .06)
    if fine: w = 1 - ax; d = engraved(d, both(flat([(-27.4, 2.3), (-33.6, 2.3), (-33.6, -1.4), (-31.4, .2), (-27.4, .6)], .2)(z, y), w), .08, .05); d = engraved(d, both(flat([(-34.9, 3.1), (-39.8, 3.1), (-38.0, -2.4), (-35.6, -3.4), (-34.9, -2.2)], .2)(z, y), w), .08, .05)
    return d


def pad(x, y, z, fine):
    ax = np.abs(x); d = both(whole_body(x, y, z), flat(PAD, .15)(z, y) + .02, .06)
    return engraved(d, both(both(bars((z - 5) * .72 - y * .694, -5, .95, 16, .24), flat(PAD, .15)(z, y) + .55, .1), .8 - ax), .16, .06) if fine else d


def butt(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(-42.5, 10.75), (-43, 10.75), (-45.2, 10.9), (-45.1, -6.8), (-43.6, -6.65), (-42.5, -5.9)], .2)(z, y), ax - np.interp(z, [-45.2, -43, -42.5], [2.48, 2.32, 2.25]).astype('f4'), .3)
    return engraved(engraved(d, both(both(bars(y, -5.6, .72, 23, .14), ax - 1.7, .08), z + 44.4), .12, .05), both(np.abs(z + 43.1) - .06, 0 * z - 1), .1, .03) if fine else d


def frame(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(6.2, 2.7), (2.8, -10.4), (3.3, -13.4), (-7.4, -10.9), (-10.2, -7.2), (-8.1, -5.7), (-6.0, .1), (-7.2, 2.6)], .2)(z, y), ax - 1.82, .3)
    d = without(d, flat([(4.2, 1.25), (.92, -10.85), (.5, -11), (-3.9, -9.75), (-3.95, -8.5), (-1.6, -2.3), (-1.1, -2.0), (-1.1, -1.5), (-1.9, -.3), (-.7, 1.15)], .2)(z, y), .18); d = without(d, both(flat(HANDLE, .2)(z, y), 1.1 - ax), .05)
    return seam(d, flat([(4.6, 1.3), (1.4, -11.3), (.4, -11.6), (-7.0, -9.9), (-9.1, -7.2), (-7.3, -5.9), (-5.2, .4), (-6, 1.3)], .3)(z, y), 1 - ax, .04, .07) if fine else d


HANDLE = [(-.7, 1.4), (-1.9, -.3), (-1.1, -1.5), (-1.1, -2.0), (-1.6, -2.3), (-4.2, -9.4), (-7.9, -8.2), (-4.5, 1.4)]


def handle(x, y, z, fine):
    ax = np.abs(x); p = flat(HANDLE, .22)(z, y); d = both(p + .02, ax - 1.86, .5)
    if fine: on = both(p + .45, .8 - ax); d = grain(d, on, z, y, .32, .035); d = seam(d, p + .38, .8 - ax, .035, .05)
    return d


def magazine(x, y, z, fine):
    ax = np.abs(x); r = np.hypot(z - 22.8, y + .35) - 44.2; s = np.arctan2(-(y + .35), 22.8 - z) * 44.2; half = np.interp(s, [0, 15.5, 19.6], [1.3, 1.32, 1.5]).astype('f4')
    d = both(both(ax - half, np.abs(r) - 3.32, .28), slab(s, -.3, 19.7), .12)
    d = raised(d, both(strip(s, r, 0, 1.2, 18.2, .55), .6 - ax), .08, .05)
    if fine:
        w = .6 - ax
        for c in (-1.85, 1.75): d = engraved(d, both(both(both(np.abs(s - 3.2 - np.clip(np.round((s - 3.2) / 3.3), 0, 4) * 3.3) - 1.25, np.abs(r - c) - .72, .3), w), 0 * s - 1), .10, .05)
        d = seam(d, s - 18.6, 0 * s - 1, .05, .09); d = raised(d, both(both(slab(ax, 0, .4), slab(s, 1, 18), .1), 2.6 - np.abs(r)), .10, .04)
    return d


def barrel(x, y, z, fine):
    r = np.hypot(x, y - BORE); d = turned(r, z, [(19, .9), (27.9, .9), (28.7, 1.6), (34.8, 1.6), (35.0, 1.5)]); d = without(d, both(both(np.abs(y - 8.75) - .36, 30.5 - z), 0 * x - 9, 0), .06); d = without(d, both(r - .62, 29.5 - z), .04)
    if fine:
        d = seam(d, z - 30.1, 0 * z - 1, .05, .09); d = seam(d, z - 29.4, 0 * z - 1, .05, .09); d = seam(d, z - 22, 0 * z - 1, .04, .07); d = engraved(d, both(both(np.abs(x) - .2, slab(z, 31.3, 34.1), .1), -np.abs(y - BORE) + 1), .4, .05)
    return d


def scope(x, y, z, fine):
    r = np.hypot(x, y - SCOPE); d = turned(r, z, [(-15.38, 1.45), (-15.0, 1.5), (-14.1, 1.88), (-13.9, 2.08), (-11.45, 2.1), (-11.4, 2.46), (.05, 2.46), (1.0, 1.92), (2.2, 2.0), (6.4, 2.6), (7.7, 2.65), (7.9, 2.58)], .8)
    d = without(d, both(r - 2.15 + np.clip(7.9 - z, 0, 3) * .15, 5.6 - z), .06); d = without(d, both(r - 1.15 + np.clip(z + 15.4, 0, 2) * .1, z + 13.9), .06)
    if fine:
        t = np.arctan2(x, y - SCOPE) / (2 * np.pi); d = engraved(d, both(both(np.abs((t * 30 % 1) - .5) * .43 - .09, slab(z, -13.6, -11.75), .05), 1.6 - r), .08, .03)
        for p in (-10.9, -.5, 6.0, 7.2): d = seam(d, z - p, 1.2 - r, .045, .08)
        d = engraved(d, both(bars(z, -14.75, .28, 3, .06), 1.2 - r), .05, .02)
    return d


def lenses(x, y, z, fine):
    r2 = x * x + (y - SCOPE) ** 2; r = np.sqrt(r2); return np.minimum(both(r - 2.2, both(np.sqrt(r2 + (z + 1.6) ** 2) - 8.3, 5.7 - z), .02), both(r - 1.2, both(np.sqrt(r2 + (z + 11.2) ** 2) - 3.6, z + 13.9), .02))


def mount(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(-10, 11.5), (-10.0, 12.2), (-9.3, 12.9), (2.7, 12.9), (5.5, 11.8), (6.1, 11.2), (4.2, 9.2), (-3.4, 9.2), (-4.8, 11.5)], .12)(z, y), ax - 1.62, .16)
    d = either(d, both(flat([(-8.2, 12.4), (-7.6, 13.9), (-.3, 13.9), (.4, 12.4)], .1)(z, y), ax - .92, .1), .08); d = np.minimum(d, np.minimum(both(circle(z, y, -7.0, 13.38, .45), ax - 1.32, .1), both(circle(z, y, -4.1, 13.38, .45), ax - 1.32, .1)))
    lean = z - .55 * (y - 11.5); d = engraved(d, both(np.hypot(lean + 1.45 - np.clip(np.round((lean + 1.45) / 2.1), 0, 2) * 2.1, np.maximum(np.abs(y - 11.5) - .7, 0)) * .9 - .24, 1 - ax), .3, .05); d = engraved(d, both(both(slab(z, -2.8, 3.5), slab(y, 9.45, 9.85), .1), 1 - ax), .25, .05)
    if fine:
        for u in (-7.0, -4.1): d = screw(d, z, y, 1 - ax, u, 13.38, .28, 0)
        d = seam(d, y - 12.45, 1 - ax, .04, .07); d = screw(d, z, y, 1 - ax, 4.4, 10.7, .3)
    return d


def ranger(x, y, z, fine):
    """what sits on and beside the scope"""
    ax = np.abs(x); d = both(flat([(-6.6, 15.0), (-6.4, 15.7), (-5.7, 16.0), (-.4, 16.0), (-.4, 13.0), (-3.3, 13.0), (-3.3, 14.2), (-5.7, 14.2), (-6.3, 14.5)], .12)(z, y), slab(x, -3.5, -1.4), .12)
    d = either(d, both(circle(z, y, -2.25, 15.15, .97), slab(x, -3.68, -2.9), .08), .04); d = either(d, both(circle(x, y, -2.65, 14.5, .74), slab(z, -1, 2.35), .1), .05)
    d = np.minimum(d, both(circle(x, y, 0, 19.1, .72), slab(z, -12.25, 0), .08)); d = np.minimum(d, both(circle(ax, y, 1.42, 18.8, .72), slab(z, -8.3, -.3), .08))
    knob = both(box(x, y, z, (-1.28, 18.3, -11.0), (1.28, 19.65, -9.35), .22), 0 * z - 9); knob = either(knob, both(circle(x, z, 0, -10.15, .78), slab(y, 19, 20.4), .1), .08); d = np.minimum(d, knob)
    if fine:
        t = np.arctan2(y - 15.15, z + 2.25) / (2 * np.pi); q = np.hypot(z + 2.25, y - 15.15); d = engraved(d, both(both(np.abs((t * 16 % 1) - .5) * .36 - .05, slab(q, .7, 1.1)), x + 3.3), .07, .02); d = screw(d, z, y, x + 3.3, -2.25, 15.15, .42, 0)
        for p in (-11.6, -8.9, 1.5): d = seam(d, z - p, 0 * z - 1, .04, .07)
        t = np.arctan2(x, z + 10.15) / (2 * np.pi); d = engraved(d, both(both(np.abs((t * 18 % 1) - .5) * .27 - .04, slab(y, 19.75, 20.2)), .6 - np.hypot(x, z + 10.15)), .06, .02); d = screw(d, z, y, x + 3.2, -5.2, 15.1, .3)
    return d


def cover(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(-4, 15.75), (2.47, 15.75), (2.47, 19.28), (2.1, 19.5), (0, 19.92), (-4, 20.7)], .15)(ax, y), slab(z, -7.5, -1.1), .1)
    d = either(d, both(circle(x, z, 0, -5.3, .9), slab(y, 19.4, 20.5), .1), .04)
    if fine: d = seam(d, z + 1.9, 0 * z - 1, .045, .08); d = screw(d, z, y, 1.5 - ax, -2.3, 16.5, .3); d = screw(d, x, z, 20.2 - y, 0, -5.3, .5, 0)
    return d


def charger(x, y, z, fine):
    r = np.hypot(y - 7.65, z - 1.5); d = either(both(r - .5, slab(x, -4.42, -2.55), .14), both(r - .17, slab(x, -3, -.7)), .05); return engraved(d, both(bars(x, -4.1, .28, 5, .07), .3 - r), .06, .02) if fine else d


def slider(x, y, z, fine):
    ax = np.abs(x); d = np.minimum(both(both(ax - .52, slab(y, 11.6, 12.12), .1), slab(z, -17.0, -16.0), .1), both(ax - .2, both(slab(y, 11.1, 11.9), slab(z, -17.0, -16.55)))); return engraved(d, both(bars(z, -16.75, .25, 3, .05), 12 - y), .06, .02) if fine else d


def trigger(x, y, z, fine): return both(stroke(z, y, [(-.2, 2.4, .6), (-.25, 1.4, .5), (-.42, .4, .3), (-.42, -.3, .22), (-.1, -1.0, .15), (.18, -1.42, .1)]), np.abs(x) - .42, .1)


def switches(x, y, z, fine):
    d = 9.
    for c in (-5.75, -1.45): d = np.minimum(d, either(circle(z, y, c, 3.8, .6), line(z, y, [(c - .3, 3.8), (c - 1.8, 3.8)], .16), .15)); d = np.minimum(d, circle(z, y, c - 1.15, 3.0, .25))
    d = both(d, slab(x, -2.02, -1.5), .08); d = np.minimum(d, both(stroke(z, y, [(-16.6, 1.2, .35), (-16.7, .5, .35), (-16.2, 0, .28), (-15.6, -.6, .12)]), np.abs(x) - .38, .08))
    return screw(screw(d, z, y, x + 1.6, -5.75, 3.8, .3, 0), z, y, x + 1.6, -1.45, 3.8, .3, 0) if fine else d


HAND = 'Assault_rifle_Hand'
PARTS = [('body', body, HAND, 1.), ('lower', lower, HAND, 1.), ('rear', rear, HAND, .8), ('pad', pad, HAND, .9), ('butt', butt, HAND, .8), ('frame', frame, HAND, .85), ('handle', handle, HAND, .9), ('magazine', magazine, 'Assault_clip', .85), ('barrel', barrel, HAND, .9),
         ('scope', scope, HAND, .95), ('lenses', lenses, HAND, .8), ('mount', mount, HAND, 1.), ('ranger', ranger, HAND, 1.2), ('cover', cover, HAND, 1.35), ('charger', charger, 'Assault_knob', 1.), ('slider', slider, 'Assault_thingy', 1.), ('trigger', trigger, 'Assault_trigger', .9), ('switches', switches, HAND, 1.2)]
BOX = dict(body=((-2.5, -8.4, -43), (2.5, 12.6, 20.7)), lower=((-2.3, 1, -15.9), (2.3, 4.9, 4.6)), rear=((-2.3, -4.8, -40.9), (2.3, 4.4, -24.7)), pad=((-2.5, 2.4, 8), (2.5, 11, 18.5)), butt=((-2.7, -7, -45.4), (2.7, 11.1, -42.3)), frame=((-2, -13.6, -10.4), (2, 2.9, 6.5)),
           handle=((-2, -9.7, -8.2), (2, 1.7, -.4)), magazine=((-1.8, -21.2, -25), (1.8, .3, -13.9)), barrel=((-1.8, 6.9, 18.8), (1.8, 10.5, 35.2)), scope=((-2.8, 13.2, -15.6), (2.8, 18.8, 8.1)), lenses=((-2.4, 13.6, -15.1), (2.4, 18.4, 7)), mount=((-1.8, 9, -10.2), (1.8, 14.1, 6.4)),
           ranger=((-3.9, 12.8, -12.5), (2.4, 20.7, 2.6)), cover=((-2.7, 15.5, -7.7), (2.7, 20.7, -.9)), charger=((-4.6, 7, .8), (-.5, 8.3, 2.2)), slider=((-.7, 10.9, -17.2), (.7, 12.3, -15.8)), trigger=((-.6, -1.7, -1.1), (.6, 3.2, .6)), switches=((-2.2, -.9, -17.6), (.6, 4.7, -.6)))
COUNT = dict(body=(6200, 1000, 240), lower=(700, 130, 40), rear=(600, 120, 40), pad=(260, 60, 20), butt=(500, 100, 30), frame=(1300, 240, 60), handle=(700, 130, 30), magazine=(1700, 280, 60), barrel=(1300, 220, 50), scope=(2600, 420, 110), lenses=(360, 60, 0), mount=(2000, 300, 70),
             ranger=(2700, 420, 80), cover=(700, 130, 40), charger=(300, 50, 0), slider=(200, 40, 0), trigger=(300, 50, 12), switches=(900, 130, 0))
GREEN, PALE, DARK, OPTIC = ((104, 110, 93), (62, 65, 59), 104, 'paint'), ((172, 175, 181), (80, 82, 86), 118, 'plain'), ((46, 47, 54), (42, 43, 48), 96, 'plastic'), ((48, 52, 52), (50, 54, 55), 134, 'steel')
LOOKS = dict(body=GREEN, lower=PALE, rear=PALE, pad=DARK, butt=RUBBER, frame=GREEN, handle=DARK, magazine=((62, 65, 72), (64, 67, 74), 146, 'steel'), barrel=((60, 64, 72), (72, 77, 86), 166, 'ground'), scope=OPTIC, lenses=GLASS, mount=OPTIC, ranger=OPTIC, cover=((26, 28, 29), (34, 36, 38), 138, 'steel'),
             charger=BLACK, slider=BLACK, trigger=((92, 94, 98), (84, 86, 90), 160, 'plain'), switches=((120, 122, 126), (84, 86, 89), 150, 'plain'))


def marks(name, x, y, z, n):
    if name != 'cover': return []
    ink = np.full(x.shape, 9., 'f4')
    for i, t in enumerate(('OFF', 'IR', 'LR', 'ON', 'OFF')):
        v = 18.95 - i * .62; w = both(np.minimum(letters('L' + t, -z, y, t, (5.75 - .22 * (len(t) - 2), v), .62), box(-z, y, x, (6.9, v - .06, -9), (7.2, v + .06, 9), 0)), x + 2); r = both(np.minimum(letters('L' + t, z, y, t, (-6.55, v), .62), box(z, y, x, (-7.2, v - .06, -9), (-6.9, v + .06, 9), 0)), 2 - x); ink = np.minimum(ink, np.minimum(w, r))
    return [(ink, (206, 210, 210), 1.)]


def shade(name, x, y, z):
    if name == 'barrel': return 1 - .92 * (np.hypot(x, y - BORE) < .7) * np.clip((34.6 - z) / .8, 0, 1)
    if name == 'body': lean = z + .75 * (y - 7.2); return 1 - .92 * np.clip(.5 - both(np.minimum(np.hypot(lean + 15.6 + np.clip(np.round((-15.6 - lean) / 2.36), 0, 3) * 2.36, np.maximum(np.abs(y - 7.2) - .62, 0)) * .85 - .36, strip(z, y, 7.68, -11.8, 2.1, .16)), 1.2 - np.abs(x)) / .03, 0, 1)
    if name == 'mount': lean = z - .55 * (y - 11.5); return 1 - .9 * np.clip(.5 - both(np.hypot(lean + 1.45 - np.clip(np.round((lean + 1.45) / 2.1), 0, 2) * 2.1, np.maximum(np.abs(y - 11.5) - .7, 0)) * .9 - .24, 1 - np.abs(x)) / .03, 0, 1)
    return 1.
