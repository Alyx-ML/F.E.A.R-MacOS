"""The submachine gun. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'smg', 1.8
BORE, GAS, LAMP = 9.6, 12.5, 4.42
SHELL = [(-4, 5.2), (1.3, 5.2), (2.5, 7.9), (2.5, 11.75), (1.32, 14.42), (-4, 14.42)]


def rib(z, y, h, a, b, half=.17):
    """the outline of a raised line along the gun with round ends"""
    return np.hypot(np.maximum(slab(z, a, b), 0), y - h) - half


def rivets(d, z, y, w, at, r=.33):
    for u, v in at: d = screw(d, z, y, w, u, v, r)
    return d


def receiver(x, y, z, fine):
    ax = np.abs(x); shell = flat(SHELL, .16)(ax, y)
    d = both(shell, flat([(8.7, 5.2), (8.8, 8.0), (9.95, 11.8), (9.95, 14.42), (-11.7, 14.42), (-11.7, 5.2)], .1)(z, y), .1)
    d = without(d, flat([(-8.1, 16), (-8.1, 13.05), (-2.8, 13.05), (-3.5, 11.75), (4.7, 11.75), (4.7, 16)], .08)(z, y), .05)                  # the open window; the tubes run through it
    d = without(d, both(both(ax - 1.05, 4 - y), slab(z, 5.2, 9.8), .06), .05)
    w = 1 - ax
    d = engraved(d, both(np.abs(z + 8.1) - .06, w), .12, .04)
    if fine:
        d = raised(d, both(rib(z, y, 10.3, -7.7, 6.7), w), .10, .04)
        d = rivets(d, z, y, w, [(9.1, 13.75), (9.1, 11.2), (8.15, 8.55), (-7.4, 11.25), (-7.5, 8.55)])
        d = engraved(d, both(np.abs(x) - 1.6, both(slab(y, 6.2, 13.2), z + 11.6), .1), .06, .04)
    return d


def bars_(x, y, z, fine):
    ax = np.abs(x); d = both(both(slab(ax, .78, 1.32), y - 15.18, .1), both(slab(z, -11.7, 7.5), 14.2 - y), .06); ramp = both(.7071 * (z + y) - .7071 * (7.45 + 15.1), 14.3 - y); d = both(d, ramp, .05)
    floor = both(both(ax - .85, slab(y, 14.35, 14.72)), slab(z, -11.6, 7.7), .05); d = either(d, floor, .06)
    if fine: d = engraved(d, both(bars(z, -10.9, 1.27, 14, .27), 1.12 - ax), .11, .04); d = seam(d, z + 8.1, 14.9 - y, .04, .07)
    return d


def tubes(x, y, z, fine):
    a, b = np.hypot(x, y - BORE) - 1.61, np.hypot(x, y - GAS) - 1.31; body = np.minimum(a, b)
    d = both(either(a, b, .12), slab(z, -9, 29.9), .05)
    if fine:
        for p in (10.35, 10.95, 25.2, 28.9): d = seam(d, z - p, 0 * z - 1, .05, .08)
    return d


def housing(x, y, z, fine):
    ax = np.abs(x)
    d = plate([(5.35, .62), (9.7, 2.9), (8.6, 5.5), (-8.2, 5.5), (-6.9, 2.35), (-4.25, 2.35), (-4.25, 3.95), (3.25, 3.95), (5.2, .8)], .1, z, y, x, 1.85, .14)
    d = both(d, flat([(-4, .4), (1.55, .4), (2.0, 3.0), (1.95, 3.8), (1.35, 5.5), (-4, 5.5)], .12)(ax, y), .08)
    core = both(plate([(5.0, .9), (3.4, 4.2), (-4.5, 4.2), (-4.5, .92), (3.0, .92), (3.4, .92)], .08, z, y, x, .62, .08), z * 0 - 1); d = either(d, core, .06)
    lean = (z - 7.6) * .89 + (y - 1.8) * .456; d = without(d, both(both(ax - 1.07, np.abs(lean) - 2.06, .06), y - 4.6), .05)
    if fine: d = rivets(d, z, y, 1 - ax, [(-6.35, 2.95)]); d = seam(d, flat([(5.9, 1.4), (9.0, 3.05), (8.2, 4.9), (4.2, 4.9)], .15)(z, y), 1.2 - ax, .035, .05)
    return d


def guard(x, y, z, fine):
    d = both(flat([(4.2, 1.2), (4.2, .3), (3.45, -2.2), (-.8, -2.2), (-2.9, -1.05), (-2.9, .9)], .28)(z, y), np.abs(x) - .3, .1)
    return without(d, flat([(3.35, .75), (2.85, -1.78), (-.55, -1.78), (-2.5, -.65), (-2.5, .75)], .25)(z, y), .08)


def selector(x, y, z, fine):
    ax = np.abs(x)
    p = flat([(-.4, 2.45), (-.75, 1.9), (-1.35, 1.68), (-1.95, 1.9), (-2.55, 2.75), (-3.6, 3.18), (-3.5, 3.6), (-2.4, 3.25), (-1.4, 3.35), (-.75, 3.05)], .2)(z, y)
    d = both(p, slab(ax, .5, 1.62), .12)
    if fine: d = engraved(d, both(np.abs(circle(z, y, -1.45, 2.55, .42)) - .04, 1 - ax), .06, .02); d = engraved(d, both(bars((z + 2.5) * .93 - (y - 3.2) * .37, -.85, .2, 4, .045), 1 - ax), .05, .02)
    return d


def trigger(x, y, z, fine):
    d = both(stroke(z, y, [(-.4, 1.6, .5), (-.45, .6, .48), (-.6, 0, .4), (-.2, -.65, .28), (.25, -1.35, .15)]), np.abs(x) - .27, .1)
    return engraved(d, both(bars(x, -.14, .14, 3, .03), slab(y, -1.1, .3)), .03, .012) if fine else d


GRIP = [(-2.0, .95), (-2.75, -.95), (-3.25, -2.15, .6), (-4.0, -3.15, .5), (-4.25, -4.5, .6), (-4.95, -5.35, .5), (-5.3, -6.9, .6), (-6.05, -8.1, .5), (-5.9, -8.9), (-6.05, -9.4), (-11.15, -5.45), (-8.05, .1, .9), (-7.2, .55), (-6.85, 1.2), (-6.8, 2.5), (-3, 2.5)]


def grip(x, y, z, fine):
    ax = np.abs(x); d = both(flat(GRIP, .18)(z, y), ax - 1.68, .75); neck = both(d, both(ax - 1.62, 0 * y - 1)); d = both(neck, ax - 1.25 - np.maximum(0, .55 - y) * 1.1, .2)
    if fine:
        a, b = y * .87 + z * .5, z * .87 - y * .5; panel = flat([(-3.9, -1.6), (-5.3, -5.2), (-6.4, -7.9), (-10.2, -5.0), (-7.8, -.9), (-6.6, -.4), (-4.6, -.6)], .6)(z, y)
        d = seam(d, panel, .8 - ax, .03, .05); d = grain(d, both(panel + .15, .8 - ax), a, b, .30, .030)
    return d


def magazine(x, y, z, fine):
    cz, cy, R = 40.6, 22.45, 38.83; r, t = np.hypot(z - cz, y - cy) - R, np.arctan2(y - cy, z - cz); s = -(t + 2.3876) * R; ax = np.abs(x)
    d = both(both(ax - .99, np.abs(r) - 2.0, .18), slab(s, -7.7, 11.2), .06)
    d = engraved(d, both(slab(s, -7.0, -6.75), 0 * x - 1), .06, .03)
    d = raised(d, both(rib(s, r, -.86, -5.0, 9.5, .24), .5 - ax), .11, .05); d = raised(d, both(rib(s, np.abs(r), 1.55, -5.8, 10, .14), .5 - ax), .08, .04)
    if fine: d = engraved(d, both(np.hypot(r - .75, s + 5.9) - .2, .6 - ax), .14, .04); d = raised(d, both(both(ax - .22, slab(s, -5.6, 9), .1), 1.5 - np.abs(r)), .08, .03)
    return d


def handguard(x, y, z, fine):
    ax = np.abs(x); shell = flat(SHELL, .16)(ax, y)
    d = both(shell, flat([(12.4, 14.42), (17.3, 14.42), (17.85, 13.1), (24.4, 13.1), (24.4, 5.2), (11.2, 5.2), (11.2, 7.9), (12.4, 11.7)], .1)(z, y), .1)
    d = without(d, np.minimum(np.hypot(x, y - BORE) - 1.63, np.hypot(x, y - GAS) - 1.33), .03)
    d = engraved(d, both(flat([(11.55, 5.45), (19.85, 5.45), (19.85, 7.75), (11.55, 7.75)], .55)(z, y), .6 - ax), .12, .06)
    if fine:
        w = 1 - ax; d = raised(d, both(rib(z, y, 10.4, 13.8, 21.9), w), .10, .04); d = engraved(d, both(np.abs(flat([(13.2, 12.6), (16.9, 12.6), (16.4, 13.9), (13.2, 13.9)], .3)(z, y)) - .035, w), .06, .025)
        d = rivets(d, z, y, w, [(16.95, 13.85), (13.0, 13.85), (23.75, 12.55), (23.75, 11.25), (23.75, 8.55), (12.95, 11.25)]); d = grain(d, both(flat([(11.55, 5.45), (19.85, 5.45), (19.85, 7.75), (11.55, 7.75)], .55)(z, y) + .25, .6 - ax), z, y, .34, .035)
    return d


def mount(x, y, z, fine):
    r = np.hypot(x, y - LAMP)
    d = both(either(r - 1.4, both(np.abs(x) - 1.3, slab(y, LAMP, 5.6), .1), .1), both(z - 28.25, .707 * (22.3 - z) + .707 * (3.0 - y) + .0, .1), .1)
    if fine: d = seam(d, z - 24.5, 0 * z - 1, .045, .07); d = seam(d, z - 27.6, 0 * z - 1, .035, .06); d = screw(d, z, y, .7 - np.abs(x), 26.2, LAMP, .4)
    return d


def lamp(x, y, z, fine):
    r = np.hypot(x, y - LAMP); d = either(both(r - .92, slab(z, 28, 30.2), .05), both(r - 1.4, slab(z, 29.9, 31.95), .14), .04); d = without(d, both(r - 1.08, 31.5 - z), .04)
    if fine:
        t = np.arctan2(x, y - LAMP); d = engraved(d, both(both(np.abs(((t / (2 * np.pi) * 24) % 1) - .5) * .36 - .05, slab(z, 30.3, 31.35), .03), .9 - r), .06, .02); d = engraved(d, both(bars(z, 28.6, .35, 4, .08), 0 * z - 1), .06, .03)
    return d


def lens(x, y, z, fine): return both(np.hypot(x, y - LAMP) - 1.1, both(np.sqrt(x * x + (y - LAMP) ** 2 + (z - 27.) ** 2) - 4.62, 31.1 - z), .02)


def front(x, y, z, fine):
    # a plate that follows both tubes, with the ring of the sight on it
    a, b = np.hypot(x, y - BORE) - 2.02, np.hypot(x, y - 12.35) - 1.68; body = either(either(a, b, .25), both(np.abs(x) - .68, slab(y, 13, 14.9)), .25)
    ring = circle(x, y, 0, 15.87, 1.4); d = both(either(body, ring, .2), slab(z, 29.75, 31.3), .08)
    d = both(d, (z - 31.3) * .93 + (y - 14.7) * .22, .1)                                             # the ring leans back
    d = without(d, circle(x, y, 0, 15.87, .84), .08); post = both(both(np.abs(x) - .09, slab(y, 14.9, 15.95)), slab(z, 30.0, 30.6), .02); d = np.minimum(d, post)
    if fine: d = engraved(d, both(np.abs(circle(x, y, 0, 15.87, 1.12)) - .03, 30 - z), .04, .015); d = screw(d, z, y, .8 - np.abs(x), 30.5, 12.35, .3); d = seam(d, z - 30.5, y - 14.2, .04, .06)
    return d


def barrel(x, y, z, fine):
    r = np.hypot(x, y - BORE); cone = np.interp(z, [31.2, 31.4, 32.7], [.95, .95, 1.18]).astype('f4'); d = both(r - cone, slab(z, 30, 35.65), .1); d = without(d, both(r - .52 - np.maximum(0, z - 35.3) * .7, 31.5 - z), .03)
    if fine: d = seam(d, z - 32.75, 0 * z - 1, .04, .07); d = seam(d, z - 35.0, 0 * z - 1, .035, .05)
    return d


def sight(x, y, z, fine):
    ax = np.abs(x); base = box(x, y, z, (-1.66, 14.7, 2.65), (1.66, 16.42, 5.4), .12); base = without(base, both(ax - 1.3, y - 15.2), .04)
    disc = both(either(both(ax - 1.66, slab(y, 15.5, 16.85)), circle(x, y, 0, 16.85, 1.66)), slab(z, 4.82, 5.4), .07); d = either(base, disc, .05)
    d = without(d, both(either(both(ax - 1.38, slab(y, 16.5, 16.95)), both(circle(x, y, 0, 16.95, 1.38), 16.9 - y)), 0 * z - 1, 0), .06)
    if fine:
        d = seam(d, flat([(2.95, 15.0), (4.5, 15.0), (4.5, 16.1), (2.95, 16.1)], .15)(z, y), 1.2 - ax, .035, .05); d = screw(d, z, y, 1.2 - ax, 3.72, 15.55, .3); d = engraved(d, both(both(bars(x, -.9, .3, 7, .06), 16.2 - y), slab(z, 2.9, 4.4)), .05, .02)
    return d


def stock(x, y, z, fine):
    ax = np.abs(x); post = both(either(np.hypot(x, y - 9.85) - 1.2, both(ax - 1.18, slab(y, 8.1, 11.62), .35), .1), slab(z, -13.6, -11.5), .05)
    half = np.interp(y, [1.4, 2.0, 3.6, 7.9, 11.7], [1.72, 1.8, 2.0, 1.5, 1.5]).astype('f4')
    pad = both(flat([(-13.25, 11.7), (-14.2, 11.7), (-14.38, 3.7), (-15.0, 1.4), (-14.3, 1.35), (-13.3, 3.75)], .14)(z, y), ax - half, .16); d = either(post, pad, .1)
    if fine: d = engraved(d, both(both(bars(y, 2.3, .42, 22, .07), ax - 1.2, .04), z + 13.9), .07, .03); d = seam(d, ax - 1.32, z + 13.9, .03, .05); d = seam(d, z + 12.7, 0 * z - 1, .04, .06)
    return d


HAND, CLIP = 'Hand_attach_Jnt', 'Clip_Jnt'
PARTS = [('receiver', receiver, HAND, 1.15), ('bars', bars_, HAND, 1.05), ('tubes', tubes, HAND, .85), ('housing', housing, HAND, 1.), ('guard', guard, HAND, .7), ('selector', selector, HAND, 1.3), ('trigger', trigger, HAND, .8),
         ('grip', grip, HAND, .75), ('magazine', magazine, CLIP, .8), ('handguard', handguard, HAND, 1.), ('mount', mount, HAND, .75), ('lamp', lamp, HAND, .85), ('lens', lens, HAND, .7), ('front', front, HAND, 1.), ('barrel', barrel, HAND, .9),
         ('sight', sight, HAND, 1.5), ('stock', stock, HAND, 1.1)]
BOX = dict(receiver=((-2.7, 5, -11.9), (2.7, 14.6, 10.15)), bars=((-1.5, 14.1, -11.9), (1.5, 15.4, 8.1)), tubes=((-1.8, 7.8, -9.2), (1.8, 14, 30.1)), housing=((-2.2, .2, -8.4), (2.2, 5.7, 9.9)), guard=((-.5, -2.4, -3.1), (.5, 1.1, 4.4)),
           selector=((-1.8, 1.5, -3.8), (1.8, 3.8, -.2)), trigger=((-.45, -1.7, -1.2), (.45, 2.2, .6)), grip=((-1.9, -9.6, -11.3), (1.9, 2.7, -1.8)), magazine=((-1.2, -11.2, 3.0), (1.2, 7, 19.6)),
           handguard=((-2.7, 5, 11), (2.7, 14.6, 24.6)), mount=((-1.6, 2.8, 20), (1.6, 5.9, 28.4)), lamp=((-1.6, 2.8, 27.8), (1.6, 6, 32.1)), lens=((-1.3, 3.1, 31), (1.3, 5.7, 31.8)), front=((-2.2, 7.4, 29.6), (2.2, 17.4, 31.5)),
           barrel=((-1.4, 8.2, 29.8), (1.4, 11, 35.8)), sight=((-1.85, 14.5, 2.5), (1.85, 18.7, 5.6)), stock=((-2.2, 1.2, -15.2), (2.2, 11.9, -11.3)))
COUNT = dict(receiver=(5200, 800, 170), bars=(900, 200, 50), tubes=(1700, 260, 60), housing=(2400, 420, 110), guard=(600, 120, 30), selector=(900, 130, 0), trigger=(420, 70, 16), grip=(1900, 320, 70), magazine=(1700, 260, 60),
             handguard=(3600, 620, 130), mount=(600, 110, 30), lamp=(1100, 180, 40), lens=(160, 30, 0), front=(1900, 280, 70), barrel=(900, 150, 40), sight=(1300, 240, 50), stock=(1300, 220, 60))
GREY = ((60, 62, 66), (68, 70, 76), 158, 'ground')
LOOKS = dict(receiver=GREY, bars=GREY, tubes=BLUED, housing=GREY, guard=BLACK, selector=BLACK, trigger=BLACK, grip=PLASTIC, magazine=((56, 58, 62), (62, 64, 69), 152, 'steel'), handguard=GREY, mount=GREY, lamp=GREY, lens=GLASS, front=BLUED,
             barrel=((66, 68, 73), (76, 79, 85), 168, 'ground'), sight=GREY, stock=((38, 39, 41), (40, 41, 43), 110, 'steel'))


def marks(name, x, y, z, n): return []


def shade(name, x, y, z): return 1 - .92 * (np.hypot(x, y - BORE) < .7) * np.clip((35.7 - z) / .5, 0, 1) if name == 'barrel' else 1.
