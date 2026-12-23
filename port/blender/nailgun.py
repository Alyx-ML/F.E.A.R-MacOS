"""The nail gun. solid.py makes the mesh and the maps from what is here."""
import numpy as np
from solid import *

NAME, SCALE = 'nailgun', 1.9
BORE = 10.45
SLOPE = np.array([5.3, -3.3]) / np.hypot(5.3, 3.3)                              # the collar's back leans; the counter's screen lies in it


def receiver(x, y, z, fine):
    ax = np.abs(x); half = np.interp(y, [1.6, 9.4, 11.9, 12.6], [2.8, 2.8, 1.98, 1.75]).astype('f4')
    d = both(flat([(-11.25, 1.6), (-11.25, 7.0), (-9.95, 9.3), (-9.3, 9.35), (-7.3, 12.4), (-1.35, 12.4), (-1.0, 11.92), (7.5, 11.92), (7.9, 12.6), (14, 12.6), (14, 1.6)], .1)(z, y), (ax - half) * .95, .16)
    d = without(d, both(both(ax - .82, 11.55 - y, .1), slab(z, -7.6, -1.35), .1), .06); tab = both(flat([(-9.5, 9.0), (-12.0, 7.22), (-13.0, 7.22), (-13.5, 6.4), (-9.5, 5)], .1)(z, y), ax - 1.2, .12); d = either(d, tab, .08)
    if fine:
        w = 1.4 - ax; d = engraved(d, both(both(bars((z + 5.3) * .87 - (y - 11.2) * .5, -1.35, .75, 5, .15), slab(y, 10.6, 11.9), .1), w), .26, .05); d = engraved(d, both(strip(z, y, 8.2, 2.1, 9.7, .32), w), .12, .05)
        d = raised(d, both(flat([(-7.6, 5.3), (.7, 5.3), (.2, 4.4), (-6.7, 4.4), (-8.0, 2.5), (-9.0, 2.5)], .15)(z, y), w), .08, .04); d = screw(d, z, y, w, -9.4, 2.75, .36); d = screw(d, z, y, w, -7.2, 2.75, .36); d = screw(d, z, y, w, -8.6, 7.6, .42)
        d = seam(d, line(z, y, [(-11, 9.35), (-3.2, 9.35), (-2.2, 8.9), (12, 8.9)], 0), w, .05, .09); d = seam(d, z + 1.7, both(w, 5 - y), .05, .09); d = seam(d, flat([(8.2, 14), (12.4, 14), (12.4, 0), (8.2, 0)], .1)(z, y), both(ax - 1.3, 12.2 - y), .05, .08)
    return d


def forend(x, y, z, fine):
    ax = np.abs(x); up = both(flat([(10.85, 9.42), (11.75, 6.2), (42.2, 6.2), (42.2, 9.42)], .1)(z, y), ax - 3.62, .16)
    low = both(flat([(11.7, 6.4), (16.6, 2.2), (40.1, 2.2), (42.0, 4.9), (42.0, 6.4)], .1)(z, y), flat([(-4, 2.2), (1.7, 2.2), (2.2, 3.35), (2.62, 4.35), (2.62, 7), (-4, 7)], .12)(ax, y), .12); d = either(up, low, .06)
    collar = both(flat([(10.85, 9.4), (14.25, 14.75), (19.4, 14.75), (19.4, 13.4), (18.2, 12.6), (18.2, 8), (10.85, 8)], .12)(z, y), ax - 3.64, .16); d = either(d, collar, .04)
    back = (z - 10.85) * SLOPE[0] + (y - 9.4) * SLOPE[1]; d = without(d, both(both(ax - 2.92, slab(y, 12.62, 14.42), .05), back - .42), .06)
    if fine:
        w = 1.6 - ax; cut = np.minimum.reduce([strip(z, y, h, a, b, .2) for h, a, b in ((8.5, 26.7, 30.9), (8.5, 31.7, 35.8), (8.5, 36.7, 40.8), (7.4, 26.7, 30.9), (7.4, 31.7, 35.8))]); d = engraved(d, both(cut, w), .26, .05); cut = np.minimum(strip(z, y, 5.3, 19, 40.5, .2), strip(z, y, 3.0, 19, 39.4, .2)); d = engraved(d, both(cut, w), .26, .05)
        for u, v in ((12.9, 8.6), (20.0, 7.4), (39.1, 7.4), (41.3, 7.2), (17.4, 13.6), (15.0, 13.6)): d = screw(d, z, y, w, u, v, .34)
        d = seam(d, flat([(12.3, 9.4), (14.7, 13.0), (17.4, 12.4), (17.4, 9.4)], .2)(z, y), both(w, 8 - y), .05, .09); d = seam(d, z - 24.2, both(2 - ax, 6 - y), .05, .09); d = engraved(d, both(both(ax - 2.4, slab(z, 15.2, 18.4), .2), 14.2 - y), .1, .05)
    return d


