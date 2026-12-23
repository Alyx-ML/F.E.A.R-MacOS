"""Makes the simple shapes of the game's furniture finer, from the shape itself: curves that are drawn with a few flat sides become round, what the
texture shows as raised is raised, and hard edges get a small bevel. A piece is (vertices, triangles); a vertex has the 14 numbers of the game's
levels: position, normal, texture position, tangent, binormal."""
import math
import numpy as np

POS, NOR, UV, TAN, BIN = slice(0, 3), slice(3, 6), slice(6, 8), slice(8, 11), slice(11, 14)


def unit(a):
    return a / np.maximum(np.linalg.norm(a, axis=-1, keepdims=True), 1e-9)


def face_normals(v, t):
    return unit(np.cross(v[t[:, 1], :3] - v[t[:, 0], :3], v[t[:, 2], :3] - v[t[:, 0], :3]))


def upright(v):
    """tangents at right angles to the normals"""
    n = v[:, NOR] = unit(v[:, NOR])
    for s in (TAN, BIN): v[:, s] = unit(v[:, s] - (v[:, s] * n).sum(1)[:, None] * n)
    return v


def weld(v, near=.03):
    """a number for each place"""
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    from scipy.spatial import cKDTree
    at, p = np.unique(np.round(v[:, :3], 5), axis=0, return_inverse=True); q = cKDTree(at).query_pairs(near, output_type='ndarray')
    return connected_components(coo_matrix((np.ones(len(q)), (q[:, 0], q[:, 1])), shape=(len(at),) * 2), directed=False)[1][p.ravel()]


def compact(v, t):
    """one vertex for equal ones, and no triangles without a size"""
    _, at, inv = np.unique(np.round(np.concatenate([v[:, :3] * 200, v[:, 3:6] * 100, v[:, 6:8] * 4096, v[:, 8:14] * 20], 1)).astype(np.int64), axis=0, return_index=True, return_inverse=True)
    t = inv.ravel()[t]; v = v[at]
    a = np.linalg.norm(np.cross(v[t[:, 1], :3] - v[t[:, 0], :3], v[t[:, 2], :3] - v[t[:, 0], :3]), axis=1); t = t[(a > 1e-5) & (t[:, 0] != t[:, 1]) & (t[:, 1] != t[:, 2]) & (t[:, 0] != t[:, 2])]
    ids, t = np.unique(t, return_inverse=True)
    return v[ids], t.reshape(-1, 3)


def solid_(v, t):
    """without the triangles that have two corners at one place"""
    q = weld(v)[t]; return v, t[(q[:, 0] != q[:, 1]) & (q[:, 1] != q[:, 2]) & (q[:, 0] != q[:, 2])]


def sheets(v, t):
    """a surface with a back lies on itself: each side is one sheet"""
    p = weld(v); E = edges(t, p)
    if all(len(s) < 3 for s in E.values()): return [t]
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    pairs = []; f = face_normals(v, t)
    for s in E.values():
        if len(s) == 2:
            if f[s[0][0]] @ f[s[1][0]] > -.8: pairs.append((s[0][0], s[1][0]))
            continue
        for x, (i, k) in enumerate(s):
            for j, m in s[x + 1:]:
                if p[t[i, k]] != p[t[j, m]] and v[t[i, k], NOR] @ v[t[j, (m + 1) % 3], NOR] > .7: pairs.append((i, j))
    if not pairs: return [t]
    a = np.array(pairs); l = connected_components(coo_matrix((np.ones(len(a)), (a[:, 0], a[:, 1])), shape=(len(t),) * 2), directed=False)[1]
    return [t[l == i] for i in range(l.max() + 1)]


def corners(v, t, most=40):
    """the triangles with vertices of their own, whose normals are those of the face where the game's are bent too far to be a curve"""
    f = face_normals(v, t); q = v[t].reshape(-1, 14).copy(); f = np.repeat(f, 3, 0)
    if ((q[:, NOR] * f).sum(1) < 0).mean() > .5: f = -f                                 # the game's triangles run the other way around
    far = (q[:, NOR] * f).sum(1) < math.cos(math.radians(most)); q[far, NOR] = f[far]
    return q, np.arange(len(q)).reshape(-1, 3)


