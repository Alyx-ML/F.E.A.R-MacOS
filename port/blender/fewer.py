"""Takes triangles out of a fine mesh (refine.Fine) where they show nothing. Points are merged into a neighbor, so the ones that stay are exactly as
they were. What a merge costs is measured with Garland and Heckbert's quadrics over the place, the place on the texture, the normal and the joints'
weights at once: flat parts lose nearly everything, and folds, edges and round outlines keep what they need."""
import numpy as np
import scipy.sparse as sp
from refine import unit


def quadrics(X, tri, area):
    """for each triangle, the squared distance from its plane in all the dimensions: A, b, c"""
    p = X[tri[:, 0]]; a = unit(X[tri[:, 1]] - p); d = X[tri[:, 2]] - p; b = unit(d - (d * a).sum(1)[:, None] * a); pa, pb = (p * a).sum(1), (p * b).sum(1)
    A = np.eye(X.shape[1])[None] - a[:, :, None] * a[:, None] - b[:, :, None] * b[:, None]
    return A * area[:, None, None], (pa[:, None] * a + pb[:, None] * b - p) * area[:, None], ((p * p).sum(1) - pa ** 2 - pb ** 2) * area


def edges(P, m):
    """the directed edges of the points' triangles: from, to, key, and how many triangles each has"""
    a, b = P[:, [0, 1, 2]].T.ravel(), P[:, [1, 2, 0]].T.ravel(); key = np.minimum(a, b) * m + np.maximum(a, b); u, n = np.unique(key, return_counts=True)
    return a, b, key, u, n


