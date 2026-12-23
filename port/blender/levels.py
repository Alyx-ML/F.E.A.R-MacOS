"""Puts the finer furniture of props.py into the levels. A level holds all it shows in one list of vertices, one of triangles and a table of meshes. The new
shapes are added to the ends of the lists and the table then points to them, so the rest of a level stays as it is, with what stops the player and the bullets.

The levels are far too large to keep a second time. So the archive that this writes has only what is new, and says where in the game's own archives the rest is.
The port's runtime puts the two together when the game reads (api_kernel32_io.c)."""
import collections, os, re, shutil, struct, sys
from concurrent.futures import ProcessPoolExecutor, as_completed
import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
from scipy.spatial import cKDTree
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)), os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools')]
import archive, ltar, pack, props

LEVEL = re.compile(r'worlds/release(xp2?)?/[^/]+\.world00p$', re.I)                       # the ones for several players are left alone: all of them must have the same
MOST = 65000                                                                               # a mesh numbers its vertices with 16 bits


class Level:
    """the parts of a level that this needs. record: first, count, stride, index, base, triangles, material, joints, layout"""
    def __init__(self, b, table=None):
        self.b = b; version = struct.unpack_from('<I', b, 0)[0]; self.at = r = struct.unpack_from('<I', b, 4)[0]; h = struct.unpack_from('<15I', b, r); n = h[2]; self.vb, self.ib = h[13:]
        if version != 113: raise ValueError('a level of another kind')
        self.v0 = r + 60; self.i0 = self.v0 + self.vb; at = self.i0 + self.ib; key = struct.pack('<I', n)
        while table is None:                                                              # the first mesh has the first vertices and triangles
            at = b.index(key, at); w = struct.unpack_from('<9I', b, at + 4)
            if w[0] == 0 and 12 <= w[2] < 200 and w[3] == 0 and w[7] < 256: break
            at += 1
        at = table or at + 4; self.table = at; self.meshes = []; self.records = []
        for _ in range(n): w = struct.unpack_from('<9I', b, at); self.records.append(at); self.meshes.append(w); at += 36 + w[7]
        if sum(m[5] for m in self.meshes) * 6 > self.ib: raise ValueError('more triangles than the level holds')
        self.materials = []; name = re.compile(rb'[ -~]{5,200}\.mat00$', re.I)
        for x in range(at, at + 400000):
            k = struct.unpack_from('<H', b, x)[0]
            if 5 < k < 200 and name.match(b[x + 2:x + 2 + k]): break
        while True:
            k = struct.unpack_from('<H', b, x)[0]; s = b[x + 2:x + 2 + k]
            if not s.lower().endswith(b'.mat00'): break
            self.materials.append(s.decode('latin1')); x += 2 + k

    def mesh(self, i):
        """its vertices as bytes and its triangles"""
        _, _, stride, start, base, n, *_ = self.meshes[i]; t = np.frombuffer(self.b, '<u2', n * 3, self.i0 + start * 2).astype(int).reshape(-1, 3); lo, hi = t.min(), t.max()
        return np.frombuffer(self.b, 'u1', (hi - lo + 1) * stride, self.v0 + (base + lo) * stride).reshape(-1, stride), t - lo


def pieces(v, t):
    """the triangles of each connected piece"""
    p = np.unique(np.round(v[:, :3], 2), axis=0, return_inverse=True)[1].ravel()[t]; n = p.max() + 1
    l = connected_components(coo_matrix((np.ones(2 * len(p)), (np.r_[p[:, 0], p[:, 1]], np.r_[p[:, 1], p[:, 2]])), (n, n)), directed=False)[1][p[:, 0]]
    o = np.argsort(l, kind='stable'); return np.split(o, np.flatnonzero(np.diff(l[o])) + 1)


def finer(rows, t, how, known):
    """the mesh with finer pieces, None if it stays as it is"""
    v = rows[:, :56].copy().view('<f4').astype(float); more = rows[:, 56:]; out = []; tri = []; n = 0; changed = False; todo = pieces(v, t)
    for k, g in enumerate(todo):
        ids, q = np.unique(t[g], return_inverse=True); q = q.reshape(-1, 3); a = v[ids]; at = np.round(a[:, :3].min(0)); a = a.copy(); a[:, :3] -= at; key = (np.round(a[:, :8], 2) + 0.).tobytes(), q.tobytes(), id(how)
        if key not in known: known[key] = props.piece(a, q, how)
        w, f = known[key]; rest = sum(len(x) for x in todo[k + 1:]) * 3 if n > MOST // 3 else 0
        if n + len(w) + min(rest, len(rows)) > MOST: w, f = a, q
        changed |= len(f) != len(q); x = np.zeros((len(w), rows.shape[1]), 'u1'); w = w.copy(); w[:, :3] += at; x[:, :56] = w.astype('<f4').view('u1').reshape(len(w), 56)
        if more.shape[1]: x[:, 56:] = more[ids][cKDTree(a[:, :3]).query(w[:, :3] - at)[1]]
        out.append(x); tri.append(f + n); n += len(w)
    return (np.concatenate(out), np.concatenate(tri)) if changed and n <= 65535 else None