def edges(t, p):
    """welded edge -> [(triangle, corner)], the edge runs from that corner to the next"""
    out = {}
    for i, (a, b, c) in enumerate(p[t].tolist()):
        for k, e in enumerate(((a, b), (b, c), (c, a))): out.setdefault((min(e), max(e)), []).append((i, k))
    return out


def regions(v, t, p, same=.985):
    """a number for each triangle: those of one smooth surface have the same"""
    up = list(range(len(t)))
    def root(i):
        while up[i] != i: up[i] = up[up[i]]; i = up[i]
        return i
    n = v[:, NOR]
    for (a, b), s in edges(t, p).items():
        if len(s) != 2: continue
        (i, k), (j, m) = s; x = {p[t[i, q]]: n[t[i, q]] for q in (k, (k + 1) % 3)}; y = {p[t[j, q]]: n[t[j, q]] for q in (m, (m + 1) % 3)}
        if min(x[a] @ y[a], x[b] @ y[b]) > same: up[root(i)] = root(j)
    return np.unique([root(i) for i in range(len(t))], return_inverse=True)[1].ravel()


def smoothed(v, t):
    """normals that lean to the larger faces: next to a small shoulder a long side stays straight"""
    p = weld(v); reg = regions(v, t, p); f = np.cross(v[t[:, 1], :3] - v[t[:, 0], :3], v[t[:, 2], :3] - v[t[:, 0], :3])
    if (f * v[t[:, 0], NOR]).sum() < 0: f = -f
    key = np.unique(np.stack([np.repeat(reg, 3), p[t].ravel()], 1), axis=0, return_inverse=True)[1].ravel(); n = np.zeros((key.max() + 1, 3)); np.add.at(n, key, np.repeat(f * np.linalg.norm(f, axis=1)[:, None], 3, 0)); v = v.copy(); v[t.ravel(), NOR] = unit(n)[key]
    return v


def softened(v, t, most):
    """normals as if every edge flatter than that were part of a curve, and the ones up to 75 degrees that the game shades as one"""
    old = corners(v, t, 180)[0][:, NOR]; v, t = corners(v, t, -1); p = weld(v); f = v[t[:, 0], NOR]; at = {}; new = v.copy()
    up = list(range(len(v)))
    def root(i):
        while up[i] != i: up[i] = up[up[i]]; i = up[i]
        return i
    for (a, b), s in edges(t, p).items():
        if len(s) != 2: continue
        c = [{p[t[i, q]]: t[i, q] for q in (k, (k + 1) % 3)} for i, k in s]; flat = f[s[0][0]] @ f[s[1][0]]
        if flat > math.cos(math.radians(most)) or (flat > .25 and min(old[c[0][q]] @ old[c[1][q]] for q in (a, b)) > .97):             up[root(c[0][a])] = root(c[1][a]); up[root(c[0][b])] = root(c[1][b])
    for i in range(len(v)): at.setdefault(root(i), []).append(i)
    for s in at.values():
        n = np.unique(np.round(v[s][:, NOR], 3), axis=0); new[s, NOR] = unit(n.sum(0))              # each direction counts once
    return new, t


def round_lid(place, E, n):
    """the middle of a flat piece whose rim is a regular polygon"""
    rim = [e for e, s in E.items() if len(s) == 1]
    if len(rim) < 8 or np.ptp(n, axis=0).max() > .02: return None
    q = np.array([place[a] for e in rim for a in e]); mid = q.mean(0); r = np.linalg.norm(q - mid, axis=1); l = np.array([np.linalg.norm(place[a] - place[b]) for a, b in rim])
    return mid if np.ptp(r) < .03 * r.mean() and l.max() < .8 * r.mean() else None


