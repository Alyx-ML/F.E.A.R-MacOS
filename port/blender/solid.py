"""Weapons made from scratch, in the place and the size of the game's: so the hands and the animations fit. Every part of a weapon is a
function that gives the distance to its surface, with rounded edges, grooves and engravings. The mesh and the maps both come from these
functions, so what is finer than the mesh is exact in the maps. Nothing here is of the game's own artwork.

    python3 solid.py shapes <folder> <weapon> [parts]     the surfaces, very fine
    blender -b -P solid.py -- <folder> <weapons>          the same with few triangles
    python3 solid.py mesh <folder> <weapons>              places on the texture, tangent frames: <weapon>.npz, which make.py uses

A weapon is a file next to this one: pistol.py, smg.py and so on. It says what the parts are, which joints they hang on (PARTS), where they are
(BOX), how many triangles they get (COUNT) and what they are made of (LOOKS). x is to the right, y up, z towards the muzzle."""
import os, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))


# ---------------------------------------------------------------- shapes: negative inside
def both(a, b, r=0.):
    """what is in both, the edge between them rounded"""
    if np.ndim(r) == 0 and not r: return np.maximum(a, b)
    return np.minimum(np.maximum(a, b), -r) + np.hypot(np.maximum(a + r, 0), np.maximum(b + r, 0))


def either(a, b, r=0.): return -both(-a, -b, r)
def without(a, b, r=0.): return both(a, -b, r)
def slab(v, a, b): return np.abs(v - (a + b) / 2) - (b - a) / 2


def engraved(d, region, depth, r=.02):
    """cut `depth` deep where region is negative; d is the distance to the surface that is cut"""
    return both(d, -both(region, -(d + depth), r), r)


def groove(d, region, depth, soft=.1):
    """a groove or slot with sloping sides, `soft` wide: clean in the maps where upright walls would break into dots"""
    t = np.clip(.5 - region / soft, 0, 1); return d + depth * t * t * (3 - 2 * t)


def raised(d, region, high, r=.02):
    """stand `high` out where region is negative"""
    return either(d, both(region, d - high, r), r)


def rounded(points, r):
    """the outline with arcs for corners; a third number of a point is its own radius"""
    out = []; n = len(points)
    for i in range(n):
        a, p, b = (np.array(points[(i + k) % n][:2], float) for k in (-1, 0, 1)); q = points[i][2] if len(points[i]) > 2 else r
        u, v = a - p, b - p; lu, lv = np.linalg.norm(u), np.linalg.norm(v); u /= lu; v /= lv
        half = np.arccos(np.clip(u @ v, -1, 1)) / 2
        if q <= 0 or half > 1.55 or half < .02: out.append(p); continue
        t = min(q / np.tan(half), .49 * lu, .49 * lv); q = t * np.tan(half)
        c = p + (u + v) / np.linalg.norm(u + v) * q / np.sin(half); s, e = p + u * t - c, p + v * t - c
        turn = np.arctan2(s[0] * e[1] - s[1] * e[0], s @ e); k = max(2, int(abs(turn) / (.09 if q < 2 else .03)))
        for j in range(k + 1):
            w = turn * j / k; out.append(c + (s[0] * np.cos(w) - s[1] * np.sin(w), s[0] * np.sin(w) + s[1] * np.cos(w)))
    return np.array(out)


class Outline:
    """the exact distance to an outline, kept on a grid"""
    def __init__(self, points, r=0., reach=1.6):
        from scipy.ndimage import spline_filter
        p = rounded(points, r); self.STEP = max(.025, np.ptp(p, 0).max() / 1800); self.lo = p.min(0) - reach; n = np.ceil((p.max(0) + reach - self.lo) / self.STEP).astype(int) + 1
        u, v = np.meshgrid(self.lo[0] + np.arange(n[0]) * self.STEP, self.lo[1] + np.arange(n[1]) * self.STEP, indexing='ij')
        d = np.full(u.shape, 1e9); s = np.ones(u.shape)
        for i in range(len(p)):
            a, b = p[i - 1], p[i]; e = b - a; wu, wv = u - a[0], v - a[1]
            t = np.clip((wu * e[0] + wv * e[1]) / (e @ e + 1e-20), 0, 1); d = np.minimum(d, (wu - e[0] * t) ** 2 + (wv - e[1] * t) ** 2)
            c1, c2, c3 = v >= a[1], v < b[1], e[0] * wv > e[1] * wu
            s = np.where((c1 & c2 & c3) | (~c1 & ~c2 & ~c3), -s, s)
        self.grid = spline_filter(s * np.sqrt(d), 3, output='f4')

    def __call__(self, u, v):
        from scipy.ndimage import map_coordinates
        q = np.stack([(u - self.lo[0]) / self.STEP, (v - self.lo[1]) / self.STEP]); top = np.array(self.grid.shape)[:, None] - 1.
        c = np.clip(q, 0, top)
        return map_coordinates(self.grid, c, order=3, prefilter=False, mode='nearest', output='f4') + np.linalg.norm(q - c, axis=0) * self.STEP


def stroke(u, v, points, bend=6):
    """the distance to a curve through the points, each (u, v, half width)"""
    p = np.array(points, float)
    for _ in range(3): p = np.concatenate([p[:1], np.stack([p[:-1] * .75 + p[1:] * .25, p[:-1] * .25 + p[1:] * .75], 1).reshape(-1, 3), p[-1:]])
    d = np.full(np.shape(u), 1e9, 'f4')
    for a, b in zip(p[:-1], p[1:]):
        e = b - a; t = np.clip(((u - a[0]) * e[0] + (v - a[1]) * e[1]) / (e[:2] @ e[:2] + 1e-12), 0, 1)
        d = np.minimum(d, np.hypot(u - a[0] - e[0] * t, v - a[1] - e[1] * t) - a[2] - e[2] * t)
    return d


def line(u, v, points, half):
    """the distance to straight lines from point to point, `half` wide to both sides"""
    d = np.full(np.shape(u), 1e9, 'f4')
    for a, b in zip(np.array(points[:-1], float), np.array(points[1:], float)):
        e = b - a; t = np.clip(((u - a[0]) * e[0] + (v - a[1]) * e[1]) / (e @ e), 0, 1); d = np.minimum(d, np.hypot(u - a[0] - e[0] * t, v - a[1] - e[1] * t))
    return d - half


def turned(r, z, profile, slope=.9):
    """a turned part: (z, radius) from end to end; r is the distance from its axis"""
    a, b = zip(*profile); return both((r - np.interp(z, a, b).astype('f4')) * slope, slab(z, a[0], a[-1]), .06)


