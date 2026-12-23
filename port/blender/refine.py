"""Finer meshes for the game's models. The artists made their normal maps from detailed sculptures; the game has only the coarse
meshes. Here the shape that the map describes is put back into the mesh: its triangles are divided, and the new vertices are moved
until the surface has the slopes of the map. Each new vertex keeps the texture place, joints and tangent frame that the coarse
triangle has at its spot, so the game's own maps still fit, and the animations as well."""
import numpy as np
import scipy.sparse as sp
import scipy.sparse.linalg as spl


def weld(pos, eps=1e-3):
    _, first, wid = np.unique(np.round(pos / eps).astype(np.int64), axis=0, return_index=True, return_inverse=True)
    return wid.ravel(), first


def sample(img, uv):
    """bilinear, repeated; img: float h w c"""
    h, w = img.shape[:2]
    x = uv[:, 0] * w - .5; y = uv[:, 1] * h - .5
    x0 = np.floor(x).astype(int); y0 = np.floor(y).astype(int); fx = (x - x0)[:, None]; fy = (y - y0)[:, None]
    a = lambda i, j: img[(y0 + j) % h, (x0 + i) % w]
    return (a(0, 0) * (1 - fx) + a(1, 0) * fx) * (1 - fy) + (a(0, 1) * (1 - fx) + a(1, 1) * fx) * fy


def unit(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-12)


def mapped(img, uv, n, t, b, flip=1):
    """model space normals of a normal map; img in -1..1"""
    m = sample(img, uv)
    return unit(m[:, :1] * t + flip * m[:, 1:2] * b + m[:, 2:3] * n), np.linalg.norm(m, axis=1)


def inside(img, uv, tri):
    """the map with everything outside the triangles' pieces of it, and the blurred rims, filled in from the nearest good pixel"""
    from PIL import Image, ImageDraw
    from scipy import ndimage as nd
    h, w = img.shape[:2]; k = 4
    pic = Image.new('L', (w * k, h * k)); d = ImageDraw.Draw(pic)
    for a in uv[tri]:
        o = np.floor(a.mean(0))
        d.polygon([(float((x - o[0]) * w * k), float((y - o[1]) * h * k)) for x, y in a], fill=1)
    c = np.asarray(pic, float).reshape(h, k, w, k).mean((1, 3))
    full = c > .97; good = nd.binary_erosion(full, np.ones((3, 3)), border_value=1)
    lab, n = nd.label(c > .3)                                  # pieces too thin to have an inner part keep what they have
    has = nd.maximum(good, lab, np.arange(n + 1)) > 0
    good |= full & ~has[lab]
    has = nd.maximum(good, lab, np.arange(n + 1)) > 0
    good |= (c > .3) & ~has[lab]
    i = nd.distance_transform_edt(~good, return_distances=False, return_indices=True)
    return img[i[0], i[1]]