def rounded(v, t, step=13, most=5):
    """the surface curves as its normals say (PN triangles). An edge between a curved and a flat surface follows the curved one."""
    p = weld(v); n = v[:, NOR]; x = v[:, POS]; E = edges(t, p); ctrl = {}; parts = {}; place = {q: x[i] for i, q in enumerate(p)}; next_ = {}
    for a, b in E: next_.setdefault(a, []).append(place[b] - place[a]); next_.setdefault(b, []).append(place[a] - place[b])

    def share(q, d):
        """a long side beside a narrow one is no curve: how much of the bend it gets"""
        l = np.linalg.norm(d); on = [np.linalg.norm(o) for o in next_[q] if o @ d < -.45 * l * np.linalg.norm(o)]
        return min(1, 1.6 * min(on) / l) if on else 1
    lid = round_lid(place, E, n)
    for (a, b), s in E.items():
        d = place[b] - place[a]; bends = []; turn = 0; fa, fb = share(a, d), share(b, -d)
        for i, k in s:
            ia, ib = t[i, k], t[i, (k + 1) % 3]
            if p[ia] != a: ia, ib = ib, ia
            na, nb = n[ia], n[ib]
            if lid is not None and len(s) == 1: na, nb = unit(place[a] - lid), unit(place[b] - lid)
            bends.append((-(d @ na) * na / 3 * fa, (d @ nb) * nb / 3 * fb))
            turn = max(turn, math.degrees(math.acos(max(-1, min(1, float(na @ nb))))))
        size = [np.linalg.norm(q[0]) + np.linalg.norm(q[1]) for q in bends]; big = max(size); use = [q for q, z in zip(bends, size) if z > .3 * big] if big > .02 else []
        ctrl[a, b] = np.mean([np.stack(q) for q in use], 0) if use else np.zeros((2, 3)); parts[a, b] = min(most, max(1, math.ceil(turn / step))) if use else 1
    out, tri = [], []

    def curve(a, b, s):
        """the point at s on the way from a to b"""
        flip = a > b; c = ctrl[(b, a) if flip else (a, b)]; c = c[::-1] if flip else c
        return 3 * (1 - s) ** 2 * s * c[0] + 3 * (1 - s) * s * s * c[1]
    for q in t:
        k = p[q].tolist(); s = [parts[min(k[i], k[(i + 1) % 3]), max(k[i], k[(i + 1) % 3])] for i in range(3)]; base = len(out)
        if s == [1, 1, 1]: out.extend(v[q]); tri.append((base, base + 1, base + 2)); continue
        N = v[q]

        def point(w):
            r = w @ N; r[NOR] = unit(r[NOR]); m = w > 1e-9
            if m.sum() == 2:
                i = 0 if m[0] and m[1] else 1 if m[1] else 2; j = (i + 1) % 3; r[POS] += curve(k[i], k[j], w[j])
            elif m.all():                                                    # the inside: as far as the three sides say
                d = sum(curve(k[i], k[(i + 1) % 3], w[(i + 1) % 3] / (w[i] + w[(i + 1) % 3])) * (w[i] + w[(i + 1) % 3]) ** 2 * (1 - w[(i + 2) % 3]) for i in range(3)); r[POS] += d
            return r
        side = [[np.eye(3)[i] * (1 - j / s[i]) + np.eye(3)[(i + 1) % 3] * j / s[i] for j in range(s[i])] for i in range(3)]
        if s[0] == s[1] == s[2]:
            m = s[0]; at = {}
            for i in range(m + 1):
                for j in range(m + 1 - i): at[i, j] = len(out); out.append(point(np.array([m - i - j, i, j]) / m))
            for i in range(m):
                for j in range(m - i):
                    tri.append((at[i, j], at[i + 1, j], at[i, j + 1]))
                    if i + j < m - 1: tri.append((at[i + 1, j], at[i + 1, j + 1], at[i, j + 1]))
        elif min(s) == 1:                                                    # a strip between two sides from one corner, or a fan
            i = s.index(1) if s.count(1) == 1 else next(i for i in range(3) if s[i] == 1 and s[(i + 1) % 3] == 1)
            if s.count(1) == 1: top, left, right = (i + 2) % 3, [side[(i + 2) % 3][j] for j in range(s[(i + 2) % 3])] + [np.eye(3)[i]], None
            if s.count(1) == 1:
                i2 = (i + 1) % 3; right = [np.eye(3)[top]] + side[i2][::-1]; base = len(out)
                out.extend(point(w) for w in left); L = list(range(base, base + len(left))); out.extend(point(w) for w in right); Q = list(range(base + len(left), len(out))); a = b = 0
                while a < len(L) - 1 or b < len(Q) - 1:
                    if b == len(Q) - 1 or (a < len(L) - 1 and (a + 1) / (len(L) - 1) <= (b + 1) / (len(Q) - 1)): tri.append((L[a], L[a + 1], Q[b])); a += 1
                    else: tri.append((L[a], Q[b + 1], Q[b])); b += 1
            else:
                j = (i + 2) % 3; ring = side[j] + [np.eye(3)[i]]; base = len(out); out.extend(point(w) for w in ring); out.append(point(np.eye(3)[(i + 1) % 3])); tri += [(base + m, base + m + 1, len(out) - 1) for m in range(len(ring) - 1)]
        else:
            ring = side[0] + side[1] + side[2]; base = len(out); out.extend(point(w) for w in ring); out.append(point(np.ones(3) / 3)); tri += [(base + m, base + (m + 1) % len(ring), len(out) - 1) for m in range(len(ring))]
    return solid_(np.array(out), np.array(tri))