def loft(x, y, z, sections, halves=True, r=1.2, even=.2):
    """a smooth body through cross-sections: (z, height of its middle, points), with corners of the radius r, evened out over the
    length `even`. With halves, the points are those at the
    right, from top to bottom; otherwise all of them, and the middle is (x, y)"""
    key = repr((sections, r, even))
    if key not in _made:
        from scipy.interpolate import PchipInterpolator
        from scipy.ndimage import gaussian_filter
        t = np.linspace(-np.pi, np.pi, 721); far = []; mid = []
        for _, c, p in sections:
            c = np.array(c if np.ndim(c) else (0, c), float); p = np.array(p, float)
            if halves: p = np.concatenate([p, [q * (-1, 1) for q in p[::-1] if q[0]]])
            q = rounded(p, r) - c; e = np.roll(q, -1, 0) - q; keep = (e * e).sum(1) > 1e-10; q, e = q[keep], e[keep]
            with np.errstate(all='ignore'):
                f = (q[:, 0] * e[:, 1] - q[:, 1] * e[:, 0]) / (np.cos(t)[:, None] * e[:, 1] - np.sin(t)[:, None] * e[:, 0]); w = ((f * np.cos(t)[:, None] - q[:, 0]) * e[:, 0] + (f * np.sin(t)[:, None] - q[:, 1]) * e[:, 1]) / (e * e).sum(1)
            far.append(np.where(np.isfinite(f) & (f > 0) & (w > -1e-3) & (w < 1.001), f, 0).max(1)); mid.append(c)
        at = np.array([s[0] for s in sections], float); n = int(np.ptp(at) / .1) + 2; h = np.linspace(at[0], at[-1], n); step = h[1] - h[0]
        far = PchipInterpolator(at, np.array(far))(h); mid = PchipInterpolator(at, np.array(mid))(h); far = gaussian_filter(far[:, :-1], (even / step, 1.6), mode=('nearest', 'wrap')); far = np.append(far, far[:, :1], 1)
        _made[key] = h[0], step, mid.astype('f4'), far.astype('f4'), (1 / np.sqrt(1 + (np.gradient(far, t, axis=1) / np.maximum(far, 1e-3)) ** 2 + np.gradient(far, step, axis=0) ** 2)).clip(.35, 1).astype('f4')
    start, step, mid, far, slope = _made[key]; i = np.clip((z - start) / step, 0, len(mid) - 1.001); f = i.astype(int); i = (i - f).astype('f4'); c = mid[f] * (1 - i[..., None]) + mid[f + 1] * i[..., None]
    u, v = x - c[..., 0], y - c[..., 1]; q = (np.arctan2(v, u) + np.pi) / (2 * np.pi) * 720; j = np.clip(q.astype(int), 0, 719); g = q - j
    get = lambda k: (k[f, j] * (1 - g) + k[f, j + 1] * g) * (1 - i) + (k[f + 1, j] * (1 - g) + k[f + 1, j + 1] * g) * i
    return ((np.hypot(u, v) - get(far)) * get(slope)).astype('f4')


def panels(x, y, z, rows, soft=.12, step=.08):
    """a body of flat panels: cross-sections (z, points of the right half from the top to the bottom), each with as many points as the others. Point is
    joined to point with straight lines, and all edges are rounded by about `soft`"""
    key = repr((rows, soft, step))
    if key not in _made:
        from scipy.ndimage import gaussian_filter, spline_filter
        rows = sorted(rows, key=lambda r: r[0]); at = np.array([r[0] for r in rows], float); p = np.array([r[1] for r in rows], float); n = int(np.ptp(at) / step) + 2; h = np.linspace(at[0], at[-1], n)
        q = np.stack([[np.interp(h, at, p[:, i, j]) for j in (0, 1)] for i in range(p.shape[1])]).astype('f4'); low = p[..., 1].min() - 1.6                       # corner, x or y, slice
        u = np.arange(0, p[..., 0].max() + 1.6, step).astype('f4')[None, :, None] + 1e-4; v = np.arange(low, p[..., 1].max() + 1.6, step).astype('f4')[None, None]
        def cut(k):
            d = np.full((len(q[0, 0, k]), u.shape[1], v.shape[2]), 1e9, 'f4'); inside = np.zeros(d.shape, bool)
            for a, b in zip(q[:-1], q[1:]):
                a, b = a[:, k, None, None], b[:, k, None, None]; e = b - a; t = np.clip(((u - a[0]) * e[0] + (v - a[1]) * e[1]) / (e[0] ** 2 + e[1] ** 2 + 1e-12), 0, 1); d = np.minimum(d, (u - a[0] - e[0] * t) ** 2 + (v - a[1] - e[1] * t) ** 2)
                with np.errstate(all='ignore'): inside ^= ((a[1] > v) != (b[1] > v)) & (u < e[0] * (v - a[1]) / e[1] + a[0])
            return np.where(inside, -1, 1) * np.sqrt(d)
        with ThreadPoolExecutor(8) as pool: d = np.concatenate(list(pool.map(cut, [slice(i, i + 24) for i in range(0, n, 24)])))
        d = gaussian_filter(d, soft / step, mode=('nearest', 'mirror', 'nearest')); g = gaussian_filter(np.gradient(d, h[1] - h[0], axis=0), 1.); d = d / np.sqrt(1 + np.minimum(g * g, 6))
        _made[key] = at[0], h[1] - h[0], low, spline_filter(d, 3, output='f4')
    from scipy.ndimage import map_coordinates
    start, along, low, grid = _made[key]; at = np.stack([(z - start) / along, np.abs(x) / step, (y - low) / step]); c = np.clip(at, 0, np.array(grid.shape)[:, None] - 1.); out = at - c; out[0] = 0
    return map_coordinates(grid, c, order=3, prefilter=False, mode='mirror', output='f4') + np.linalg.norm(out, axis=0).astype('f4') * step


def rivet(d, u, v, w, cu, cv, r):
    """a round head in a sunk ring, where w is negative"""
    a = np.hypot(u - cu, v - cv) / r; return d + np.where(w < 0, .16 * r * (np.clip((1.25 - a) / .2, 0, 1) - 1.5 * np.sqrt(np.clip(1 - (a / .82) ** 2, 0, 1))), 0)


def dents(d, u, v, w, places, most=1.):
    """knocks from use, where w is negative: (place in u and v, angle in degrees, half length, half width, depth)"""
    for cu, cv, turn, a, b, deep in places:
        s, c = np.sin(np.radians(turn)), np.cos(np.radians(turn)); p, q = (u - cu) * c + (v - cv) * s, (v - cv) * c - (u - cu) * s; a, b, deep = .62 * a, 1.25 * b, .75 * deep; q = q + .1 * a * np.sin(5 * p / a)
        d = d + np.where(w < 0, most * deep * (np.exp(-(p / a) ** 2 - (q / b) ** 2) - .15 * np.exp(-(p / a) ** 2 - ((q + 1.7 * b) / b) ** 2)), 0)              # with a rim at one side
    return d