def drum(x, y, z, fine):
    ax = np.abs(x); r = np.hypot(x, y - BORE); d = both(r - 3.06, slab(z, 17.8, 36.5), .08)
    t = np.arctan2(x, y - BORE) / (2 * np.pi)
    for p in np.arange(8): d = engraved(d, both(np.abs(z - 19.9 - p * 2.25) - .14, 0 * z - 1), .12, .05)
    if fine: d = engraved(d, both(both(np.abs((t * 10 % 1) - .5) * 1.92 - .07, np.abs(np.abs((z - 19.9) / 2.25 % 1 - .5) - 0) * 2.25 - .78, .05), 2.2 - r), .06, .03)
    return d


def front(x, y, z, fine):
    ax = np.abs(x); r = np.hypot(x, y - BORE); d = both(r - 3.1, slab(z, 36.4, 42.2), .12)
    post = both(flat([(36.6, 13.0), (36.7, 13.55), (40.65, 15.8), (42.2, 15.8), (42.2, 11.0), (39, 11)], .08)(z, y), slab(ax, 1.98, 2.62), .08); post = without(post, both(flat([(37.6, 13.62), (39.3, 13.62), (41.4, 14.8), (41.5, 15.3), (40.5, 15.3)], .06)(z, y), 13.55 - y), .04); d = either(d, post, .08)
    blade = both(flat([(39.1, 13.2), (39.1, 13.75), (41.7, 14.95), (42.2, 14.95), (42.2, 13)], .08)(z, y), ax - .3, .06); d = either(d, blade, .08)
    if fine:
        d = seam(d, z - 37.2, 0 * z - 1, .05, .09); cut = np.minimum(strip(z, y, 11.7, 38.0, 41.2, .22), strip(z, y, 10.4, 38.0, 41.2, .22)); d = engraved(d, both(cut, 1.8 - ax), .14, .05); d = engraved(d, both(np.abs(r - 1.9) - .08, 42 - z), .12, .04)
        for a in (.8, 2.35, 3.93, 5.5): d = screw(d, x, y, 42 - z, 2.45 * np.cos(a), BORE + 2.45 * np.sin(a), .28)
    return d


def barrel(x, y, z, fine):
    r = np.hypot(x, y - BORE); d = both(r - 1.26, slab(z, 41.8, 43.5), .1); d = without(d, both(r - .7 - np.maximum(0, z - 43.2) * .5, 42 - z), .04); return seam(d, z - 42.9, 0 * z - 1, .04, .07) if fine else d


