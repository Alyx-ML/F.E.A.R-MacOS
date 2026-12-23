"""Finer maps for the hands: the game's own, enlarged without their blocks, with stitches and leather grain. They are in the same tangent
frames as the game's, so every mesh that uses them stays right."""
import struct
import numpy as np
import cv2


def noise(shape, size, seed, stretch=(1, 1)):
    r = np.random.default_rng(seed); h, w = shape
    a = r.standard_normal((max(2, int(h / size / stretch[1])), max(2, int(w / size / stretch[0])))).astype('f4')
    return cv2.resize(np.pad(a, ((0, 1), (0, 1)), 'wrap'), (w, h), interpolation=cv2.INTER_CUBIC)


def cells(shape, size, seed):
    """0 at the borders between irregular cells, 1 in their middles"""
    r = np.random.default_rng(seed); h, w = shape; from scipy.spatial import cKDTree
    gy, gx = np.mgrid[0:h // size + 2, 0:w // size + 2]; p = np.stack([gx, gy], -1).reshape(-1, 2) + r.random((gx.size, 2)) * .9
    y, x = np.mgrid[0:h, 0:w]; d, _ = cKDTree(p * size).query(np.stack([x, y], -1).reshape(-1, 2), 2, workers=-1)
    return np.clip((d[:, 1] - d[:, 0]) / size / .45, 0, 1).reshape(h, w).astype('f4')


def slopes(rgb, times):
    n = rgb.astype('f4') / 127.5 - 1
    n = cv2.bilateralFilter(n, 5, .10, 1.5)                    # DXT's blocks and the rounding to 8 bits
    n = cv2.resize(n, None, fx=times, fy=times, interpolation=cv2.INTER_CUBIC)
    z = np.maximum(n[..., 2], .15)
    return np.stack([n[..., 0] / z, n[..., 1] / z], -1)


def raised(s, height):
    """slopes with a height map, in pixels, on them"""
    dy, dx = np.gradient(height.astype('f4'))
    return s + np.stack([-dx, dy], -1)


def normals(s):
    z = 1 / np.sqrt(1 + (s ** 2).sum(-1))
    return np.round((np.stack([s[..., 0] * z, s[..., 1] * z, z], -1) + 1) * 127.5).clip(0, 255).astype('u1')


def stitches(shape, mask, off, stitch=7, gap=4, width=1.6):
    """a groove and a row of stitches `off` pixels outside the mask's pieces; heights in pixels"""
    d = cv2.distanceTransform((mask == 0).astype('u1'), cv2.DIST_L2, 5)
    out = -1.1 * np.exp(-((d - off) / 2.2) ** 2)
    thread = np.zeros(shape, 'u1')
    for c, in zip(cv2.findContours((d <= off).astype('u1'), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)[0]):
        p = c[:, 0].astype(float); p = np.stack([cv2.GaussianBlur(np.tile(p[:, k], 3)[None], (0, 0), 3)[0][len(p):2 * len(p)] for k in (0, 1)], 1)
        l = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(np.concatenate([p, p[:1]]), axis=0), axis=1))]); n = int(l[-1] / (stitch + gap))
        if n < 4: continue
        q = np.concatenate([p, p[:1]]); at = lambda t: (np.interp(t % l[-1], l, q[:, 0]), np.interp(t % l[-1], l, q[:, 1]))
        for i in range(n):
            a = at(i * l[-1] / n); b = at((i + stitch / (stitch + gap)) * l[-1] / n)
            cv2.line(thread, tuple(int(v * 8) for v in a), tuple(int(v * 8) for v in b), 255, 2, cv2.LINE_AA, 3)
    t = cv2.GaussianBlur(thread, (0, 0), .8).astype('f4') / 255
    return out + 2.6 * t, t