class Fine:
    """a mesh being divided. Corners: rows of vertices as the game has them (split where the texture is cut); wid: which are one point"""

    def __init__(self, v, t):
        self.pos = v['pos'].astype(float); self.n = v['normal'].astype(float); self.uv = v['uv'].astype(float)
        self.t = v['tangent'].astype(float); self.b = v['binormal'].astype(float)
        bad = ~(np.isfinite(self.t).all(1) & np.isfinite(self.b).all(1))      # a few vertices have no tangent: any will do
        self.odd = int(bad.sum()); side = np.where(np.abs(self.n[bad, :1]) < .9, [[1., 0, 0]], [[0, 1., 0]])
        self.t[bad] = unit(np.cross(self.n[bad], side)); self.b[bad] = np.cross(self.n[bad], self.t[bad])
        self.tri = np.asarray(t, int); self.wid, first = weld(self.pos); self.pos = self.pos[first][self.wid]
        self.known = np.ones(len(v), bool)
        n = int(v['joints'].max()) + 1
        self.w = np.zeros((len(v), n))
        for k, c in enumerate((2, 1, 0, 3)):
            np.add.at(self.w, (np.arange(len(v)), v['joints'][:, k]), v['weights'][:, c] / 255.0)
        a = self.wid[self.tri]                                  # triangles without area
        ok = (a[:, 0] != a[:, 1]) & (a[:, 1] != a[:, 2]) & (a[:, 2] != a[:, 0])
        self.tri = self.tri[ok]; self.src = np.arange(len(self.tri)); self.coarse = self.tri.copy(); self.at = self.pos.copy()

    def divide(self, longest, img=None, least=0, bend=.12):
        """longest: function(points, joints' weights) -> the length an edge may have there; least: where the map img bends"""
        for _ in range(14):
            e = np.concatenate([self.tri[:, [0, 1]], self.tri[:, [1, 2]], self.tri[:, [2, 0]]])
            mid = (self.pos[e[:, 0]] + self.pos[e[:, 1]]) / 2
            self.mid_uv = (self.uv[e[:, 0]] + self.uv[e[:, 1]]) / 2
            lim = longest(mid, (self.w[e[:, 0]] + self.w[e[:, 1]]) / 2)
            if img is not None:
                N = np.zeros((self.wid.max() + 1, 3)); np.add.at(N, self.wid, mapped(img, self.uv, self.n, self.t, self.b)[0]); N = unit(N)
                fn = unit(np.cross(self.pos[self.tri[:, 1]] - self.pos[self.tri[:, 0]], self.pos[self.tri[:, 2]] - self.pos[self.tri[:, 0]]))
                off = np.zeros(len(N)); np.maximum.at(off, self.wid[self.tri].ravel(), 1 - (np.repeat(fn, 3, 0) * N[self.wid[self.tri].ravel()]).sum(1))
                a, b = self.wid[e[:, 0]], self.wid[e[:, 1]]
                lim = np.where((1 - (N[a] * N[b]).sum(1) > bend) | (np.maximum(off[a], off[b]) > 2 * bend), least, lim)
            both = np.sort(self.wid[e], axis=1); both = np.unique(both[:, 0] * (int(self.wid.max()) + 1) + both[:, 1], return_inverse=True)[1].ravel()      # the same on both sides of an edge
            low = np.full(both.max() + 1, np.inf); np.minimum.at(low, both, lim * np.ones(len(e))); lim = low[both]
            long = np.linalg.norm(self.pos[e[:, 0]] - self.pos[e[:, 1]], axis=1) > lim
            if not long.any(): break
            nt = len(self.tri); I = self.src; ids = []; u = np.sort(e, axis=1); key = u[:, 0] * (len(self.pos) + 1) + u[:, 1]
            k, first, inv = np.unique(key[long], return_index=True, return_inverse=True)
            ends = u[long][first]; base = len(self.pos)
            half = np.full(len(e), -1); half[long] = base + inv.ravel()
            for f in ('pos', 'n', 'uv', 't', 'b', 'w', 'at'):
                a = getattr(self, f); setattr(self, f, np.concatenate([a, (a[ends[:, 0]] + a[ends[:, 1]]) / 2]))
            self.known = np.concatenate([self.known, np.zeros(len(ends), bool)])
            we = np.sort(self.wid[ends], axis=1); wk = we[:, 0] * (int(self.wid.max()) + 2) + we[:, 1]
            _, wi = np.unique(wk, return_inverse=True)
            self.wid = np.concatenate([self.wid, self.wid.max() + 1 + wi.ravel()])
            h = half.reshape(3, nt).T; out = []; n = (h >= 0).sum(1)
            out.append(self.tri[n == 0]); ids.append(I[n == 0])
            for r in range(3):                                 # turned so that the first edge is the divided (or the whole) one
                T = np.roll(self.tri, -r, 1); H = np.roll(h, -r, 1)
                s = (n == 1) & (H[:, 0] >= 0); a, b, c = T[s].T; m = H[s, 0]
                out += [np.stack([a, m, c], 1), np.stack([m, b, c], 1)]; ids += [I[s]] * 2
                s = (n == 2) & (H[:, 0] < 0); a, b, c = T[s].T; m, q = H[s, 1], H[s, 2]
                p = self.pos; first_way = np.linalg.norm(p[a] - p[m], axis=1) <= np.linalg.norm(p[b] - p[q], axis=1)
                out.append(np.stack([m, c, q], 1)); ids += [I[s]] * 3
                out += [np.where(first_way[:, None], np.stack([a, b, m], 1), np.stack([a, b, q], 1)),
                        np.where(first_way[:, None], np.stack([a, m, q], 1), np.stack([b, m, q], 1))]
            s = n == 3; a, b, c = self.tri[s].T; x, y, z = h[s].T
            out += [np.stack([a, x, z], 1), np.stack([x, b, y], 1), np.stack([z, y, c], 1), np.stack([x, y, z], 1)]; ids += [I[s]] * 4
            self.tri = np.concatenate(out); self.src = np.concatenate(ids)

    def faces(self, img, angle=65, lean=.5):
        """for machined things: which edges of the coarse mesh are round ones. Sets the normals at its triangles' corners, which are
        shared across round edges only, and returns points along the hard edges"""
        T = self.wid[self.coarse]; C = self.at[self.coarse]; fn = np.cross(C[:, 1] - C[:, 0], C[:, 2] - C[:, 0]); area = np.linalg.norm(fn, axis=1); fn = unit(fn)
        E = {}
        for i, a in enumerate(T):
            for k in range(3): E.setdefault((min(a[k], a[(k + 1) % 3]), max(a[k], a[(k + 1) % 3])), []).append((i, k))
        q = lambda a, i, w: (a[self.coarse[i]] * np.asarray(w)[:, None]).sum(0)[None]
        hard = []; ends_of = {}; group = np.arange(3 * len(T))
        def find(x):
            while group[x] != x: group[x] = group[group[x]]; x = group[x]
            return x
        for e, sides in E.items():
            ends = self.at[self.coarse[sides[0][0]][[sides[0][1], (sides[0][1] + 1) % 3]]]
            if len(sides) == 2:
                (i, a), (j, b) = sides; c = float(np.clip(fn[i] @ fn[j], -1, 1)); d = np.degrees(np.arccos(c))
                if d < 1: smooth = True
                elif d > angle or min(area[i], area[j]) < 1e-6: smooth = False
                else:
                    l = []
                    for (m, k), o in (((i, a), j), ((j, b), i)):
                        w = np.zeros(3); w[k] = w[(k + 1) % 3] = .38; w[(k + 2) % 3] = .24
                        n, _ = mapped(img, q(self.uv, m, w), q(self.n, m, w), q(self.t, m, w), q(self.b, m, w)); side = unit(fn[o] - c * fn[m])
                        l.append(np.degrees(np.arctan2(n[0] @ side, n[0] @ fn[m])) / (d / 2))
                    smooth = np.mean(l) > lean
                if smooth:                                     # the corners at both ends of the edge belong together
                    for v in e: group[find(3 * i + int(np.flatnonzero(T[i] == v)[0]))] = find(3 * j + int(np.flatnonzero(T[j] == v)[0]))
                    continue
            ends_of.setdefault(e[0], []).append(e[1]); ends_of.setdefault(e[1], []).append(e[0])
            hard.append(ends[0] + np.linspace(0, 1, max(2, int(np.linalg.norm(ends[1] - ends[0]) / .05)))[:, None] * (ends[1] - ends[0]))
        g = np.array([find(x) for x in range(len(group))]); X = C; u = unit(np.roll(X, -1, 1) - X); v = unit(np.roll(X, 1, 1) - X)
        wide = np.arccos(np.clip((u * v).sum(2), -1, 1)).ravel(); N = np.zeros((len(group), 3)); np.add.at(N, g, np.repeat(fn, 3, 0) * wide[:, None])
        self.corners = unit(N[g]).reshape(-1, 3, 3); self.flat = fn; self.curved = ((self.corners * fn[:, None]).sum(2) < .999).any(1)
        self.edges = len(hard), len(E)
        self.lines = ends_of
        return np.concatenate(hard)

    def rounded(self, most=.12, reach=.3, bend=42):
        """moves the points onto curved patches over the coarse triangles (Vlachos et al., Curved PN Triangles). Flat faces and straight
        edges stay as they are; a hard edge follows the line in which the two round faces beside it meet. most: the farthest a
        patch's control point may be from the triangle, as a part of the edge; reach: in game units"""
        T = self.wid[self.coarse]; C = self.at[self.coarse]; N = self.corners
        have = {}
        for i, a in enumerate(T):
            for k in range(3): have.setdefault((min(a[k], a[(k + 1) % 3]), max(a[k], a[(k + 1) % 3])), []).append(i)
        point = np.zeros((self.wid.max() + 1, 3)); point[self.wid] = self.at; along = {}
        for v, ends in self.lines.items():                      # hard edges that go on in nearly the same direction are one curved line
            d = unit(point[ends] - point[v]); c = d @ d.T; free = set(range(len(ends)))
            for x in np.argsort(c, axis=None):
                a, b = divmod(int(x), len(ends))
                if c[a, b] > -np.cos(np.radians(bend)): break
                if a in free and b in free: along[v, ends[a]] = unit(d[a] - d[b]); along[v, ends[b]] = unit(d[b] - d[a]); free -= {a, b}
        def control(i, k, l):                                   # near corner k, on the way to corner l
            p, d, n = C[i, k], C[i, l] - C[i, k], N[i, k]
            other = [j for j in have[(min(T[i, k], T[i, l]), max(T[i, k], T[i, l]))] if j != i]
            m = N[other[0], int(np.flatnonzero(T[other[0]] == T[i, k])[0])] if len(other) == 1 else n
            t = along.get((T[i, k], T[i, l]))
            o = t * (t @ d) if t is not None else d - (d @ n) * n if m @ n > .9999 else d
            off = o - d; r = np.linalg.norm(off); q = np.linalg.norm(d); L = 3 * min(most * q, reach) * np.clip((7 - q) / 3, 0, 1)
            return p + (d + off * min(1, L / max(r, 1e-9))) / 3
        B = np.zeros((len(T), 10, 3))                           # 300 030 003 210 120 021 012 102 201 111
        for i in range(len(T)):
            c = [control(i, k, l) for k, l in ((0, 1), (1, 0), (1, 2), (2, 1), (2, 0), (0, 2))]
            e = sum(c) / 6; v = C[i].sum(0) / 3; B[i] = [*C[i], *c, e + (e - v) / 2]
        P = np.zeros((self.wid.max() + 1, 3)); n = np.zeros(len(P)); o = self.src; A = C[o]; a, b = A[:, 1] - A[:, 0], A[:, 2] - A[:, 0]
        for k in range(3):
            p = self.at[self.tri[:, k]] - A[:, 0]; aa, ab, bb, pa, pb = (a * a).sum(1), (a * b).sum(1), (b * b).sum(1), (p * a).sum(1), (p * b).sum(1)
            d = aa * bb - ab * ab; v = (bb * pa - ab * pb) / np.maximum(d, 1e-14); w = (aa * pb - ab * pa) / np.maximum(d, 1e-14); u = 1 - v - w
            f = np.stack([u ** 3, v ** 3, w ** 3, 3 * u * u * v, 3 * u * v * v, 3 * v * v * w, 3 * v * w * w, 3 * u * w * w, 3 * u * u * w, 6 * u * v * w], 1)
            q = (B[o] * f[:, :, None]).sum(1); g = self.wid[self.tri[:, k]]; ok = d > 1e-10; np.add.at(P, g[ok], q[ok]); np.add.at(n, g[ok], 1)
        was = np.zeros_like(P); was[self.wid] = self.at; P = np.where(n[:, None] > 0, P / np.maximum(n, 1)[:, None], was)
        self.pos = P[self.wid]; far = np.linalg.norm(P - was, axis=1)
        return dict(points=len(P), triangles=len(self.tri), vertices=len(self.pos), moved=np.percentile(far, [50, 90, 99, 100]).round(3).tolist())

    def shape(self, img, hold=.02, corner=.5, limit=1.2, smooth=.01, crisp=0, sigma=.3, even=0, stay=None, goal=None):
        """moves the points until the surface has the slopes of the map. hold, corner: how much new points and the coarse mesh's own
        stay in place; limit: the farthest, in game units; stay, goal: for some points, how much they keep to a place of their own
        and how far that is from where they are"""
        P0 = np.zeros((self.wid.max() + 1, 3)); P0[self.wid] = self.pos
        own = np.zeros(len(P0), bool); own[self.wid[self.known]] = True
        T = self.wid[self.tri]; V = self.tri
        q = lambda a: a[V].mean(1)
        fn = np.cross(P0[T[:, 1]] - P0[T[:, 0]], P0[T[:, 2]] - P0[T[:, 0]]); area = np.linalg.norm(fn, axis=1) / 2; fn = unit(fn)
        N, sure = mapped(img, q(self.uv), q(self.n), q(self.t), q(self.b))
        ok = (sure > .8) & (sure < 1.15) & ((N * fn).sum(1) > .25) & (area > 1e-7)
        N = np.where(ok[:, None], N, unit(q(self.n)))
        w = np.where(ok, 1., .1)
        if crisp:                                              # evens out faces and keeps the edges between them
            inc = sp.csr_matrix((np.ones(3 * len(T)), (np.repeat(np.arange(len(T)), 3), T.ravel())))
            near = (inc @ inc.T).tocoo(); a, b = near.row, near.col
            for _ in range(crisp):
                k = area[b] * w[b] * np.exp(-((N[a] - N[b]) ** 2).sum(1) / (2 * sigma ** 2))
                N = unit(np.stack([np.bincount(a, k * N[b, c], len(T)) for c in range(3)], 1))
        m = len(P0); n3 = len(T)
        rows, i, j = np.arange(3 * n3), np.concatenate([T[:, 0], T[:, 1], T[:, 2]]), np.concatenate([T[:, 1], T[:, 2], T[:, 0]])
        NN = np.concatenate([N] * 3); L = np.linalg.norm(P0[i] - P0[j], axis=1); W = np.sqrt(np.concatenate([w] * 3) * np.concatenate([area] * 3)) / np.maximum(L, 1e-6)
        c = np.concatenate([3 * j, 3 * j + 1, 3 * j + 2, 3 * i, 3 * i + 1, 3 * i + 2]); x = (W[:, None] * NN).T.ravel()
        A = sp.csr_matrix((np.concatenate([x, -x]), (np.tile(rows, 6), c)), (3 * n3, 3 * m))
        rhs = -W * (NN * (P0[j] - P0[i])).sum(1)
        mass = np.zeros(m)
        for k in range(3): np.add.at(mass, T[:, k], area / 3)
        G = sp.csr_matrix((np.concatenate([np.ones(3 * n3), -np.ones(3 * n3)]), (np.concatenate([rows, rows]), np.concatenate([j, i]))), (3 * n3, m))
        stay = np.zeros(m) if stay is None else stay; pull = 0 if goal is None else ((mass * stay)[:, None] * goal).ravel()
        K = sp.kron(sp.diags(mass * (np.where(own, corner, hold) + stay)) + smooth * (G.T @ G), sp.identity(3)).tocsr() + A.T @ A
        d = K.diagonal(); h, _ = spl.cg(K, A.T @ rhs + pull, rtol=1e-5, maxiter=4000, M=sp.diags(1 / d))
        res = A @ h - rhs; h = h.reshape(-1, 3); far = np.linalg.norm(h, axis=1)
        P = P0 + h * np.minimum(1, limit / np.maximum(far, 1e-9))[:, None]
        if even:                                               # takes the teeth off edges; the second, negative step keeps the size
            X = sp.csr_matrix((np.ones(6 * n3), (np.concatenate([i, j]), np.concatenate([j, i]))), (m, m)); X.data[:] = 1
            X = sp.diags(1 / np.asarray(X.sum(1)).ravel()) @ X
            for _ in range(even):
                k = (stay < 1)[:, None]; P = P + .5 * k * (X @ P - P); P = P - .52 * k * (X @ P - P)
        self.moved = far; self.pos = P[self.wid]
        f2 = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]]); folded = int(((f2 * fn).sum(1) < .1 * np.linalg.norm(f2, axis=1)).sum())
        size = (W ** 2 * L ** 2).sum()
        e = np.sort(np.concatenate([T[:, [0, 1]], T[:, [1, 2]], T[:, [2, 0]]]), 1); _, c = np.unique(e[:, 0] * m + e[:, 1], return_counts=True)
        return dict(open=int((c == 1).sum()), folded=folded, points=m, triangles=n3, vertices=len(self.pos), moved=np.percentile(far, [50, 90, 99, 100]).round(3).tolist(),
                    before=round(float(np.sqrt((rhs ** 2).sum() / size)), 4), after=round(float(np.sqrt((res ** 2).sum() / size)), 4))


def rows(x, dtype):
    """vertices as the game has them. The first joint is a vertex's first byte, its weight the third: weights are colors, blue first"""
    v = np.zeros(len(x.pos), dtype)
    v['pos'] = x.pos; v['normal'] = x.n; v['uv'] = x.uv; v['tangent'] = x.t; v['binormal'] = x.b
    order = np.argsort(-x.w, 1, 'stable')[:, :3]               # the first three; more do not occur in the game's own
    w = np.take_along_axis(x.w, order, 1) if x.w.shape[1] >= 3 else np.pad(np.take_along_axis(x.w, order, 1), ((0, 0), (0, 3 - x.w.shape[1])))
    order = np.pad(order, ((0, 0), (0, 3 - order.shape[1])))
    w = np.round(w / w.sum(1, keepdims=True) * 255).astype(int); w[:, 0] += 255 - w.sum(1)
    order[w == 0] = 0
    for k, c in enumerate((2, 1, 0)): v['weights'][:, c] = w[:, k]; v['joints'][:, k] = order[:, k]
    return v