def well(x, y, z, fine):
    ax = np.abs(x); tilt = y + .0675 * (z - 1.7) * -1
    d = both(flat([(3.65, 6.25), (14.3, 6.25), (14.2, 3.85), (16.7, 3.2), (17.42, -5.2), (1.85, -6.3), (1.9, .9), (4.1, 2.0), (4.1, 3.3)], .12)(z, y), ax - 3.02, .2); lip = both(flat([(17.42, -4.72), (17.85, -4.92), (17.95, -5.7), (1.7, -6.82), (1.6, -6.0), (2.0, -5.75)], .1)(z, y), ax - 3.42, .16); d = either(d, lip, .06)
    lug = both(flat([(4.2, 3.32), (4.15, 2.0), (2.4, .95), (.7, 1.3), (.6, 2.8), (1.8, 3.3)], .15)(z, y), ax - 3.02, .16); d = either(d, lug, .08); d = without(d, both(both(ax - 2.62, y + 4), (z - 17.4) * .99), .05)
    if fine:
        w = 1.8 - ax; lean = z - .085 * (y - 6) * -1; d = engraved(d, both(both(slab(lean, 4.6, 8.6), slab(y - .0675 * (z - 9), -4.6, 5.4), .2), w), .10, .06); d = engraved(d, both(both(slab(lean, 9.4, 13.6), slab(y - .0675 * (z - 9), -4.6, 5.4), .2), w), .10, .06); d = engraved(d, both(both(slab(lean, 14.5, 16.2), slab(y - .0675 * (z - 9), -4.6, 2.6), .2), w), .10, .06)
        d = screw(d, z, y, w, 2.4, 2.2, .5); d = engraved(d, both(flat([(5.0, -2.9), (7.4, -2.75), (7.4, -3.9), (5.0, -4.05)], .1)(z, y), w), .05, .03); d = screw(d, z, y, w, 15.4, -.6, .3)
    return d


def magazine(x, y, z, fine):
    ax = np.abs(x); lean = z + .134 * (y + 4); d = both(flat([(5.0, -20.1), (2.95, -4.1), (3.0, -2.6), (15.9, -2.4), (16.0, -3.1), (18.15, -19.2)], .1)(z, y), ax - 2.6, .2); foot = both(flat([(4.7, -20.72), (4.62, -19.9), (18.5, -18.7), (18.62, -19.75)], .1)(z, y), ax - 2.98, .16); d = either(d, foot, .05)
    if fine:
        w = 1.6 - ax; h = y - .0765 * (z - 11.6); box_ = lambda a, b: both(slab(lean, a, b), slab(h, -18.3, -7.2), .25)
        for a, b in ((3.7, 7.1), (7.9, 13.9), (14.7, 15.6)): d = engraved(d, both(box_(a, b), w), .11, .06)
        d = raised(d, both(both(np.abs(lean - 10.9) - .16, slab(h, -17.8, -7.6), .1), w), .06, .03); d = screw(d, z, y, w, 6.2, -19.0, .3)
    return d


def foregrip(x, y, z, fine):
    r = np.hypot(x, z - 29.35); d = turned(r, y, [(-8.0, 2.0), (-7.8, 2.08), (-.2, 2.08), (.85, 1.66), (1.75, 2.08), (2.9, 2.08)])
    if fine:
        t = np.arctan2(x, z - 29.35) / (2 * np.pi); d = engraved(d, both(bars(y, -6.9, .75, 9, .13), 1.2 - r), .10, .05); d = engraved(d, both(both(np.abs((t * 12 % 1) - .5) * 1.09 - .06, slab(y, -6.6, -1.2)), 1.2 - r), .05, .02); d = seam(d, y + 7.5, 1.2 - r, .04, .08)
    return d


def handle(x, y, z, fine):
    ax = np.abs(x); p = flat([(-2.4, 1.9), (-3.1, -.5), (-3.6, -1.8), (-4.2, -2.7), (-4.0, -3.7), (-4.7, -4.5), (-4.6, -5.8), (-5.4, -6.7), (-5.0, -7.7), (-5.3, -8.7), (-10.3, -6.7), (-10.4, -5.7), (-9.7, -4.1), (-7.4, -.7), (-7.3, 1.9)], .22)(z, y); d = both(p, ax - 1.22, .5)
    if fine: a = (y + 4) * .9 - (z + 6) * .4; d = engraved(d, both(both(bars(a, -2.9, .62, 11, .1), p + .35, .05), .6 - ax), .08, .04); d = seam(d, y + 6.6 - (z + 5) * -.4, .6 - ax, .05, .08)
    return d


def strut(x, y, z, fine): d = both(line(z, y, [(-9.6, -5.05), (-15.6, -1.4)], .9), np.abs(x) - 1.14, .16); return engraved(d, both(line(z, y, [(-10.8, -4.3), (-13.4, -2.7)], .25), .8 - np.abs(x)), .12, .05) if fine else d