def arms(color, normal, spec):
    h, w = normal.shape[0] * 2, normal.shape[1] * 2
    s = slopes(normal[..., :3], 2)
    c = cv2.resize(cv2.bilateralFilter(color[..., :3], 7, 30, 3), (w, h), interpolation=cv2.INTER_CUBIC).astype('f4'); lum = c.mean(-1)
    box = np.zeros((h, w), bool); box[int(.5 * h):, int(.70 * w):] = True; box[int(.74 * h):, :int(.79 * w)] = False                  # the gloves' part
    known = lum > 12
    pads = box & (lum > 62); dark = box & (lum < 20) & known; glove = box & ~pads & known & (c[..., 2] < c[..., 0] + 4)
    pads = cv2.morphologyEx(pads.astype('u1'), cv2.MORPH_OPEN, np.ones((7, 7))); pads = cv2.morphologyEx(pads, cv2.MORPH_CLOSE, np.ones((9, 9)))
    n, lab, stat, _ = cv2.connectedComponentsWithStats(pads); pads = np.isin(lab, [i for i in range(1, n) if stat[i, 4] > 700]).astype('u1')
    height, thread = stitches((h, w), pads, 6)
    near = cv2.distanceTransform(1 - pads, cv2.DIST_L2, 5) < 14
    height *= box & near
    soft = lambda m, r=2: cv2.GaussianBlur(m.astype('f4'), (0, 0), r)
    grain = cells((h, w), 6, 3)
    height += soft(pads) * (.55 * grain + .5 * noise((h, w), 22, 5))
    y, x = np.mgrid[0:h, 0:w]
    height += soft(glove & (pads == 0)) * (.12 * np.sin((x + y) * 2 * np.pi / 5) + .5 * noise((h, w), 16, 7)) * (1 - np.clip(thread * 2, 0, 1))
    s = raised(s, height)
    k = 4; sp = cv2.resize(spec, (w // 2, h // 2), interpolation=cv2.INTER_CUBIC).astype('f4')
    small = lambda a: cv2.resize(a.astype('f4'), (w // 2, h // 2), interpolation=cv2.INTER_AREA)[..., None]
    sp = sp * (1 + small(soft(pads)) * (.5 * small(grain) - .3)) + small(thread * (box & near)) * 26
    return normals(s), sp.clip(0, 255).astype('u1')


def dds(rgba):
    """uncompressed, with all its smaller levels, as the game's own normal maps"""
    h, w = rgba.shape[:2]; levels = []; a = rgba.astype('f4')
    while True:
        levels.append(np.round(a[..., [2, 1, 0, 3]]).clip(0, 255).astype('u1').tobytes())
        if a.shape[0] == 1 and a.shape[1] == 1: break
        a = cv2.resize(a, (max(1, a.shape[1] // 2), max(1, a.shape[0] // 2)), interpolation=cv2.INTER_AREA)
    head = struct.pack('<4s7I44x', b'DDS ', 124, 0xa100f, h, w, 4 * w, 0, len(levels))
    head += struct.pack('<2I4x5I', 32, 0x41, 32, 0xff0000, 0xff00, 0xff, 0xff000000) + struct.pack('<5I', 0x401008, 0, 0, 0, 0)
    assert len(head) == 128
    return head + b''.join(levels)


def blocks(a):
    """4 x 4 pixels at a time"""
    h, w = a.shape[:2]; return a.reshape(h // 4, 4, w // 4, 4, -1).transpose(0, 2, 1, 3, 4).reshape(-1, 16, a.shape[-1])


def four_colors(b):
    """the color half of the blocks: two colors in 16 bits and for each pixel how far it is from one to the other"""
    def ends(p, q):
        f = np.array([31, 63, 31.]); i, j = (np.round(x.clip(0, 255) / 255 * f).astype(int) for x in (p, q)); return i, j, (i / f * 255), (j / f * 255)

    def pick(p, q):
        i, j, p, q = ends(p, q); e = q - p; t = np.round((((b - p[:, None]) * e[:, None]).sum(2) / np.maximum((e * e).sum(1), 1e-6)[:, None]).clip(0, 1) * 3)
        err = ((b - p[:, None] - e[:, None] * (t / 3)[..., None]) ** 2).sum((1, 2)); return i, j, t.astype(int), err
    mid = b.mean(1, keepdims=True); d = b - mid; c = np.einsum('nij,nik->njk', d, d); v = np.ones((len(b), 3)) * (.6, 1, .5)
    for _ in range(8): v = np.einsum('njk,nk->nj', c, v); v /= np.maximum(np.linalg.norm(v, axis=1, keepdims=True), 1e-9)
    along = (d * v[:, None]).sum(2); lo, hi = along.min(1), along.max(1); best = pick(mid[:, 0] + v * (lo + (hi - lo) / 32)[:, None], mid[:, 0] + v * (hi - (hi - lo) / 32)[:, None])
    for _ in range(2):                                         # the ends that fit these steps best
        t = best[2] / 3.; a, m, z = ((1 - t) ** 2).sum(1), (t * (1 - t)).sum(1), (t ** 2).sum(1); det = a * z - m * m; ok = det > 1e-3; det[~ok] = 1
        x, y = ((1 - t)[..., None] * b).sum(1), (t[..., None] * b).sum(1); n = pick((x * z[:, None] - y * m[:, None]) / det[:, None], (y * a[:, None] - x * m[:, None]) / det[:, None]); better = ok & (n[3] < best[3])
        best = tuple(np.where(better.reshape(-1, *[1] * (k.ndim - 1)), g, k) for g, k in zip(n, best))
    def nearby(i, j, t):
        """the steps of 16 bits are coarse where it is dark, and a gray turns green or red: of the colors next to these, those whose mean is right, too"""
        f = np.array([31, 63, 31]); u = t / 3.; i, j = i.copy(), j.copy(); total = 0
        for k in range(3):
            x = b[..., k]; sx, sxu, su, suu = x.sum(1), (x * u).sum(1), u.sum(1), (u * u).sum(1); xx = (x * x).sum(1); low = np.full(len(b), 1e18); bi, bj = i[:, k].copy(), j[:, k].copy()
            for m in (-1, 0, 1):
                for n in (-1, 0, 1):
                    q, r = (i[:, k] + m).clip(0, f[k]), (j[:, k] + n).clip(0, f[k]); y, z = q * 255. / f[k], r * 255. / f[k]; e = z - y                # the sum of (x - y - e u) squared, and of the mean of it
                    err = xx + 16 * y * y + e * e * suu - 2 * y * sx - 2 * e * sxu + 2 * y * e * su + 2 * (sx - 16 * y - e * su) ** 2 / 16; go = err < low - 1e-9; low = np.where(go, err, low); bi, bj = np.where(go, q, bi), np.where(go, r, bj)
            i[:, k], j[:, k] = bi, bj; total = total + low
        return i, j, t, total
    best = nearby(*best[:3]); even = np.round(mid[:, 0] / 255 * (31, 63, 31)).astype(int); even = nearby(even, even, np.ones_like(best[2])); better = even[3] < best[3]; best = tuple(np.where(better.reshape(-1, *[1] * (k.ndim - 1)), g, k) for g, k in zip(even, best))
    i, j, t, _ = best; word = lambda k: k[:, 0] << 11 | k[:, 1] << 5 | k[:, 2]; p, q = word(i), word(j); swap = p < q; p, q = np.where(swap, q, p), np.where(swap, p, q); t = np.where(swap[:, None], 3 - t, t); t[p == q] = 0
    code = np.array([0, 2, 3, 1])[t]; return p.astype('<u2'), q.astype('<u2'), (code << (2 * np.arange(16))).sum(1).astype('<u4')


def dxt5(rgba):
    """packed to a quarter, with all its smaller levels"""
    h, w = rgba.shape[:2]; levels = []; a = rgba.astype('f4')
    while True:
        k = a if min(a.shape[:2]) >= 4 else np.pad(a, [(0, max(0, 4 - a.shape[0])), (0, max(0, 4 - a.shape[1])), (0, 0)], 'edge')
        b = np.round(k).clip(0, 255).astype(float); b = blocks(b); g = b[..., 3]; hi, lo = g.max(1), g.min(1); t = np.round((hi[:, None] - g) / np.maximum(hi - lo, 1)[:, None] * 7).astype('u8'); t[hi == lo] = 0
        code = np.array([0, 2, 3, 4, 5, 6, 7, 1], 'u8')[t.astype(int)]; bits = (code << (3 * np.arange(16)).astype('u8')).sum(1).astype('<u8'); out = np.zeros(len(b), [('hi', 'u1'), ('lo', 'u1'), ('a', 'u1', 6), ('p', '<u2'), ('q', '<u2'), ('t', '<u4')])
        out['hi'], out['lo'], out['a'] = hi, lo, bits.view('u1').reshape(-1, 8)[:, :6]; out['p'], out['q'], out['t'] = four_colors(b[..., :3]); levels.append(out.tobytes())
        if a.shape[0] == 1 and a.shape[1] == 1: break
        a = cv2.resize(a, (max(1, a.shape[1] // 2), max(1, a.shape[0] // 2)), interpolation=cv2.INTER_AREA)
    head = struct.pack('<4s7I44x', b'DDS ', 124, 0xa1007, h, w, w * h, 0, len(levels)) + struct.pack('<2I4s5I', 32, 4, b'DXT5', 0, 0, 0, 0, 0) + struct.pack('<5I', 0x401008, 0, 0, 0, 0)
    assert len(head) == 128
    return head + b''.join(levels)