def cast(d, x, y, z, size, high):
    """the uneven skin of cast metal"""
    return d + high * (cloud(np.stack([x, y, z], 1), size, 11) + .6 * cloud(np.stack([x, y, z], 1), size * .5, 12))


def sides(x, y, z, sections, even=.7, step=.1):
    """how far a point is from the sides of a tall body, which is cut out along z and y by an outline: the same sections as for loft, of which only
    the half width at each height is used"""
    key = repr((sections, even, step))
    if key not in _made:
        from scipy.interpolate import PchipInterpolator
        from scipy.ndimage import gaussian_filter
        low, top = min(q[1] for a in sections for q in a[2]) - 1, max(q[1] for a in sections for q in a[2]) + 1; h = np.arange(low, top + step, step); wide = []
        for _, _, p in sections:
            p = [q for i, q in enumerate(p) if q[0] or (0 < i and abs(p[i - 1][1] - q[1]) > .3 * p[i - 1][0]) or (i == 0 and abs(p[1][1] - q[1]) > .3 * p[1][0])]; p = sorted(p, key=lambda q: q[1]); wide.append(np.interp(h, [q[1] for q in p], [q[0] for q in p]))
        at = np.array([a[0] for a in sections], float); n = int(np.ptp(at) / step) + 2; t = np.linspace(at[0], at[-1], n); w = gaussian_filter(PchipInterpolator(at, np.array(wide))(t), (even / step, .3 / step), mode='nearest'); a, b = np.gradient(w, t[1] - t[0], step)
        _made[key] = at[0], t[1] - t[0], low, w.astype('f4'), (1 / np.sqrt(1 + a * a + b * b)).astype('f4')
    start, along, low, w, slope = _made[key]; i = np.clip((z - start) / along, 0, w.shape[0] - 1.001); j = np.clip((y - low) / step, 0, w.shape[1] - 1.001); m, n = i.astype(int), j.astype(int); i, j = i - m, j - n
    get = lambda k: (k[m, n] * (1 - j) + k[m, n + 1] * j) * (1 - i) + (k[m + 1, n] * (1 - j) + k[m + 1, n + 1] * j) * i
    return ((np.abs(x) - get(w)) * get(slope)).astype('f4')


def tube(x, y, z, points):
    """a bent round bar through points (x, y, z, radius)"""
    p = np.array(points, float)
    for _ in range(3): p = np.concatenate([p[:1], np.stack([p[:-1] * .75 + p[1:] * .25, p[:-1] * .25 + p[1:] * .75], 1).reshape(-1, 4), p[-1:]])
    d = np.full(np.shape(x), 1e9, 'f4')
    for a, b in zip(p[:-1], p[1:]):
        e = b - a; w = x - a[0], y - a[1], z - a[2]; t = np.clip((w[0] * e[0] + w[1] * e[1] + w[2] * e[2]) / (e[:3] @ e[:3] + 1e-12), 0, 1); d = np.minimum(d, np.sqrt(sum((w[k] - e[k] * t) ** 2 for k in range(3))) - a[3] - e[3] * t)
    return d


WIDE = {'M': [[(0, 0), (0, 1), (1, 1), (1, 0)], [(.5, 1), (.5, .25)]], '3': [[(0, 1), (1, 1), (1, 0), (0, 0)], [(.25, .5), (1, .5)]], '-': [[(.2, .5), (.8, .5)]], 'D': [[(0, 0), (0, 1), (.8, 1), (1, .75), (1, .25), (.8, 0), (0, 0)]], '4': [[(0, 1), (0, .42), (1, .42)], [(1, 1), (1, 0)]],
        '6': [[(1, 1), (0, 1), (0, 0), (1, 0), (1, .55), (0, .55)]], 'P': [[(0, 0), (0, 1), (1, 1), (1, .42), (.2, .42)]], 'I': [[(0, 0), (0, 1)]]}


def wide(u, v, text, at, size, step, half):
    """square letters: `at` is the lower left corner of the first, `size` of each, `step` from one to the next (a list: where each begins)"""
    d = np.full(np.shape(u), 1e9, 'f4')
    for i, c in enumerate(text):
        o = at[0] + (step[i] if np.ndim(step) else i * step)
        for l in WIDE[c]: d = np.minimum(d, line(u, v, [(o + half + a * (size[0] - 2 * half), at[1] + half + b * (size[1] - 2 * half)) for a, b in l], half))
    return d


def strip(u, v, h, a, b, half):
    """a line along u at v = h, from a to b, with round ends"""
    return np.hypot(np.maximum(slab(u, a + half, b - half), 0), v - h) - half


def circle(u, v, cu, cv, r): return np.hypot(u - cu, v - cv) - r


def bars(s, first, pitch, count, half):
    """a row of lines across s"""
    k = np.clip(np.round((s - first) / pitch), 0, count - 1)
    return np.abs(s - first - k * pitch) - half


_made = {}


def outline(name, points, r=0.):
    if name not in _made: _made[name] = Outline(points, r)
    return _made[name]


def flat(points, r=0.):
    """the outline of these points, made once"""
    key = repr((points, r))
    if key not in _made: _made[key] = Outline(points, r)
    return _made[key]


def plate(points, r, u, v, w, half, edge=.1):
    """an outline in u and v, `half` thick to both sides of w = 0"""
    return both(flat(points, r)(u, v), np.abs(w) - half, edge)


def pin(u, v, w, cu, cv, r, a, b, edge=.08):
    """a cylinder along w, from a to b"""
    return both(circle(u, v, cu, cv, r), slab(w, a, b), edge)


def box(u, v, w, a, b, edge=.1):
    """from corner a to corner b"""
    return both(both(slab(u, a[0], b[0]), slab(v, a[1], b[1]), edge), slab(w, a[2], b[2]), edge)


def slots(u, v, first, pitch, count, half, a, b, lean=0.):
    """a row of slots across u, from a to b in v, with round ends"""
    u = u + lean * (v - (a + b) / 2); k = np.clip(np.round((u - first) / pitch), 0, count - 1)
    return np.hypot(u - first - k * pitch, np.maximum(np.abs(v - (a + b) / 2) - (b - a) / 2 + half, 0)) - half


def holes(u, v, first, pitch, count, rows, r, shift=0.):
    """rows of round holes; every other row is moved by `shift`"""
    d = np.full(np.shape(u), 1e9, 'f4')
    for i, h in enumerate(rows):
        s = first + shift * (i % 2); k = np.clip(np.round((u - s) / pitch), 0, count - 1); d = np.minimum(d, circle(u, v, s + k * pitch, h, r))
    return d