def stitched(v, t):
    """a corner of one triangle in the middle of the side of another becomes a corner of both"""
    for _ in range(3):
        p = weld(v); at = np.zeros((p.max() + 1, 3)); at[p] = v[:, :3]; open_ = [(s[0], e) for e, s in edges(t, p).items() if len(s) == 1]
        if not open_: break
        a = at[[e[0] for _, e in open_]]; b = at[[e[1] for _, e in open_]]; ends = np.unique([e for _, e in open_]); d = b - a; l = (d * d).sum(1) + 1e-12; w = at[ends][None] - a[:, None]; f = (w * d[:, None]).sum(2) / l[:, None]
        hit = (f > 1e-3) & (f < 1 - 1e-3) & (np.linalg.norm(w - f[..., None] * d[:, None], axis=2) < .012); todo = {}
        for i in np.flatnonzero(hit.any(1)):
            (q, k), e = open_[i]
            if q not in todo: g = np.sort(f[i, hit[i]]); todo[q] = (k, g if p[t[q, k]] == e[0] else 1 - g[::-1])
        if not todo: break
        v, new = list(v), []
        for q, (k, g) in todo.items():
            i, j, m = t[q, k], t[q, (k + 1) % 3], t[q, (k + 2) % 3]; ring = [i] + [len(v) + z for z in range(len(g))] + [j]; v += [v[i] * (1 - z) + v[j] * z for z in g]; new += [(x, y, m) for x, y in zip(ring, ring[1:])]
        v = np.array(v); t = np.concatenate([np.delete(t, list(todo), 0), np.array(new)])
    return v, t


def moved(v, t, height, region):
    """moves each surface along its normal by height (a number for each vertex); where surfaces meet, the edge moves with both"""
    p = weld(v); who = {}
    for q, r in zip(t, region):
        for i in q:
            if height[i]: who.setdefault(p[i], {})[r] = (v[i, NOR], height[i])
    all_ = {}
    for q, r in zip(t, region):
        for i in q:
            if p[i] in who: all_.setdefault(p[i], {})[r] = (v[i, NOR], height[i])
    d = np.zeros((p.max() + 1, 3))
    for k, s in all_.items(): N = np.array([n for n, _ in s.values()]); d[k] = np.linalg.lstsq(N, np.array([h for _, h in s.values()]), rcond=.15)[0]
    v = v.copy(); v[:, POS] += d[p]
    return v


def quads(v, t):
    """pairs of triangles that make a parallelogram, and the triangles left over"""
    p = weld(v); done = set(); out = []
    for (a, b), s in edges(t, p).items():
        if len(s) != 2 or s[0][0] in done or s[1][0] in done: continue
        (i, k), (j, m) = s; q = [t[i, (k + 2) % 3], t[i, k], t[j, (m + 2) % 3], t[i, (k + 1) % 3]]; x = v[q]
        if abs(x[0] - x[1] + x[2] - x[3])[:3].max() < .06 and abs(x[0] - x[1] + x[2] - x[3])[6:8].max() < .004 and abs((x[1] - x[0])[:3] @ (x[3] - x[0])[:3]) < .1 * np.linalg.norm((x[1] - x[0])[:3]) * np.linalg.norm((x[3] - x[0])[:3]): done |= {i, j}; out.append(q)
    return out, [i for i in range(len(t)) if i not in done]


