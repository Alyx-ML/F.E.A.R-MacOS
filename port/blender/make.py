#!/usr/bin/env python3
"""Makes new weapons, finer gloves and sleeves, finer people, and finer things in the levels for a player's own copy of F.E.A.R., as two archives that the port loads after
the game's. Nothing of the game is in this folder, but what this writes holds the game's artwork: keep it on your Mac. The app does this by itself when
it is set up.

    python3 make.py <game folder> [output archive]

Needs numpy, scipy, opencv-python and Pillow. model00p.py reads and writes the models, solid.py makes the weapons from the files named after them,
refine.py the shapes of the hands, people.py those of people, fewer.py leaves out what does not show, detail.py their maps, levels.py and props.py what stands in the levels, and scene.py shows the results in Blender. Without an output archive it goes where the app
looks for it: ~/Library/Application Support/FEAR Native/Models/FEARMacModels.Arch00. The one with the levels, FEARMacProps.Arch00, is beside it. What is
up to date is not made again."""
import importlib, io, os, re, shutil, sys
from concurrent.futures import ProcessPoolExecutor, as_completed
import numpy as np
from PIL import Image
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)), os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools')]
import archive, detail, finish, levels, ltar, model00p, pack, people, refine, solid

PLAYER, ARMS, SKIN, HH = 'chars/models/player.model00p', 'chars/skins/player_new_%s.dds', 'guns/skins_pv/%s_%s.dds', 'guns/models_hh/%s.model00p'

# Where a new weapon goes in the game's model. levels: for each distance the meshes that can hold it; a part goes to the first that knows its joint. own:
# parts that stay in a mesh of their own. far: the joint that stands in where the game's far model does without one. hide: what the new shape replaces.
# dark: a pane that keeps its place, but shows a dark spot of the new texture. mark: what stays of the hidden meshes, above and in front of here: the red mark of
# a sight, which shines in the color it has in the game. skin: the name of the textures; none: maps that the new ones do without.
WEAPONS = dict(
    pistol=dict(models=['pistol', 'ldpistol', 'rdpistol'], skin='pistol', levels=[(0, 3), (1, 4), (2, 5)], second=lambda part: part not in ('frame', 'slide')),
    smg=dict(models=['submachinegun'], skin='smg', levels=[(3,), (4,), (5,)], hide=(0, 1, 2), dark=(6, 7), none='i', mark=(16.9, 5)),
    assaultrifle=dict(models=['assaultrifle'], skin='assaultrifle3', levels=[(3,), (4,), (5,)], hide=(0, 1, 2)),
    shotgun=dict(models=['shotgun'], skin='shotgun', levels=[(0,), (1,), (2,)], hide=(3, 4, 5)),
    semiauto=dict(models=['semiauto'], skin='semiauto', levels=[(3, 0), (4, 1), (5, 2)], hide=(6,), none='a'),
    nailgun=dict(models=['nailgun'], skin='nailgun', levels=[(2,), (3,)]),
    plasmagun=dict(models=['plasmagun'], skin='plasmagun', levels=[(2, 0), (3, 1)]),
    cannon=dict(models=['cannon', 'cannon_turret'], skin='cannon2', levels=[(6, 2), (7, 3)], hide=(8, 9), far=dict(Cannon_Shell1='Cannon_Loader', Cannon_Shell2='Cannon_Offset', Cannon_Hammer='Cannon_Offset')),
    missilelauncher=dict(models=['missilelauncher'], skin='missilelauncher', levels=[(0,), (1,)], none='m', shines=True),
    stun=dict(models=['stun', 'guns/projectiles/models/frag.model00p'], skin='stun', levels=[(0,)], own=dict(lever=1), none='m', shines=True, relief=1024, pickup='guns/materials/grenade_pu.mat00'),
    proxgrenade=dict(models=['proxgrenade'], skin='proxgrenade', levels=[(1,)], own=dict(drum=0, clip=2, ends=2), relief=1024),
    remotecharge=dict(models=['remotecharge'], skin='remotecharge', levels=[(0,)], relief=1024),
    remotedetonator=dict(models=['remotedetonator'], skin='remotedetonator', levels=[(0,)], own=dict(button=1), none='e', relief=1024))


def picture(dds):
    return np.asarray(Image.open(io.BytesIO(dds)).convert('RGBA')).copy()