def guard(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(2.2, 1.7), (2.2, -3.25), (1.9, -3.25), (-1.6, -2.62), (-3.7, -1.85), (-3.3, 1.7)], .15)(z, y), ax - 1.05, .16); return without(d, flat([(.7, -2.3), (1.42, 1.55), (-2.4, 1.55), (-3.1, -.5), (-1.3, -1.9)], .15)(z, y), .08)


def trigger(x, y, z, fine): return both(stroke(z, y, [(-.75, 1.9, .55), (-.95, 1.1, .35), (-1.4, .3, .26), (-1.45, -.1, .2), (-1.05, -.95, .1)]), np.abs(x) - .28, .08)


DARK = [(-23.2, 9), (-24.1, 6.6), (-25.9, 4.0), (-32.0, 1.4), (-34.35, -6.4), (-34.5, -9), (-36.6, -9), (-36.6, 9)]
STOCK = [(-11.2, 1.65), (-11.2, 6.75), (-23.7, 6.75), (-25.9, 8.3), (-36.4, 8.0), (-36.4, 3), (-36.0, .2), (-36.4, -4), (-37.4, -8.2), (-35.9, -8.2), (-34.0, -7.4), (-18.5, -6.8)]


def stock_side(x, y): return np.abs(x) - np.interp(y, [-6.8, -6.3, 1.5, 6.4, 6.8], [2.2, 2.8, 3.0, 2.82, 2.4]).astype('f4')


def stock(x, y, z, fine):
    ax = np.abs(x); d = both(both(flat(STOCK, .2)(z, y), stock_side(x, y), .3), -flat(DARK, .3)(z, y) + .02, .08)
    if fine:
        w = 1.4 - ax; d = screw(d, z, y, w, -12.95, 5.5, .62, 0); lo = np.where(x < 0, -z, z); a = np.where(x < 0, 22.85, -31.0); fr = both(slab(z, -31.05, -22.8), slab(y, -3.8, -.22), .4); d = engraved(d, both(np.abs(fr + .15) - .09, w), .06, .03); d = engraved(d, both(logo(x, y, z), w), .06, .03)
        d = seam(d, flat([(-12.0, 6.0), (-23.4, 6.0), (-25.2, 3.3), (-31.2, .7), (-33.2, -6.2), (-18.9, -5.9), (-12.0, 1.8)], .4)(z, y), w, .04, .05)
    return d


def logo(x, y, z):
    k = .84; return np.where(x < 0, letters('logo', -z * k, y, 'NGD-7', (23.6 * k, -2.0), 2.72), letters('logo', z * k, y, 'NGD-7', (-30.25 * k, -2.0), 2.72))


def cheek(x, y, z, fine):
    ax = np.abs(x); half = np.interp(y, [-8.2, -6.8, -3.6, 1.4, 3.8, 6.8, 8.3], [3.0, 3.45, 2.95, 2.95, 2.98, 3.6, 3.1]).astype('f4'); d = both(both(flat(STOCK, .2)(z, y), ax - half, .35), flat(DARK, .3)(z, y) + .02, .1)
    if fine: d = grain(d, both(flat(DARK, .3)(z, y) + .45, 1.4 - ax), z, y, .34, .03); d = engraved(d, both(np.minimum.reduce([circle(z, y, -33.6 - i * .35, -.4 - i * 1.9, .2) for i in range(4)]), 1.4 - ax), .12, .05)
    return d


def butt(x, y, z, fine):
    ax = np.abs(x); d = both(flat([(-36.3, 6.7), (-37.4, 6.7), (-38.0, 6.3), (-36.9, .2), (-38.85, -7.8), (-37.5, -8.2), (-36.3, -8.2), (-35.6, -4), (-35.6, 1)], .15)(z, y), ax - 2.82, .25); return engraved(d, both(both(bars(y, -7.0, .7, 19, .14), ax - 2.3, .08), z + 36.6), .12, .05) if fine else d