def lined(v, t, ribs, slope):
    """cuts the sides of a round thing where a rib (place down the texture, height) begins, is highest and ends"""
    s = slope / texel(v, t); Q, rest = quads(v, t); out = [v]; tri = [t[rest]]; n = len(v)
    for q in Q:
        x = v[q]; w = x[:, UV] - np.floor(x[:, UV].mean(0)); across = abs(w[1, 1] - w[0, 1]) > abs(w[3, 1] - w[0, 1])      # the texture runs down along the first side
        if not across: x, w = x[[0, 3, 2, 1]], w[[0, 3, 2, 1]]
        a, b = w[0, 1], w[1, 1]; f = sorted({0., 1.} | {round((y - a) / (b - a), 6) for r, _ in ribs for y in (r - s, r, r + s) if 1e-3 < (y - a) / (b - a) < 1 - 1e-3}) if abs(b - a) > 1e-6 else [0., 1.]
        f = np.array(f)[:, None]; left, right = x[0] * (1 - f) + x[1] * f, x[3] * (1 - f) + x[2] * f; m = len(f); i = np.arange(m - 1); new = np.concatenate([np.stack([i, i + 1, i + m + 1], 1), np.stack([i, i + m + 1, i + m], 1)]) + n
        out += [left, right]; tri.append(new if across else new[:, ::-1]); n += 2 * m
    return upright(np.concatenate(out)), np.concatenate(tri), s


def raised(v, t, ribs, s):
    """moves out the ribs"""
    v = v[t.ravel()]; t = np.arange(len(v)).reshape(-1, 3); w = wrapped(v, t); h = np.zeros(len(v))
    for r, z in ribs: h = np.maximum(h, z * (1 - abs(w[:, 1] - r) / s).clip(0, 1))
    h[abs(h) < 1e-4] = 0
    return moved(v, t, h, regions(v, t, weld(v))), t


def charts(v, t):
    """numbers the flat surfaces, apart where the texture is not continuous"""
    p = weld(v); reg = regions(v, t, p); up = list(range(len(t)))

    def top(i):
        while up[i] != i: up[i] = up[up[i]]; i = up[i]
        return i
    for (a, b), s in edges(t, p).items():
        for (i, k), (j, m) in zip(s, s[1:]):
            x, y = v[[t[i, k], t[i, (k + 1) % 3]]][:, UV], v[[t[j, (m + 1) % 3], t[j, m]]][:, UV]
            if reg[i] == reg[j] and min(abs(x - y).max(), abs(x - y[::-1]).max()) < .004: up[top(i)] = top(j)
    return np.array([top(i) for i in range(len(t))])


def studs(v, t, rings, parts=28):
    """adds round parts on flat surfaces: (middle u, v, radius in u, in v, ((share of the radius, height), ...))"""
    reg = charts(v, t); out, tri, n = [v], [t], len(v); f = face_normals(v, t); w = v[:, UV]
    for g in np.unique(reg):
        q = np.unique(t[reg == g]); a = v[q]
        w = v[:, UV] - np.floor(a[:, UV].mean(0))
        if len(q) < 3 or np.ptp(a[:, NOR], axis=0).max() > .02: continue
        lo, hi = w[q].min(0), w[q].max(0); far = np.linalg.norm(a[:, POS] - (a[:, POS].min(0) + a[:, POS].max(0)) / 2, axis=1); lid = (far > .97 * far.max()).sum() > 11
        for ring in rings:
            if len(ring) == 1:                                               # as large as the round surface itself
                if not lid: continue
                ring = (*(lo + hi) / 2, *(hi - lo) / 2, *ring)
            cu, cv, ru, rv, line = ring
            if not (lo[0] <= cu - ru * .97 and hi[0] >= cu + ru * .97 and lo[1] <= cv - rv * .97 and hi[1] >= cv + rv * .97): continue
            M = np.linalg.lstsq(np.concatenate([w[q], np.ones((len(q), 1))], 1), a[:, POS], rcond=None); fit = np.concatenate([w[q], np.ones((len(q), 1))], 1) @ M[0]
            if np.linalg.matrix_rank(np.concatenate([w[q], np.ones((len(q), 1))], 1)) < 3 or abs(fit - a[:, POS]).max() > .6: continue
            if not covered(np.array([(cu + .95 * ru * np.cos(x), cv + .95 * rv * np.sin(x)) for x in np.arange(12) * np.pi / 6]), v[t[reg == g]][:, :, UV] - np.floor(a[:, UV].mean(0))): continue
            nor = a[0, NOR]; an = np.arange(parts) * 2 * np.pi / parts; rows = []; shift = a[0, UV] - w[q[0]]
            for k, (s, h) in enumerate(line):
                uv = np.stack([cu + ru * s * np.cos(an), cv + rv * s * np.sin(an)], 1); r = np.tile(a[0], (parts, 1)); mid = np.array([cu, cv, 1]) @ M[0]; r[:, POS] = np.concatenate([uv, np.ones((parts, 1))], 1) @ M[0] + h * nor; r[:, UV] = uv + shift
                i, j = max(k - 1, 0), min(k + 1, len(line) - 1); R = np.linalg.norm(np.array([ru, 0, 0]) @ M[0]); slope = np.array([(line[j][0] - line[i][0]) * R, line[j][1] - line[i][1]]); slope = slope / (np.linalg.norm(slope) + 1e-9)
                side = unit(r[:, POS] - h * nor - mid) if s else np.zeros((parts, 3)); r[:, NOR] = unit(nor * abs(slope[0]) - side * slope[1] * .7 + .25 * nor); rows.append(r)
            i = np.arange(parts); j = (i + 1) % parts; new = [np.stack([x, y, z], 1) + n for k in range(len(rows) - 1) for x, y, z in ((k * parts + i, (k + 1) * parts + i, (k + 1) * parts + j), (k * parts + i, (k + 1) * parts + j, k * parts + j))]
            r = np.concatenate(rows); q3 = np.concatenate(new)
            if (face_normals(r, q3[-1:] - n) @ nor)[0] * np.sign(f[reg == g][0] @ nor) < 0: q3 = q3[:, ::-1]
            out.append(r); tri.append(q3); n += len(r)
    return np.concatenate(out), np.concatenate(tri)