def screw(d, u, v, w, cu, cv, r, sides=6):
    """a sunk screw with a hexagon (or, with sides=0, a slot), where w is negative"""
    d = engraved(d, both(np.abs(circle(u, v, cu, cv, r)) - .11 * r, w), .17 * r, .05 * r)
    a, b = u - cu, v - cv
    if not sides: return engraved(d, both(both(np.abs(a * .8 + b * .6) - .15 * r, np.hypot(a, b) - .78 * r), w), .25 * r, .05 * r)
    t = np.arctan2(b, a) % (2 * np.pi / sides) - np.pi / sides
    return engraved(d, both(np.hypot(a, b) * np.cos(t) - .5 * r, w), .4 * r, .05 * r)


def seam(d, line, w, width=.05, depth=.1):
    """a fine groove along line = 0, where w is negative"""
    return engraved(d, both(np.abs(line) - width, w), depth, width * .5)


def rail(across, up, z, base, a, b, half=1.3, pitch=1.25):
    """a rail for sights along z, from a to b, standing on `base`"""
    ax = np.abs(across); d = both(flat([(-3, -1), (half * .74, -1), (half * .74, .28), (half, .52), (half, .74), (half * .78, .98), (-3, .98)], .05)(ax, up - base), slab(z, a, b), .06)
    n = int((b - a - .5) / pitch); return without(d, both(bars(z, a + (b - a - (n - 1) * pitch) / 2, pitch, n, .32), .55 - (up - base)), .04)


def grain(d, on, u, v, pitch, high):
    """round dots that stand on the surface, where `on` is negative"""
    row = np.round(v / (pitch * .866)); a = u / pitch + .5 * (row % 2); r = np.hypot((a - np.round(a)) * pitch, v - row * pitch * .866)
    return d - np.clip(-on / (.3 * pitch), 0, 1) * high * np.sqrt(np.clip(1 - (r / (.41 * pitch)) ** 2, 0, 1))


def checkers(d, on, u, v, pitch, high):
    """small pyramids, where `on` is negative"""
    a = np.abs(((u + v) / pitch) % 1 - .5) * 2; b = np.abs(((u - v) / pitch) % 1 - .5) * 2
    return d - np.clip(-on / (.2 * pitch), 0, 1) * high * (np.minimum(1 - a, 1 - b) - .4)