def fewer(x, far, texture=.25, normal=.4, joints=2., rim=4., lock=None, rounds=80):
    """far: how much the surface may change, in game units; the others: how much a difference in them counts beside a distance"""
    P = x.wid[x.tri]; m = int(x.wid.max()) + 1; tri = x.tri.copy(); pos = np.zeros((m, 3)); pos[x.wid] = x.pos; far = np.broadcast_to(np.asarray(far, float), (m,))
    c = np.cross(x.pos[tri[:, 1]] - x.pos[tri[:, 0]], x.pos[tri[:, 2]] - x.pos[tri[:, 0]]); area = np.linalg.norm(c, axis=1) / 2
    d1, d2 = x.uv[tri[:, 1]] - x.uv[tri[:, 0]], x.uv[tri[:, 2]] - x.uv[tri[:, 0]]; per = (area.sum() / max(abs(d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0]).sum() / 2, 1e-9)) ** .5
    mix = np.random.default_rng(1).standard_normal((x.w.shape[1], 4)) / 2; X = np.concatenate([x.pos, x.uv * per * texture, x.n * normal, x.w @ mix * joints], 1); D = X.shape[1]
    X = X - X.mean(0); n = len(X); A = np.zeros((n, D, D)); B = np.zeros((n, D)); C = np.zeros(n); W = np.zeros(n)
    qa, qb, qc = quadrics(X, tri, area)
    for k in range(3): np.add.at(A, tri[:, k], qa / 3); np.add.at(B, tri[:, k], qb / 3); np.add.at(C, tri[:, k], qc / 3); np.add.at(W, tri[:, k], area / 3)
    # rims, and cuts in the texture, keep their line
    a, b, key, u, cnt = edges(P, m); va, vb = tri[:, [0, 1, 2]].T.ravel(), tri[:, [1, 2, 0]].T.ravel(); vk = np.minimum(va, vb).astype(np.int64) * n + np.maximum(va, vb); _, i, c2 = np.unique(vk, return_inverse=True, return_counts=True); cut = c2[i.ravel()] == 1
    e = X[vb, :3] - X[va, :3]; l = np.linalg.norm(e, axis=1); q = unit(np.cross(e, np.tile(unit(c), (3, 1)))); s = np.flatnonzero(cut & (l > 1e-9)); w = rim * l[s] ** 2; d = -(q[s] * X[va[s], :3]).sum(1)
    for v in (va[s], vb[s]):
        np.add.at(A[:, :3, :3], v, q[s][:, :, None] * q[s][:, None] * w[:, None, None]); np.add.at(B[:, :3], v, q[s] * (d * w)[:, None]); np.add.at(C, v, d * d * w)
    lock = np.zeros(m, bool) if lock is None else lock.copy(); lock[a[cnt[np.searchsorted(u, key)] > 2]] = True; lock[b[cnt[np.searchsorted(u, key)] > 2]] = True
    for turn in range(rounds):
        P = x.wid[tri]; a, b, key, u, cnt = edges(P, m); va, vb = tri[:, [0, 1, 2]].T.ravel(), tri[:, [1, 2, 0]].T.ravel(); one = cnt[np.searchsorted(u, key)] == 1
        rimmed = np.zeros(m, bool); rimmed[a[one]] = rimmed[b[one]] = True; a, b, va, vb, one = (np.concatenate(z) for z in ((a, b), (b, a), (va, vb), (vb, va), (one, one)))
        _, i = np.unique(va.astype(np.int64) * n + vb, return_index=True); a, b, va, vb, one = a[i], b[i], va[i], vb[i], one[i]
        ok = ~lock[a] & (~rimmed[a] | one); a, b, va, vb = a[ok], b[ok], va[ok], vb[ok]
        # every corner at a needs exactly one at b that it is joined to
        used = np.unique(np.stack([x.wid[tri.ravel()], tri.ravel()], 1), axis=0)[:, 0]; corners = np.bincount(used, minlength=m); pair, i = np.unique(a.astype(np.int64) * m + b, return_inverse=True); i = i.ravel(); have = np.bincount(i); pa, pb = pair // m, pair % m
        _, j, z = np.unique(i.astype(np.int64) * n + va, return_inverse=True, return_counts=True); twice = np.bincount(i, z[j.ravel()] > 1) > 0; good = (have == corners[pa]) & ~twice
        # their neighbors in common are those across the edge's triangles, or the merge would pinch the surface
        N = sp.csr_matrix((np.ones(2 * len(u)), (np.concatenate([u // m, u % m]), np.concatenate([u % m, u // m]))), (m, m)); S = (N @ N).multiply(N).tocsr(); S.sort_indices(); r = np.repeat(np.arange(m), np.diff(S.indptr)) * np.int64(m) + S.indices; at = np.searchsorted(r, pair).clip(0, len(r) - 1); common = np.where(r[at] == pair, S.data[at], 0)
        good &= common == cnt[np.searchsorted(u, np.minimum(pa, pb) * m + np.maximum(pa, pb))]
        cost = np.zeros(len(va)); size = np.zeros(len(va))
        for s in range(0, len(va), 40000):
            f, t = va[s:s + 40000], vb[s:s + 40000]; Y = X[t]; cost[s:s + 40000] = np.einsum('ni,ni->n', np.einsum('nij,nj->ni', A[f], Y) + 2 * B[f], Y) + C[f]; size[s:s + 40000] = W[f]
        cost = np.bincount(i, cost) / np.maximum(np.bincount(i, size), 1e-12); good &= cost <= far[pa] ** 2 * min(1, .1 + turn / 12)
        s = np.flatnonzero(good)
        # no triangle may turn over or become a splinter
        order = np.argsort(P.ravel(), kind='stable'); start = np.searchsorted(P.ravel()[order], np.arange(m + 1)); k = np.diff(start)[pa[s]]; own = np.repeat(np.arange(len(s)), k); corner = order[np.repeat(start[pa[s]], k) + np.arange(k.sum()) - np.repeat(np.cumsum(k) - k, k)]
        T = P[corner // 3]; stays = (T != pb[s][own][:, None]).all(1); own, corner, T = own[stays], corner[stays], T[stays]; O = pos[T]; Z = O.copy(); Z[np.arange(len(T)), corner % 3] = pos[pb[s][own]]
        area2 = lambda q: np.cross(q[:, 1] - q[:, 0], q[:, 2] - q[:, 0]); o, z = area2(O), area2(Z); lo, lz = np.linalg.norm(o, axis=1), np.linalg.norm(z, axis=1); shape = lambda q, l: l / np.maximum(((np.roll(q, -1, 1) - q) ** 2).sum((1, 2)), 1e-12)
        wrong = ((o * z).sum(1) < .6 * lo * lz) | (shape(Z, lz) < np.minimum(.06, .7 * shape(O, lo))); s = s[np.bincount(own, wrong, len(s)) == 0]
        if not len(s): break
        s = s[np.lexsort((cost[s], pa[s]))]; s = s[np.unique(pa[s], return_index=True)[1]]
        rank = np.full(m, np.inf); rank[pa[s]] = np.argsort(np.argsort(cost[s], kind='stable'), kind='stable'); low = rank.copy(); f, t = u // m, u % m       # merges far enough from each other to be done at once
        for _ in range(2): z = low.copy(); np.minimum.at(z, f, low[t]); np.minimum.at(z, t, low[f]); low = z
        s = s[rank[pa[s]] == low[pa[s]]]; pick = np.zeros(len(pair), bool); pick[s] = True; f, t = va[pick[i]], vb[pick[i]]
        for Q in (A, B, C, W): np.add.at(Q, t, Q[f])
        to = np.arange(n); to[f] = t; tri = to[tri]; T = x.wid[tri]; tri = tri[(T[:, 0] != T[:, 1]) & (T[:, 1] != T[:, 2]) & (T[:, 2] != T[:, 0])]
        if turn > 12 and len(s) < .002 * len(np.unique(T)): break
    keep = np.unique(tri); to = np.zeros(n, int); to[keep] = np.arange(len(keep)); x.tri = to[tri]
    for k in ('pos', 'n', 'uv', 't', 'b', 'w', 'at', 'known', 'wid'):
        if hasattr(x, k): setattr(x, k, getattr(x, k)[keep])
    x.wid = np.unique(x.wid, return_inverse=True)[1].ravel(); return x