def covered(c, W):
    """whether all the points lie on the triangles, both on the texture"""
    d = np.roll(W, -1, 1) - W; e = c[:, None, None] - W[None]; z = d[None, ..., 0] * e[..., 1] - d[None, ..., 1] * e[..., 0]
    return ((z > -1e-6).all(2) | (z < 1e-6).all(2)).any(1).all()


def slabs(v, t, boxes, slope=.4):
    """adds boards, keys and panels on flat surfaces: (left, top, right, bottom, height) on the texture. A board that ends at the edge of its surface goes
    round the corner, over the one on the next surface."""
    reg = charts(v, t); out, tri, n = [v], [t], len(v); f = face_normals(v, t); per = texel(v, t)
    for g in np.unique(reg):
        T = t[reg == g]; q = np.unique(T); a = v[q]
        if len(q) < 3 or np.ptp(a[:, NOR], axis=0).max() > .02: continue
        shift = np.floor(a[:, UV].mean(0)); w = a[:, UV] - shift; lo, hi = w.min(0), w.max(0); one = np.concatenate([w, np.ones((len(q), 1))], 1)
        if np.linalg.matrix_rank(one, 1e-3) < 3: continue
        M = np.linalg.lstsq(one, a[:, POS], rcond=None)[0]
        if abs(one @ M - a[:, POS]).max() > .6: continue
        U, V = M[0], M[1]; lu, lv = np.linalg.norm(U), np.linalg.norm(V); nor = a[0, NOR]; W = v[T][:, :, UV] - shift
        for b in boxes:
            h = b[4]; l, r = np.maximum(b[:2], lo), np.minimum(b[2:4], hi)
            if (r - l).min() < 1.5e-3: continue
            c = l + (r - l) * np.array([(x, y) for x in (.04, .5, .96) for y in (.04, .5, .96)])
            if not covered(c, W): continue
            size = np.array([lu, lv]); past = max(h - slope, .6 * h); over = [np.where(l - lo < 2e-3, past, 0) / size, np.where(hi - r < 2e-3, past, 0) / size]; e = min(slope, .3 * ((r - l) * size).min(), h) / size
            rows = []; box = lambda p, q: np.array([[p[0], p[1]], [q[0], p[1]], [q[0], q[1]], [p[0], q[1]]]); L, R = l - over[0], r + over[1]
            for p, q2, y in ((L, R, -.05), (L, R, h - min(slope, h)), (L + e, R - e, h)): uv = box(p, q2); x = np.tile(a[0], (4, 1)); x[:, POS] = np.concatenate([uv, np.ones((4, 1))], 1) @ M + y * nor; x[:, UV] = np.clip(uv, l, r) + shift; rows.append(x)
            sides = [unit(-V), unit(U), unit(V), unit(-U)]; new = []; faces = []

            def quad(x, normals):
                m = sum(len(y) for y in new); y = np.array(x); y[:, NOR] = normals; new.append(y); k = np.array([[0, 1, 2], [0, 2, 3]]); faces.append((k if np.cross(y[1, :3] - y[0, :3], y[2, :3] - y[0, :3]) @ np.mean(normals, 0) * flip > 0 else k[:, ::-1]) + m)
            flip = 1 if f[reg == g][0] @ nor > 0 else -1; quad(rows[2], [nor] * 4)
            for i in range(4): j = (i + 1) % 4; s = sides[i]; quad([rows[0][i], rows[0][j], rows[1][j], rows[1][i]], [s] * 4); quad([rows[1][i], rows[1][j], rows[2][j], rows[2][i]], [s, s, nor, nor])
            out += new; tri += [k + n for k in faces]; n += sum(len(y) for y in new)
    return np.concatenate(out), np.concatenate(tri)