def changed(b):
    """the new level as a list of new bytes and (from, to) of the old one, and what was done"""
    L = Level(b); known = {}; verts, index = [], []; vb, ib = L.vb, L.ib; table = bytearray(b[L.table:L.records[-1] + 36]); done = collections.Counter()
    for i, m in enumerate(L.meshes):
        if m[2] not in (56, 60) or m[6] >= len(L.materials) or not m[5]: continue
        how = props.rule(L.materials[m[6]])
        if how is None: continue
        rows, t = L.mesh(i); new = finer(rows, t, how, known)
        if new is None: continue
        rows, t = new; pad = -vb % m[2]; verts += [bytes(pad), rows.tobytes()]; index.append(t.astype('<u2').tobytes())
        struct.pack_into('<6I', table, L.records[i] - L.table, (vb + pad) // m[2], len(rows), m[2], ib // 2, (vb + pad) // m[2], len(t)); vb += pad + rows.size; ib += t.size * 2; done['meshes'] += 1; done['triangles'] += len(t); done['before'] += m[5]
    if not index: return None, done
    pad = -ib % 4; index.append(bytes(pad)); ib += pad; head = bytearray(b[:20]); more = vb - L.vb + ib - L.ib
    for at in (8, 12, 16): struct.pack_into('<I', head, at, struct.unpack_from('<I', b, at)[0] + more)
    done['bytes'] = more
    return [bytes(head), (20, L.at + 52), struct.pack('<2I', vb, ib), (L.v0, L.i0), b''.join(verts), (L.i0, L.i0 + L.ib), b''.join(index), (L.i0 + L.ib, L.table), bytes(table), (L.records[-1] + 36, len(b))], done


def joined(b, parts): return b''.join(p if isinstance(p, bytes) else b[p[0]:p[1]] for p in parts)


def levels(game):
    """(archive, entry) of every level for one player: of the game and of the expansions in its folder"""
    found = {}
    for d in (game, os.path.join(game, 'FEARXP'), os.path.join(game, 'FEARXP2')):
        if not os.path.isdir(d): continue
        try: names = ltar.archive_list(d)
        except FileNotFoundError: continue
        for n in names:
            p = os.path.normpath(os.path.join(d, n.replace('\\', '/')))
            if not os.path.isfile(p): continue
            f, entries = ltar.read(p); f.close()
            for e in entries:
                if LEVEL.search(e[0]): found[e[0].lower()] = p, e
    return [found[k] for k in sorted(found)]


def one(job):
    """the new parts of one level, in a file of their own: what is done stays done if the player quits. -> (path in the archive, contents) or None"""
    path, entry, new = job; f = open(path, 'rb'); b = ltar.data(f, entry); f.close(); done = new + '.txt'
    if not os.path.exists(done):
        parts, _ = changed(b); lines = []; at = 0
        with open(new, 'wb') as f:
            for p in parts or ():
                if isinstance(p, bytes): f.write(p); lines.append('new %d %d' % (at, at + len(p))); at += len(p)
                else: lines.append('old %d %d' % p)
        with open(done + '.tmp', 'w') as f: f.write('\n'.join(lines))
        os.replace(done + '.tmp', done)
    out = []
    for l in open(done).read().split('\n'):
        if l: k, a, z = l.split(); out.append((new, int(a), int(z), True) if k == 'new' else (path, entry[1] + int(a), entry[1] + int(z)))
    return (entry[0], out) if out else None


def make(game, path, say=lambda part: None):
    """the archive with all levels. say: hears how much is done, from 0 to 1"""
    todo = [(p, e) for p, e in levels(game) if not e[4]]                                   # a compressed one cannot be read in pieces; the game has none
    parts = '%s.parts-%s' % (path, pack.stamp(game, True)); os.makedirs(parts, exist_ok=True); made = []; size = sum(e[3] for _, e in todo); past = 0
    with ProcessPoolExecutor(max(1, min(6, os.cpu_count() // 2, os.sysconf('SC_PAGE_SIZE') * os.sysconf('SC_PHYS_PAGES') // (2 << 30)))) as pool:
        jobs = {pool.submit(one, (p, e, os.path.join(parts, '%d' % i))): e for i, (p, e) in enumerate(todo)}
        for f in as_completed(jobs): made.append(f.result()); past += jobs[f][3]; say(past / size)
    made = sorted(m for m in made if m)
    if not made: raise SystemExit('no levels in %s' % game)
    archive.write_joined(path, made); pack.finished(game, path, True); shutil.rmtree(parts); return len(made)