def like(alpha, shape):
    return np.asarray(Image.fromarray(alpha).resize((shape[1], shape[0]), Image.BICUBIC))


def small(a, size):
    import cv2
    return a if a.shape[0] <= size else cv2.resize(a.astype('f4'), (size, size), interpolation=cv2.INTER_AREA)


def empty_spot(name, size=256):
    """the middle of the largest place on the texture that no part uses, and how far it reaches"""
    import cv2
    z = np.load(os.path.join(solid.HERE, name + '.npz')); used = np.ones((size + 2, size + 2), 'u1'); used[1:-1, 1:-1] = 0
    for k in range(3): cv2.fillPoly(used, list((z['v%d' % k][:, 6:8][z['t%d' % k]] * size + .5).round().astype('i4')), 1); [cv2.polylines(used, [q], True, 1, 2) for q in (z['v%d' % k][:, 6:8][z['t%d' % k]] * size + .5).round().astype('i4')]
    d = cv2.distanceTransform(1 - used, cv2.DIST_L2, 5); y, x = np.unravel_index(d.argmax(), d.shape); return (x - .5) / size, (y - .5) / size, d.max() / size


def old_finish(get, w, gun):
    """the finish of the game's own weapon"""
    k = w['models'][0]; m = model00p.Model(get(k if '/' in k else HH % k)[1]); skin = lambda k: picture(get(SKIN % (w['skin'], k))[1])
    return finish.Finish([m.mesh(i) for i in sorted(set(w['levels'][0]) | set(w.get('own', {}).values()))], skin('d')[..., :3], skin('s'), .5 * solid.scale(gun) ** .5)


def glow(get, path, a):
    """a weapon to pick up glows by its highlights: as bright as the ones of the game's texture"""
    return (a[..., :3] * np.clip(picture(get(path)[1])[..., :3].mean() / max(a[..., :3].mean(), 1), 1, 5)).clip(0, 255)


def with_weapon(name, w, m, color):
    """the model with the new weapon in place of its meshes"""
    gun = importlib.import_module(name); z = np.load(os.path.join(solid.HERE, name + '.npz')); joints = [j.name for j in m.joints]; new = {}; put = {}
    for level, meshes in enumerate(w['levels']):
        for number, (part, _, joint, _) in enumerate(gun.PARTS):
            if 'own' in w and part in w['own']: i = w['own'][part]
            elif 'second' in w: i = meshes[w['second'](part)]
            else: i = next((i for i in meshes if joints.index(joint) in m.meshes[i].joints), None)
            j = joints.index(joint)
            if i is None and joint in w.get('far', {}): j = joints.index(w['far'][joint]); i = next(i for i in meshes if j in m.meshes[i].joints)
            if i is None: i = meshes[0]
            own = m.meshes[i].joints; put.setdefault((level, i), {})[number] = own.index(j) if j in own else 0
    for (level, i), parts in put.items():
        v, t = z['v%d' % level], z['t%d' % level]; part = v[:, 14].astype(int); f = t[np.isin(part[t[:, 0]], list(parts))]
        if not len(f): continue
        ids, f = np.unique(f, return_inverse=True); q = v[ids]; r = np.zeros(len(q), model00p.VERTEX)
        for k, a, b in (('pos', 0, 3), ('normal', 3, 6), ('uv', 6, 8), ('tangent', 8, 11), ('binormal', 11, 14)): r[k] = q[:, a:b]
        r['joints'][:, 0] = np.array([parts.get(k, 0) for k in range(len(gun.PARTS))])[part[ids]]; r['weights'][:, 2] = 255; new[i] = r, f.reshape(-1, 3)
        m.meshes[i].material = 0
    for i in list(w.get('hide', ())) + [i for l in w['levels'] for i in l if i not in new]:                      # a mesh cannot be empty: a triangle without a size, inside
        v, _ = m.mesh(i); r = v[:3].copy(); r['pos'] = z['v0'][:, :3].mean(0); new[i] = r, np.array([[0, 1, 2]]); m.meshes[i].material = 0
    for i in w.get('hide', ()) if 'mark' in w else ():
        v, t = m.mesh(i); t = t[(v['pos'][t] > (-99, *w['mark'])).all((1, 2))]
        if len(t): v = v.copy(); v['uv'] = empty_spot(name)[:2]; new[i] = v, t
    if 'dark' in w:
        c = small(color.max(-1), 64).copy(); c[[0, -1]] = c[:, [0, -1]] = 255; y, x = np.unravel_index(c.argmin(), c.shape)
        for i in w['dark']: v, t = m.mesh(i); v = v.copy(); v['uv'] = (x + .5) / 64, (y + .5) / 64; new[i] = v, t
    return m.with_meshes(new)