def texel(v, t):
    """how many units one whole width of the texture is"""
    a = v[t[:, 1]] - v[t[:, 0]]; b = v[t[:, 2]] - v[t[:, 0]]; A = np.linalg.norm(np.cross(a[:, :3], b[:, :3]), axis=1).sum(); B = abs(a[:, 6] * b[:, 7] - a[:, 7] * b[:, 6]).sum()
    return max(B, 1e-9) and (A / max(B, 1e-9)) ** .5


def wrapped(v, t):
    """texture positions between 0 and 1: each triangle by itself, for vertices that belong to one triangle"""
    w = v[:, UV].copy(); w[t.ravel()] -= np.repeat(np.floor(v[t][:, :, UV].mean(1)), 3, 0); return w


def beveled(v, t, r=.6, least=28):
    """rounds the edges between surfaces by r, or less on a small piece"""
    p = weld(v); reg = regions(v, t, p); E = edges(t, p); n = v[:, NOR]; hard = {}; f = face_normals(v, t)
    if (f * n[t[:, 0]]).sum(1).mean() < 0: f = -f
    count = {}
    for e, s in E.items():
        if len(s) != 2 or reg[s[0][0]] == reg[s[1][0]]: continue
        (i, _), (j, _) = s; far = v[[x for x in t[j] if p[x] not in e][0], :3] - v[t[i, 0], :3] if any(p[x] not in e for x in t[j]) else np.zeros(3); hard[e] = f[i] @ f[j] < math.cos(math.radians(least)) and f[i] @ far < -1e-3
    if not any(hard.values()): return v, t
    single = {e for e, s in E.items() if len(s) == 1 or len(s) > 2}; tri_n = np.cross(v[t[:, 1], :3] - v[t[:, 0], :3], v[t[:, 2], :3] - v[t[:, 0], :3])
    # what each surface has at each place: the edges around it
    rim = {}
    for e, s in E.items():
        if e in hard or e in single:
            for i, k in s: a, b = v[t[i, k], :3], v[t[i, (k + 1) % 3], :3]; m = unit(np.cross(f[i], b - a)); m = m if m @ (v[t[i, (k + 2) % 3], :3] - a) > 0 else -m; [rim.setdefault((reg[i], q), []).append((m, 1. if hard.get(e) else 0., i)) for q in e]
    touched = {q for e, h in hard.items() if h for q in e}; J = {}
    for _ in range(6):
        inset = {}
        for (g, q), s in rim.items():
            if q in touched: M = np.array([m for m, _, _ in s]); inset[g, q] = np.linalg.lstsq(M, np.array([w for _, w, _ in s]) * r, rcond=.3)[0]
        w = v.copy(); put = {}
        for i, q in enumerate(t):
            for k in q:
                d = inset.get((reg[i], p[k]))
                if d is not None: put[k] = d
        for k, d in put.items(): w[k, POS] += d - (d @ n[k]) * n[k]
        new = np.cross(w[t[:, 1], :3] - w[t[:, 0], :3], w[t[:, 2], :3] - w[t[:, 0], :3]); area = (tri_n ** 2).sum(1)
        bad = ((new * tri_n).sum(1) < .03 * area) & (area > 1e-6)
        if not bad.any(): break
        r *= .6
    else: return v, t
    # the texture moves with the surface
    grad = {}
    for i, q in enumerate(t):
        if not any(k in put for k in q): continue
        a, b = v[q[1]] - v[q[0]], v[q[2]] - v[q[0]]; G = np.linalg.pinv(np.stack([a[:3], b[:3]])) @ np.stack([a[UV], b[UV]])
        for k in q:
            if k in put: grad.setdefault(k, []).append((np.linalg.norm(tri_n[i]), G))
    for k, s in grad.items(): z = sum(a for a, _ in s) or 1; w[k, UV] += put[k] @ (sum(a * G for a, G in s) / z)
    out = list(w); tri = t.tolist(); place = {q: v[i, :3] for i, q in enumerate(p)}; mids = {}; ends = {}
    for e, s in E.items():
        if e not in hard: continue
        for q in e:
            pair = []
            for i, k in s: c = t[i, k] if p[t[i, k]] == q else t[i, (k + 1) % 3]; pair.append((w[c, :3], n[c]))
            a, b = pair; half = math.acos(max(-1, min(1, float(a[1] @ b[1])))) / 2; Q = (a[0] + b[0]) / 2 - place[q]
            g = .5 if half < .1 else (1 / math.cos(min(half, 1.4)) - 1) / math.tan(min(half, 1.4)) / math.sin(half)
            mids[e, q] = place[q] + Q * g, unit(a[1] + b[1]) if hard[e] else None; ends.setdefault(q, []).append(e)
    tip = {}
    for q, s in ends.items():
        M = [mids[e, q][0] for e in s]; N = [mids[e, q][1] for e in s if mids[e, q][1] is not None]
        if len(s) == 2:
            tip[q] = np.mean(M, 0), unit(np.sum(N, 0)) if N else None
            for e in s: mids[e, q] = (tip[q][0], mids[e, q][1])
        else: tip[q] = place[q] + (np.mean(M, 0) - place[q]) * (2.1 if len(s) == 3 else 1.6 if len(s) > 3 else 1), unit(np.sum(N, 0)) if N else None

    def add(k, x):
        q = v[k].copy(); q[POS] = x[0]
        if x[1] is not None and x[1] @ q[NOR] > .05: q[NOR] = x[1]
        out.append(q); return len(out) - 1
    for e, s in E.items():
        if e not in hard: continue
        for i, k in s:
            a, b = t[i, k], t[i, (k + 1) % 3]; ma, mb = add(a, mids[e, p[a]]), add(b, mids[e, p[b]]); tri += [(b, a, ma), (b, ma, mb)]
            for c, m, first in ((a, ma, True), (b, mb, False)):
                if len(ends[p[c]]) != 2: z = add(c, tip[p[c]]); tri.append((c, z, m) if first else (c, m, z))
    return np.array(out), np.array(tri)


