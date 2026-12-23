"""Finer maps for the weapon and the hands: the game's own, enlarged without their blocks, with stitches, leather grain, stipple,
scratches and worn edges. They are in the same tangent frames as the game's, so every mesh that uses them stays right."""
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


def places(fine, shape):
    """where on the model each pixel is: {number of the mesh: (n, 3)} -> positions, h w 3, and the mesh plus one"""
    h, w = shape; P = np.zeros((h, w, 3), 'f4'); M = np.zeros((h, w), 'i4')
    for k, z in fine.items():
        uv = z['uv'][z['tri']]; uv = uv - np.floor(uv.mean(1, keepdims=True)); q = np.round(uv * (w * 16, h * 16)).astype('i4'); c = z['pos'][z['tri']].mean(1)
        for a, b in zip(q, c): cv2.fillConvexPoly(P, a, b.tolist(), cv2.LINE_8, 4); cv2.fillConvexPoly(M, a, k + 1, cv2.LINE_8, 4)
    return P, M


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


def pistol(color, normal, spec, fine):
    h, w = normal.shape[0] * 4, normal.shape[1] * 4
    s = slopes(normal[..., :3], 4)
    P, M = places(fine, (h, w)); there = M > 0
    y, z = P[..., 1], P[..., 2]
    poly = (M == 1) & (y < 2.9); grip = poly & (y < 1.2) & (z < -3); steel = there & ~poly
    soft = lambda m, r=3: cv2.GaussianBlur(m.astype('f4'), (0, 0), r)
    height = soft(poly) * .10 * cells((h, w), 7, 11) + soft(grip) * .14 * cells((h, w), 11, 12)
    height += soft(steel) * .015 * noise((h, w), 2.2, 13)
    r = np.random.default_rng(5); scratch = np.zeros((h, w), 'u1')
    for _ in range(420):                                       # mostly along the slide, which is upright in the texture
        x0, y0 = r.integers(0, w), r.integers(0, h); a = r.normal(np.pi / 2, .35); l = r.gamma(2, 26)
        x1, y1 = x0 + l * np.cos(a), y0 + l * np.sin(a)
        cv2.line(scratch, (int(x0 * 8), int(y0 * 8)), (int(x1 * 8), int(y1 * 8)), int(r.integers(70, 255)), 1, cv2.LINE_AA, 3)
    scratch = scratch.astype('f4') / 255 * soft(steel, 1)
    height -= .45 * scratch
    b = np.stack([cv2.GaussianBlur(s[..., k], (0, 0), 2.5) for k in (0, 1)], -1)
    bend = np.gradient(b[..., 0], axis=1) - np.gradient(b[..., 1], axis=0)                  # more than 0 on outer edges
    rough = .5 + .5 * np.clip(noise((h, w), 26, 21) * .7 + noise((h, w), 6, 22) * .5, -1, 1)
    wear = np.clip((bend - .035) / .08, 0, 1) * np.clip(rough * 2 - .7, 0, 1) * there * np.where(poly, .35, 1)
    wear = cv2.GaussianBlur(wear.astype('f4'), (0, 0), 1)
    s = raised(s, height)
    q = lambda a: cv2.resize(a.astype('f4'), (w // 2, h // 2), interpolation=cv2.INTER_AREA)[..., None]
    sp = cv2.resize(spec, (w // 2, h // 2), interpolation=cv2.INTER_CUBIC).astype('f4')
    sp[..., :3] = sp[..., :3] * (1 - .35 * q(soft(poly))) + 95 * q(wear) + 45 * q(scratch)
    return normals(s), sp.clip(0, 255).astype('u1'), wear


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