def letters(name, u, v, text, at, height):
    """negative in the letters; `at` is the middle of the left edge, u runs with the text"""
    if name not in _made:
        from PIL import Image, ImageDraw, ImageFont
        from scipy.ndimage import distance_transform_edt as edt, gaussian_filter
        k = 160; f = ImageFont.truetype('/System/Library/Fonts/Supplemental/DIN Condensed Bold.ttf', k); w = int(f.getlength(text)) + 80
        i = Image.new('L', (w, k + 80)); ImageDraw.Draw(i).text((40, 40 + k // 2), text, 255, f, anchor='lm'); a = np.asarray(i) > 127
        _made[name] = gaussian_filter((edt(~a) - edt(a)).astype('f4'), 1.2), k
    from scipy.ndimage import map_coordinates
    g, k = _made[name]; s = k / height
    return map_coordinates(g, np.stack([(at[1] - v) * s + 40 + k / 2, (u - at[0]) * s + 40]), order=1, mode='nearest') / s


def many(f, p, size=400000):
    """f of points n x 3, on all processors"""
    if len(p) <= size: return f(*p.T.astype('f4'))
    f(*p[:2].T.astype('f4'))                                   # makes the outlines once
    with ThreadPoolExecutor(max(2, (os.cpu_count() or 4) - 2)) as pool:
        return np.concatenate(list(pool.map(lambda i: np.asarray(f(*p[i:i + size].T.astype('f4')), 'f4'), range(0, len(p), size))))


def gradient(f, p, e):
    p = np.asarray(p, 'f8'); k = np.array([[1, -1, -1], [-1, -1, 1], [-1, 1, -1], [1, 1, 1]], float)
    g = sum(np.asarray(many(f, p + e * a), 'f8')[:, None] * a for a in k)
    return g / np.maximum(np.linalg.norm(g, axis=1, keepdims=True), 1e-12)


def onto(f, p, steps=3, e=.004, most=.05):
    """points moved onto the surface"""
    for _ in range(steps): p = p - gradient(f, p, e) * np.clip(many(f, p), -most, most)[:, None]
    return p


def shapes(gun, folder, only=None):
    from skimage.measure import marching_cubes
    plain = getattr(gun, 'SIMPLER', {})                            # parts that are simpler from far away
    for name, f in [p[:2] for p in gun.PARTS] + [(k + '_far', plain[k]) for k in plain]:
        if only and name.replace('_far', '') not in only: continue
        lo, hi = (np.array(a, float) for a in gun.BOX[name.replace('_far', '')]); step = getattr(gun, 'STEP', {}).get(name) or np.clip((np.prod(hi - lo) / 4e6) ** (1 / 3), .028, .12)
        n = np.ceil((hi - lo) / step).astype(int) + 1; g = lambda x, y, z: f(x, y, z, False)
        axes = [lo[i] + np.arange(n[i]) * step for i in range(3)]; near = [a[::4] for a in axes]; rough = many(g, np.stack(np.meshgrid(*near, indexing='ij'), -1).reshape(-1, 3)).reshape([len(a) for a in near])
        d = np.repeat(np.repeat(np.repeat(rough, 4, 0), 4, 1), 4, 2)[:n[0], :n[1], :n[2]].astype('f4'); at = np.nonzero(np.abs(d) < 11 * step)                         # close only near the surface
        d[at] = many(g, np.stack([axes[i][at[i]] for i in range(3)], 1))
        v, t, _, _ = marching_cubes(d, 0., spacing=(step,) * 3, gradient_direction='ascent'); t = t[:, ::-1]; v = onto(g, v + lo, 3, .08 * step, step)          # seen from outside
        print(gun.NAME, name, n.tolist(), len(t), 'triangles', flush=True); np.savez(os.path.join(folder, '%s_raw_%s.npz' % (gun.NAME, name)), v=v.astype('f4'), t=t.astype('i4'))


def in_blender(gun, folder):
    import bpy, bmesh
    bpy.ops.wm.read_factory_settings(use_empty=True)
    for name, first, last in [(p[0], 0, 1 if p[0] in getattr(gun, 'SIMPLER', {}) else 3) for p in gun.PARTS] + [(k + '_far', 1, 3) for k in getattr(gun, 'SIMPLER', {})]:
        z = np.load(os.path.join(folder, '%s_raw_%s.npz' % (gun.NAME, name))); m = bpy.data.meshes.new(name); m.from_pydata(z['v'].tolist(), [], z['t'].tolist())
        o = bpy.data.objects.new(name, m); bpy.context.scene.collection.objects.link(o); out = {}
        b = bmesh.new(); b.from_mesh(m); bmesh.ops.dissolve_degenerate(b, dist=.006 * scale(gun) ** .5, edges=b.edges); bmesh.ops.triangulate(b, faces=b.faces); b.to_mesh(m); b.free()
        for k, count in enumerate(gun.COUNT[name.replace('_far', '')]):
            if not count or not first <= k < last: continue
            o.modifiers.clear(); a = o.modifiers.new('few', 'DECIMATE'); a.ratio = min(1, count / len(m.polygons)); a.use_collapse_triangulate = True
            e = o.evaluated_get(bpy.context.evaluated_depsgraph_get()).to_mesh(); e.calc_loop_triangles()
            v = np.empty(3 * len(e.vertices), 'f4'); e.vertices.foreach_get('co', v); t = np.empty(3 * len(e.loop_triangles), 'i4'); e.loop_triangles.foreach_get('vertices', t)
            out['v%d' % k] = v.reshape(-1, 3); out['t%d' % k] = t.reshape(-1, 3); print(gun.NAME, name, k, len(t) // 3, flush=True)
        np.savez(os.path.join(folder, '%s_few_%s.npz' % (gun.NAME, name)), **out)


# ---------------------------------------------------------------- the texture's layout
def groups(n, pairs):
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    return connected_components(coo_matrix((np.ones(len(pairs)), pairs.T), (n, n)), False)[1]


def charts(v, t, k=1.):
    """pieces of the surface that lie flat when seen along an axis: for each triangle its piece and the axis (0..5: +x -x +y -y +z -z)"""
    c = np.cross(v[t[:, 1]] - v[t[:, 0]], v[t[:, 2]] - v[t[:, 0]]); area = np.linalg.norm(c, axis=1) / 2; n = c / np.maximum(2 * area, 1e-12)[:, None]
    e = np.sort(np.concatenate([t[:, [0, 1]], t[:, [1, 2]], t[:, [2, 0]]]), 1); f = np.tile(np.arange(len(t)), 3); o = np.lexsort((e[:, 1], e[:, 0])); e, f = e[o], f[o]
    same = (e[1:] == e[:-1]).all(1); pair = np.stack([f[:-1][same], f[1:][same]], 1); long = np.linalg.norm(v[e[:-1][same][:, 0]] - v[e[:-1][same][:, 1]], axis=1)
    face = np.stack([n[:, 0], -n[:, 0], n[:, 1], -n[:, 1], n[:, 2], -n[:, 2]], 1); axis = face.argmax(1)
    for least in (.02, .06, .15, .3, .5, .5, .5):                                 # small pieces join the neighbor with the longest common border
        for _ in range(3):
            part = groups(len(t), pair[axis[pair[:, 0]] == axis[pair[:, 1]]]); size = np.bincount(part, area); small = size[part] < least * k
            vote = np.zeros((part.max() + 1, 6))
            for a, b in ((0, 1), (1, 0)):
                i, j = pair[:, a], pair[:, b]; k = small[i] & (part[i] != part[j]); np.add.at(vote, (part[i[k]], axis[j[k]]), long[k] * (size[part[j[k]]] > size[part[i[k]]]))
            worst = np.full((part.max() + 1, 6), 1.)
            for k in range(6): np.minimum.at(worst[:, k], part, face[:, k])
            vote[worst < np.where(size < .12 * k, .02, .1)[:, None]] = 0; best = vote.argmax(1); go = (vote.max(1) > 0) & (size < least * k); axis = np.where(go[part], best[part], axis)
    return groups(len(t), pair[axis[pair[:, 0]] == axis[pair[:, 1]]]), axis


def directions(v, t):
    """normals of the vertices. The large flat faces decide, so they stay flat and the narrow edges between them turn: mirrors are exact"""
    c = np.cross(v[t[:, 1]] - v[t[:, 0]], v[t[:, 2]] - v[t[:, 0]]); area = np.linalg.norm(c, axis=1); n = c / np.maximum(area, 1e-12)[:, None]
    e = np.sort(np.concatenate([t[:, [0, 1]], t[:, [1, 2]], t[:, [2, 0]]]), 1); f = np.tile(np.arange(len(t)), 3); o = np.lexsort((e[:, 1], e[:, 0])); e, f = e[o], f[o]
    same = (e[1:] == e[:-1]).all(1); a, b = f[:-1][same], f[1:][same]; k = (n[a] * n[b]).sum(1) > .9985; flat = groups(len(t), np.stack([a[k], b[k]], 1))
    size = np.bincount(flat, area)[flat]; out = np.zeros_like(v)
    for k in range(3): np.add.at(out, t[:, k], n * (area * size ** 2 / size.max() ** 2 + 1e-6 * area)[:, None])
    return out / np.maximum(np.linalg.norm(out, axis=1, keepdims=True), 1e-20)


ACROSS = {0: (2, 1, -1), 1: (2, 1, 1), 2: (0, 2, -1), 3: (0, 2, 1), 4: (0, 1, 1), 5: (0, 1, -1)}


def pack(pieces, size=1024, gap=3):
    """pieces: lists of triangles (n x 3 x 2). Finds for each a scale-free place: returns scale, [(quarter turn, offset)]"""
    import cv2
    order = sorted(range(len(pieces)), key=lambda i: -np.prod(np.ptp(pieces[i].reshape(-1, 2), 0)) ** .5 - np.ptp(pieces[i].reshape(-1, 2), 0).max())

    def attempt(scale):
        full = np.zeros((size, size), 'f4'); at = [None] * len(pieces)
        for i in order:
            best = None
            for turn in (0, 1):
                p = pieces[i] if not turn else np.stack([-pieces[i][..., 1], pieces[i][..., 0]], -1); lo = p.reshape(-1, 2).min(0); q = (p - lo) * scale * size + gap
                w, h = (np.ceil(q.reshape(-1, 2).max(0)) + gap).astype(int)
                if w >= size or h >= size: continue
                m = np.zeros((h, w), 'u1')
                for a in q: cv2.fillConvexPoly(m, np.round(a * 16).astype('i4'), 1, cv2.LINE_8, 4); cv2.polylines(m, [np.round(a * 16).astype('i4')], True, 1, 1, cv2.LINE_8, 4)
                m = cv2.dilate(m, np.ones((gap, gap), 'u1'))
                for top in range(0, size - h + 1, 160):        # strip by strip from the top: most fit early
                    hit = cv2.matchTemplate(full[top:top + 159 + h], m.astype('f4'), cv2.TM_CCORR); free = np.argwhere(hit < .5)
                    if len(free): break
                if not len(free): continue
                k = np.argmin(free[:, 0] + h + .001 * free[:, 1]); y, x = free[k] + [top, 0]
                if best is None or y + h < best[0]: best = (y + h, turn, x, y, m, lo)
            if best is None: return None
            _, turn, x, y, m, lo = best; full[y:y + m.shape[0], x:x + m.shape[1]] += m
            at[i] = turn, lo, np.array([x + gap, y + gap]) / size
        return at
    area = sum(abs(np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])).sum() / 2 for p in pieces); hi = (.95 / area) ** .5; lo = hi * .6; found = None
    with ThreadPoolExecutor(8) as pool:
        for _ in range(2):                                     # a finer search each time
            tries = np.linspace(lo, hi, 9)[:-1]; r = list(pool.map(attempt, tries)); k = max(i for i in range(8) if r[i]); lo, hi, found = tries[k], tries[k] + (hi - lo) / 8, r[k]
    return lo, found


def lay_out(gun, folder, levels=((0, 1.), (1, .36), (2, .16))):
    """for each level of detail: rows of vertices (position, normal, uv, tangent, binormal, part) and triangles; they share one texture"""
    pieces = []; owner = []; near = whole(gun)
    for level, size in levels:
        for number, (name, _, _, share) in enumerate(gun.PARTS):
            z = np.load(os.path.join(folder, '%s_few_%s.npz' % (gun.NAME, name + '_far' * (level > 0 and name in getattr(gun, 'SIMPLER', {})))))
            if 'v%d' % level not in z.files: continue
            v, t = z['v%d' % level].astype(float), z['t%d' % level]; c = np.cross(v[t[:, 1]] - v[t[:, 0]], v[t[:, 2]] - v[t[:, 0]]); t = t[np.linalg.norm(c, axis=1) > 1e-7]
            part, axis = charts(v, t, scale(gun) ** 2); normal = directions(v, t)
            for c in np.unique(part):
                f = t[part == c]; u, w, s = ACROSS[int(axis[part == c][0])]
                mid = v[f].mean(1); k = np.cross(v[f[:, 1]] - v[f[:, 0]], v[f[:, 2]] - v[f[:, 0]]); a = np.linalg.norm(k, axis=1); k /= a[:, None]
                seen = sum(np.clip(near(*(mid + k * h).T) / h, 0, 1) for h in (.5 * scale(gun) ** .5, 1.5 * scale(gun) ** .5)) @ a / a.sum() / 2      # hidden inside the gun, or little of it
                pieces.append(np.stack([v[f][..., u] * s, -v[f][..., w]], -1) * share * size * (.35 if seen < .12 else .7 if seen < .3 else 1)); owner.append((level, number, v, f, normal))
    much, places = pack(pieces); print(gun.NAME, len(pieces), 'pieces, %.1f pixels per unit at 2048' % (much * 2048), flush=True)
    rows = {}; tri = {}; base = {}
    for (level, number, v, f, normal), q, (turn, lo, to) in zip(owner, pieces, places):
        if turn: q = np.stack([-q[..., 1], q[..., 0]], -1)
        uv = (q - lo) * much + to; ids, back = np.unique(f, return_inverse=True); back = back.reshape(-1, 3); m = np.zeros((len(ids), 2)); m[back.ravel()] = uv.reshape(-1, 2); p = v[ids]
        a, b = p[back[:, 1]] - p[back[:, 0]], p[back[:, 2]] - p[back[:, 0]]; n = np.cross(a, b); d1, d2 = m[back[:, 1]] - m[back[:, 0]], m[back[:, 2]] - m[back[:, 0]]
        det = d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0]; sign = np.sign(np.sum(det * np.linalg.norm(n, axis=1))); assert sign != 0
        g = lambda i: (a * d2[:, i:i + 1] - b * d1[:, i:i + 1]) * np.where(np.abs(det) > 1e-14, np.sign(det), 0)[:, None]
        tu, tv = g(1), -g(0); T, B = np.zeros((2, len(ids), 3))
        for k in range(3): np.add.at(T, back[:, k], tu); np.add.at(B, back[:, k], tv)
        unit = lambda w: w / np.maximum(np.linalg.norm(w, axis=1, keepdims=True), 1e-20)
        N = normal[ids]; T = unit(T - N * (T * N).sum(1, keepdims=True)); side = np.sign((np.cross(N, T) * B).sum(1, keepdims=True)); side[side == 0] = 1; B = np.cross(N, T) * side
        rows.setdefault(level, []).append(np.hstack([p, N, m, T, -B, np.full((len(ids), 1), number)])); tri.setdefault(level, []).append(back + base.get(level, 0)); base[level] = base.get(level, 0) + len(ids)
    return {k: (np.concatenate(rows[k]).astype('f4'), np.concatenate(tri[k]).astype('i4')) for k in rows}