def finer(v, t, bevel=.6, boxes=None, slope=.5, step=13, most=5, turn=40, ribs=None, soft=0, rings=None):
    """all of it: v in the game's coordinates"""
    mid = v[:, :3].mean(0); v = v.astype(float).copy(); v[:, :3] -= mid; v, t = solid_(v, t); parts = sheets(v, t)
    if len(parts) > 1:
        out, tri, n = [], [], 0
        for q in parts: ids, q = np.unique(q, return_inverse=True); a, b = finer(v[ids], q.reshape(-1, 3), bevel, boxes, slope, step, most, turn, ribs, soft, rings); out.append(a); tri.append(b + n); n += len(a)
        v = np.concatenate(out); v[:, :3] += mid; return v, np.concatenate(tri)
    if soft: v, t = softened(v, t, soft)
    v, t = corners(v, t, max(turn, soft)); v = v if soft else smoothed(v, t)
    if ribs: v, t, s = lined(v, t, ribs, slope)
    if most > 1: v, t = rounded(v, t, step, most)
    if ribs: v, t = raised(v, t, ribs, s)
    v, t = stitched(v, t); flat = v, t
    if bevel: v, t = beveled(v, t, bevel)
    for make, what in ((slabs, boxes), (studs, rings)):                      # parts of their own, on the flat surfaces as they were
        if what: a, b = make(*flat, what); k = len(flat[1]); m = len(flat[0]); v, t = np.concatenate([v, a[m:]]), np.concatenate([t, b[k:] - m + len(v)])
    v = upright(v); v, t = compact(v, t); v[:, :3] += mid
    return v, t