def weapon(job):
    """the files of one weapon"""
    name, game = job; w = WEAPONS[name]; get = lambda n: ltar.newest(game, n); out = []; gun = importlib.import_module(name); c, s, n, light = solid.maps(gun, old=old_finish(get, w, gun)); gloss = s[..., 3]
    for k in w['models']:
        k = k if '/' in k else HH % k; e = get(k)
        if not e: raise SystemExit('%s is not in the game folder' % k)
        out.append((k, with_weapon(name, w, model00p.Model(e[1]), c)))
    q = small(np.dstack([n, gloss]), w.get('relief', 2048)); v = q[..., :3] / 127.5 - 1; q = np.dstack([(v / np.linalg.norm(v, axis=-1, keepdims=True) + 1) * 127.5, q[..., 3]]); skin = lambda k: SKIN % (w['skin'], k)
    out += [(skin('d'), detail.dxt5(np.dstack([c, gloss]))), (skin('n'), detail.dds(q)), (skin('s'), detail.dxt5(s))]
    if w.get('shines'): out.append((skin('e'), detail.dxt5(small(np.dstack([light, gloss * 0 + 255]), 1024))))
    if 'mark' in w:                                            # the spot shines as the old mark does
        m = model00p.Model(get(HH % w['models'][0])[1]); v, t = m.mesh(w['hide'][0]); e = picture(get(skin('e'))[1]); t = t[(v['pos'][t] > (-99, *w['mark'])).all((1, 2))]; at = (v['uv'][t].mean(1) % 1 * e.shape[0]).astype(int); red = np.median(e[at[:, 1], at[:, 0], :3], 0)
        x, y, r = empty_spot(name); u, v = np.meshgrid(*[(np.arange(256) + .5) / 256] * 2); on = np.maximum(abs(u - x), abs(v - y)) < .6 * r; out.append((skin('e'), detail.dxt5(np.dstack([on[..., None] * red, np.full(on.shape, 255.)]))))
    for k in w.get('none', ''): out.append((skin(k), detail.dxt5(np.dstack([np.zeros((4, 4, 3)), np.full((4, 4), 255)]))))
    for mat in sorted(e for e in ('guns/materials/%s_pu.mat00' % k for k in {name, w['skin']} | ({'submachinegun'} if name == 'smg' else set()) | ({'cannon'} if name == 'cannon' else set())) if get(e)):
        d = get(mat)[1]; paths = {p.lower(): p for p in re.findall(rb'[\w\\ .-]+\.dds', d, re.I)}; hit = [p for p in paths.values() if p.lower().endswith(('\\%s_s.dds' % w['skin']).encode())]
        if len(hit) == 1:
            to = skin('pickup').replace('/', '\\').encode(); old, new = (len(x).to_bytes(2, 'little') + x for x in (hit[0], to))
            if d.count(old) == 1: out += [(mat, d.replace(old, new)), (skin('pickup'), detail.dxt5(small(np.dstack([glow(get, skin('s'), s), gloss]), 1024)))]
        if any(p.endswith(('\\%s_pu_d.dds' % w['skin']).encode()) for p in paths): out.append((skin('pu_d'), detail.dxt5(small(np.dstack([glow(get, skin('pu_d'), c), gloss]), 1024))))
    if w.get('pickup'):                                        # this pickup shows the texture of another, older grenade: it does not fit
        d = get(w['pickup'])[1]
        for old, new in ((b'guns\\skins_pv\\grenade.dds', 'pickup'), (b'Tex\\flat_normal_map.dds', 'n')):
            if d.count(old) != 1: raise SystemExit('%s is not as expected' % w['pickup'])
            to = skin(new).replace('/', '\\').encode(); d = d.replace(len(old).to_bytes(2, 'little') + old, len(to).to_bytes(2, 'little') + to)
        out += [(w['pickup'], d), (skin('pickup'), detail.dxt5(small(np.dstack([glow(get, skin('d'), c), gloss]), 1024)))]
    print(name, ', '.join('%s %.1f MB' % (os.path.basename(k), len(d) / 1e6) for k, d in out), flush=True)
    return out