def mesh(gun, folder):
    out = {}
    for k, (v, t) in lay_out(gun, folder).items(): out['v%d' % k], out['t%d' % k] = v, t; print(gun.NAME, 'level', k, len(v), 'vertices', len(t), 'triangles', flush=True)
    np.savez_compressed(os.path.join(folder, gun.NAME + '.npz'), **out)


# ---------------------------------------------------------------- the maps
def drawn(rows, tri, size):
    """the triangles on the texture: which pixel lies on which, and where (two of the three weights)"""
    face = np.full((size, size), -1, 'i4'); w1 = np.zeros((size, size), 'f4'); w2 = np.zeros((size, size), 'f4'); uv = rows[:, 6:8].astype(float)[tri] * size - .5
    for i, (a, b, c) in enumerate(uv):
        x0, y0 = np.floor(np.minimum(np.minimum(a, b), c)).astype(int) - 1; x1, y1 = np.ceil(np.maximum(np.maximum(a, b), c)).astype(int) + 2
        x0, y0 = max(x0, 0), max(y0, 0); x, y = np.meshgrid(np.arange(x0, min(x1, size)), np.arange(y0, min(y1, size))); d = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
        if abs(d) < 1e-9: continue
        s = ((x - a[0]) * (c[1] - a[1]) - (y - a[1]) * (c[0] - a[0])) / d; t = ((b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0])) / d
        m = (s >= -1e-4) & (t >= -1e-4) & (s + t <= 1.0001); face[y[m], x[m]] = i; w1[y[m], x[m]] = s[m]; w2[y[m], x[m]] = t[m]
    return face, w1, w2