HAND, MAG = 'nailgun_offset', 'nailgun_magazine'
PARTS = [('receiver', receiver, HAND, 1.1), ('forend', forend, HAND, .95), ('drum', drum, HAND, .85), ('front', front, HAND, .95), ('barrel', barrel, HAND, .8), ('well', well, HAND, .95), ('magazine', magazine, MAG, .7), ('foregrip', foregrip, HAND, .7), ('handle', handle, HAND, .9), ('strut', strut, HAND, .7), ('guard', guard, HAND, .8),
         ('trigger', trigger, HAND, .9), ('stock', stock, HAND, .8), ('cheek', cheek, HAND, .7), ('butt', butt, HAND, .7)]
BOX = dict(receiver=((-3, 1.4, -13.7), (3, 12.8, 14.2)), forend=((-3.8, 2, 10.6), (3.8, 15, 42.4)), drum=((-3.3, 7.2, 17.6), (3.3, 13.7, 36.7)), front=((-3.3, 7.2, 36.2), (3.3, 16, 42.4)), barrel=((-1.5, 9, 41.6), (1.5, 11.9, 43.7)), well=((-3.7, -7.1, .3), (3.7, 6.5, 18.2)), magazine=((-3.2, -21, 2.6), (3.2, -2.1, 18.9)),
           foregrip=((-2.3, -8.2, 27), (2.3, 3.1, 31.7)), handle=((-1.4, -9, -10.7), (1.4, 2.2, -2.1)), strut=((-1.3, -6.2, -16.8), (1.3, -.2, -8.4)), guard=((-1.3, -3.5, -4), (1.3, 1.9, 2.4)), trigger=((-.5, -1.3, -1.9), (.5, 2.7, 0)), stock=((-3.2, -8.5, -37.6), (3.2, 8.5, -11)), cheek=((-3.8, -8.5, -37.7), (3.8, 8.6, -22.9)), butt=((-3, -8.5, -39.1), (3, 7, -35.4)))
COUNT = dict(receiver=(2600, 460, 120), forend=(3300, 600, 150), drum=(2400, 300, 70), front=(2200, 360, 80), barrel=(500, 90, 24), well=(1700, 320, 80), magazine=(1100, 220, 60), foregrip=(1300, 220, 50), handle=(1300, 230, 50), strut=(260, 50, 14), guard=(600, 110, 24), trigger=(300, 50, 10), stock=(800, 160, 50), cheek=(1300, 260, 70), butt=(500, 100, 26))
BODY, DEEP = ((90, 86, 84), (74, 72, 72), 150, 'ground'), ((60, 57, 55), (58, 56, 56), 146, 'steel')
LOOKS = dict(receiver=BODY, forend=BODY, drum=((64, 57, 52), (60, 55, 52), 134, 'ground'), front=((70, 67, 66), (68, 66, 67), 154, 'ground'), barrel=BLUED, well=((62, 66, 68), (64, 67, 70), 146, 'steel'), magazine=((56, 60, 62), (58, 62, 65), 142, 'steel'), foregrip=((58, 50, 46), (40, 37, 36), 84, 'plastic'),
             handle=((56, 49, 46), (40, 37, 36), 84, 'plastic'), strut=DEEP, guard=DEEP, trigger=BLACK, stock=((92, 98, 104), (56, 59, 63), 116, 'plastic'), cheek=((54, 55, 66), (36, 37, 44), 80, 'plastic'), butt=((66, 69, 74), (46, 48, 52), 90, 'plastic'))


def marks(name, x, y, z, n):
    if name != 'stock': return []
    fr = both(slab(z, -31.05, -22.8), slab(y, -3.8, -.22), .4); return [(both(np.minimum(logo(x, y, z) - .05, np.abs(fr + .15) - .11), 1.4 - np.abs(x)), (214, 220, 222), .96), (circle(z, y, -12.95, 5.5, .8), (176, 180, 182), .9)]


def shade(name, x, y, z): return 1 - .92 * (np.hypot(x, y - BORE) < .76) * np.clip((43.3 - z) / .5, 0, 1) if name == 'barrel' else 1.