def arms(game):
    """finer hands and sleeves"""
    get = lambda n: ltar.newest(game, n)[1]; maps = {ARMS % k: picture(get(ARMS % k)) for k in 'dns'}; flat = lambda n: maps[n][..., :3] / 127.5 - 1; m = model00p.Model(get(PLAYER)); new = {}
    for i in (2, 5, 7):                                        # the body, the right and the left hand of the player's own view
        v, t = m.mesh(i); x = refine.Fine(v, t)
        arm = np.array([any(k in m.joints[j].name for k in ('arm', 'hand', 'shoulder')) for j in m.meshes[i].joints])
        x.divide((lambda p, w: np.where(w @ arm[:w.shape[1]] > .02, 1.02, 3.5)) if i == 2 else lambda p, w: .45)
        print('player', i, x.shape(refine.inside(flat(ARMS % 'n'), v['uv'].astype(float), t), smooth=.02, even=0 if i == 2 else 2), flush=True)
        new[i] = refine.rows(x, model00p.VERTEX), x.tri
    n, s = detail.arms(maps[ARMS % 'd'], maps[ARMS % 'n'], maps[ARMS % 's'])
    return [(PLAYER, m.with_meshes(new)), (ARMS % 'n', detail.dds(np.dstack([n, like(maps[ARMS % 'n'][..., 3], n.shape)]))), (ARMS % 's', detail.dds(s))]


def part(job):
    """one weapon, one person, or the arms, into an archive of its own: what is done stays done if the player quits"""
    name, game, path = job
    if os.path.exists(path): return name
    if name in people.PEOPLE: get = lambda n: ltar.newest(game, n)[1]; made = people.person(name, get, lambda n: picture(get(n)).astype('f4'))
    else: made = arms(game) if name == 'arms' else weapon((name, game))
    archive.write(path, made)
    return name


def workers():
    """each needs up to four processors and three gigabytes"""
    return max(1, min(4, os.cpu_count() // 4, os.sysconf('SC_PAGE_SIZE') * os.sysconf('SC_PHYS_PAGES') // (6 << 30)))


def main():
    args = [a for a in sys.argv[1:] if a != '--progress']; told = len(args) < len(sys.argv) - 1            # --progress: for the launcher
    if len(args) not in (1, 2): raise SystemExit(__doc__)
    game = args[0]; path = os.path.abspath(args[1] if len(args) == 2 else os.path.expanduser('~/Library/Application Support/FEAR Native/Models/FEARMacModels.Arch00'))
    os.makedirs(os.path.dirname(path), exist_ok=True); os.nice(10)                                         # the Mac stays usable meanwhile
    guns = not pack.current(game, path); share = .85 if guns else 0; tell = lambda part, what: told and print('PROGRESS %.3f %s' % (min(part, .995), what), flush=True)
    if guns: make_weapons(game, path, lambda n, of: tell(share * n / of, 'Making the weapons and people: %d of %d' % (min(n + 1, of), of)))
    if not pack.current(game, pack.beside(path), True):
        say = lambda part: tell(share + (1 - share) * part, 'Making the levels finer: %d%%' % (part * 100)); say(0)
        print('%s: %d levels, %.1f MB' % (pack.beside(path), levels.make(game, pack.beside(path), say), os.path.getsize(pack.beside(path)) / 1e6))


def make_weapons(game, path, say):
    parts = '%s.parts-%s' % (path, pack.stamp(game)); os.makedirs(parts, exist_ok=True); names = ['arms', *people.PEOPLE, *WEAPONS]; at = lambda n: os.path.join(parts, n + '.Arch00'); say(0, len(names))
    with ProcessPoolExecutor(workers()) as pool:
        for n, f in enumerate(as_completed([pool.submit(part, (n, game, at(n))) for n in names]), 1): f.result(); say(n, len(names))
    made = []
    for n in names: f, entries = ltar.read(at(n)); made += [(e[0], ltar.data(f, e)) for e in entries]
    archive.write(path, made); pack.finished(game, path); shutil.rmtree(parts)
    print('%s: %d files, %.1f MB' % (path, len(made), os.path.getsize(path) / 1e6))


if __name__ == '__main__':
    main()