def whole(gun):
    """the distance to the nearest part, on a grid: for the shade in corners"""
    from scipy.ndimage import map_coordinates
    lo, hi = np.min([gun.BOX[p[0]][0] for p in gun.PARTS], 0) - 1.5, np.max([gun.BOX[p[0]][1] for p in gun.PARTS], 0) + 1.5; step = max(.09, (np.prod(hi - lo) / 9e6) ** (1 / 3)); n = np.ceil((hi - lo) / step).astype(int) + 1
    a = [lo[k] + np.arange(n[k]) * step for k in range(3)]; reach = 1.6 * scale(gun); g = np.full(n, 9., 'f4') * scale(gun)
    for name, f, _, _ in gun.PARTS:                            # each part only where it is near: roughly first, then exactly
        cut = [slice(*np.searchsorted(a[k], [gun.BOX[name][0][k] - reach, gun.BOX[name][1][k] + reach])) for k in range(3)]; b = [a[k][cut[k]] for k in range(3)]; h = lambda x, y, z: f(x, y, z, False)
        few = [q[::4] for q in b]; rough = many(h, np.stack(np.meshgrid(*few, indexing='ij'), -1).reshape(-1, 3)).reshape([len(q) for q in few])
        d = np.repeat(np.repeat(np.repeat(rough, 4, 0), 4, 1), 4, 2)[:len(b[0]), :len(b[1]), :len(b[2])].astype('f4'); at = np.nonzero((d > -8 * step) & (d < reach + 8 * step))
        d[at] = many(h, np.stack([b[k][at[k]] for k in range(3)], 1)); g[tuple(cut)] = np.minimum(g[tuple(cut)], d)
    return lambda x, y, z: map_coordinates(g, (np.stack([x, y, z]) - lo[:, None]) / step, order=1, mode='nearest')


def maps(gun, size=2048, finer=2, old=None):
    """color, specular color with gloss as alpha, normal map, light of its own: as float pictures 0..255; all computed at the surface's own places. old:
    the finish of the weapon that this one replaces (finish.py)"""
    import cv2
    from scipy.ndimage import distance_transform_edt
    z = np.load(os.path.join(HERE, gun.NAME + '.npz')); full = size * finer; near = whole(gun); k = scale(gun); out = np.zeros((full, full, 13), 'f4'); have = np.zeros((full, full), bool)
    for level in range(3):
        rows, tri = z['v%d' % level], z['t%d' % level]; face, w1, w2 = drawn(rows, tri, full); at = np.nonzero(face >= 0); f = tri[face[at]]; a, b = w1[at][:, None], w2[at][:, None]
        q = rows[f[:, 0]] * (1 - a - b) + rows[f[:, 1]] * a + rows[f[:, 2]] * b; part = rows[f[:, 0], 14].astype(int); result = np.zeros((len(q), 13), 'f4')
        for number, (name, shape, _, _) in enumerate(gun.PARTS):
            m = part == number
            if not m.any(): continue
            if level and name in getattr(gun, 'SIMPLER', {}): shape = lambda x, y, z, fine, f=gun.SIMPLER[name]: f(x, y, z, fine)
            g = lambda x, y, z: shape(x, y, z, True); c = lambda x, y, z: shape(x, y, z, False); p = q[m, :3].astype(float); rough = q[m, 3:6].astype(float)
            p = onto(c, p, 3, .01 * k, (.1 if level == 0 else .4) * k); base = p; p = onto(g, p, 2, .006 * k, .06 * k); n = gradient(g, p, .008 * k); even = gradient(c, base, .02 * k)
            length = np.linalg.norm(rough, axis=1); lost = length < .05; rough[lost] = even[lost]; back = (n * rough).sum(1) < .05; n[back] = rough[back] / np.linalg.norm(rough[back], axis=1, keepdims=True)
            unit = lambda v: v / np.maximum(np.linalg.norm(v, axis=1, keepdims=True), 1e-9)
            N = unit(rough); T = unit(q[m, 8:11] - N * (q[m, 8:11] * N).sum(1, keepdims=True)); B = np.cross(N, T); B *= np.sign((B * q[m, 11:14]).sum(1, keepdims=True))
            open_ = np.zeros(len(p))
            for h, w in ((.12 * k, .30), (.3 * k, .28), (.7 * k, .24), (1.5 * k, .18)): open_ += w * np.clip(many(near, p + even * h + 0) / h, 0, 1)
            cut = np.clip((many(c, p) + .006 * k) / (-.05 * k), 0, 1)                                     # how deep in a groove of the maps
            inner = base - even * .17; hole = np.clip(many(g, inner) / .03, 0, 1) * (many(c, inner) < -.05)             # holes and slots, not engraved lines
            e = .045 * k; sharp = sum(many(c, base + e * d) for d in np.concatenate([np.eye(3), -np.eye(3)])) / e           # 0 on a plane, large on an edge
            look(gun, result, m, name, p, even, open_ * (1 - .55 * cut), 1 - .92 * hole, np.clip((sharp - .12) / .5, 0, 1), np.stack([(n * T).sum(1), (n * B).sum(1), (n * N).sum(1)], 1), old and old(base, even))
        out[at] = result; have[at] = True
    i = distance_transform_edt(~have, return_distances=False, return_indices=True); out = out[i[0], i[1]]
    spec, color, n, light = (cv2.resize(out[..., a:b], (size, size), interpolation=cv2.INTER_AREA) for a, b in ((0, 4), (4, 7), (7, 10), (10, 13))); n = n / np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-6)
    return color.clip(0, 255), spec.clip(0, 255), ((n + 1) * 127.5).clip(0, 255), light.clip(0, 255)


def cloud(p, size, seed):
    """soft noise in space, about -1..1"""
    from scipy.ndimage import map_coordinates
    g = np.random.default_rng(seed).standard_normal((24, 24, 24)).astype('f4')
    return map_coordinates(g, (p / size + 100.).T % 24, order=1, mode='grid-wrap') * 1.4


# what a part is made of: color, highlight, gloss, kind. The highlight is also how much of the room the part mirrors (held_fs of enhance.metal): from
# .3 on, steel looks white. Kinds: ground (steel with fine lines along it, worn edges), worn (the same after much use), steel (worn edges), bright (no wear), plain, paint (chipped
# to the metal), plastic, rubber, glass, lamp (shines with its own color).
STEEL, BLUED, BLACK, BRIGHT = ((62, 65, 71), (72, 75, 82), 162, 'ground'), ((50, 53, 60), (70, 74, 83), 170, 'ground'), ((44, 46, 50), (56, 58, 63), 156, 'steel'), ((112, 111, 109), (96, 95, 92), 178, 'bright')
PLASTIC, RUBBER, GLASS, BRASS = ((33, 33, 35), (32, 32, 34), 74, 'plastic'), ((25, 25, 26), (18, 18, 19), 40, 'rubber'), ((10, 12, 16), (74, 80, 92), 236, 'glass'), ((150, 112, 52), (128, 98, 50), 176, 'plain')
WHITE = (200, 201, 198)


def look(gun, result, m, name, p, n, shade, dark, edge, normal, old=None):
    color, spec, gloss, kind = gun.LOOKS[name]; color, spec = np.array(color, float), np.array(spec, float); x, y, z = p.T; k = scale(gun)
    metal = kind not in ('plastic', 'rubber', 'glass', 'lamp'); f = k ** .7
    soft, fine = cloud(p, 1.7 * f, 1) * .6 + cloud(p, .6 * f, 2) * .4, cloud(p, .035 * k, 3) * .6 + cloud(p, .02 * k, 4) * .4
    wear = getattr(gun, 'WEAR', .7); bare_c, bare_s = np.array((140, 142, 145.)), np.array((124, 125, 127.)); chips = 0
    if old and kind not in ('glass', 'lamp'):                                                   # as dark and as dull as the game's own, and worn in the same places
        from finish import LIGHT, MIRROR, SHARP
        c0, s0, g0, more = old; calm = getattr(gun, 'EVEN', 0.); c0, s0 = (v * (1 - calm) + np.median(v, axis=0) * calm for v in (c0, s0)); color, spec = c0 * LIGHT, getattr(gun, 'SHEEN', 1.) * s0 * (MIRROR[0] + MIRROR[1] * np.clip((g0 - 61) / 102, 0, 1))[:, None] + 2; bare_c, bare_s = np.minimum(bare_c, 46 + 2.2 * c0.mean(1, keepdims=True)), 62 + .5 * s0.mean(1, keepdims=True); edge = edge * wear * np.clip(.6 + .6 * cloud(p, .45 * f, 33), 0, 1)
        gloss = np.minimum(SHARP[0] + SHARP[1] * g0, gloss) if metal else np.minimum(gloss, 40 + .5 * g0); grit = .55 * cloud(p, .11 * f, 31) + .45 * cloud(p, .045 * f, 32); chips = np.clip((more / 46 + .30 * grit - .52) / .22, 0, 1) * wear * (.8 if metal else .3)
        for d, *_ in gun.marks(name, x, y, z, n): chips = chips * (d > .3 * k)                                 # letters are drawn below
    if kind == 'worn': kind = 'ground'; stain = .5 * cloud(p, 1.5 * f, 21) + .35 * cloud(p, .5 * f, 22) + .25 * cloud(p, .16 * f, 23)
    else: stain = None
    if kind in ('ground', 'bright'): fine = fine * .5 + cloud(p * (1, 1, .03 if kind == 'ground' else 1), .03 * k, 5)
    if kind in ('glass', 'lamp'): soft, fine = soft * .2, fine * 0
    c = color * (1 + (.022 if old is None else .07) * soft + (.010 if metal else .05) * fine)[:, None]; s = spec * (1 + .03 * soft + (.010 if metal else .10) * fine)[:, None]; g = gloss * (1 + .035 * soft + .004 * fine)
    if stain is not None:                                                                    # stains, dull spots, a little rust, chips at the edges
        rust = np.clip(cloud(p, .8 * f, 24) + .5 * cloud(p, .2 * f, 25) - .75, 0, 1)[:, None]; c = c * (1 + .13 * stain)[:, None]; c = c * (1 - .16 * rust) + np.array((96, 78, 60.)) * (1 if old is None else np.clip(color.mean(1, keepdims=True) / 70, .2, 1)) * .16 * rust
        s = s * (1 + .12 * stain)[:, None] * (1 - .16 * rust); g = g * (1 + .07 * stain) - 10 * rust[:, 0]; edge = np.clip(edge * (1.15 + .8 * cloud(p, .22 * f, 26)), 0, 1)
    rub = edge * (np.clip(.75 + .35 * soft, .35, 1) if metal else .5)
    if kind in ('ground', 'steel'): bare = (.62 * rub)[:, None]; bare = np.maximum(bare, np.reshape(chips, (-1, 1))); c = c * (1 - bare) + bare_c * bare; s = s * (1 - bare) + bare_s * bare
    elif kind == 'paint':
        chip = np.clip((edge * 1.1 + .5 * cloud(p, .5 * f, 6) + .3 * cloud(p, .16 * f, 7) - (.85 if old is None else 1.)) / .12, 0, 1) * (1 if old is None else .8 * wear); bare = np.maximum(.85 * chip, chips)[:, None]; c = c * (1 + .28 * rub)[:, None]
        c = c * (1 - bare) + np.minimum((104, 105, 106.), bare_c if old is None else .8 * bare_c) * bare; s = s * (1 - bare) + np.array((96, 97, 99.)) * bare; g = g * (1 - bare[:, 0]) + 168 * bare[:, 0]
    elif kind in ('plastic', 'rubber'): bare = (.35 * rub)[:, None]; c = c * (1 - bare) + (color.max(-1, keepdims=True) + (41 if old is None else 22)) * bare; s = s * (1 + .9 * bare)
    if old and metal: g = np.maximum(g, 87)
    light = np.zeros_like(c); shade = np.clip(shade, 0, 1); dark = dark * gun.shade(name, x, y, z)          # shade: corners; dark: holes
    for d, tint, much, *rest in gun.marks(name, x, y, z, n):                                                  # paint: distance, color, how dense[, shines]
        w = (np.clip(.5 - d / (.014 * k), 0, 1) * much)[:, None]; c = c * (1 - w) + np.array(tint, float) * w; s = s * (1 - w) + 24 * w; g = g * (1 - w[:, 0]) + 80 * w[:, 0]
        shade, dark = np.maximum(shade, .8 * w[:, 0]), np.maximum(dark, .8 * w[:, 0])                                                  # paint is not dimmed by its own engraving
        if rest: light = light * (1 - w) + np.array(tint, float) * w * rest[0]
    if kind == 'lamp': light = light + color * .8
    s = s * ((.12 + .88 * shade) * dark)[:, None]
    if old and kind not in ('glass', 'lamp'):                                                   # the game leaves out mirrors below .02: around that, dark metal would show patches
        t = np.clip((g / 255 - .24) / .4, 0, 1); t = t * t * (3 - 2 * t); s = np.maximum(s, np.where(t > .12, .029 * 255 / np.maximum(t, .12), 0)[:, None] * np.clip(3 * dark, 0, 1)[:, None])
    result[m, :3] = s; result[m, 3] = g; result[m, 4:7] = c * ((.28 + .72 * shade) * dark)[:, None]; result[m, 7:10] = normal; result[m, 10:] = light


def scale(gun): return getattr(gun, 'SCALE', 1.)


if __name__ == '__main__':
    import importlib
    sys.path.insert(0, HERE); import solid                                                # the weapons use that one
    args = sys.argv[sys.argv.index('--') + 1:] if 'bpy' in sys.modules else sys.argv[1:]
    if len(args) < 2: raise SystemExit(__doc__)
    if 'bpy' in sys.modules:
        for a in args[1:]: solid.in_blender(importlib.import_module(a), args[0])
    elif args[0] == 'shapes': solid.shapes(importlib.import_module(args[2]), args[1], args[3:])
    elif args[0] == 'mesh': [solid.mesh(importlib.import_module(a), args[1]) for a in args[2:]]
    else: raise SystemExit(__doc__)
