#!/usr/bin/env python3
"""Makes finer models of the pistol, the gloves and the sleeves from a player's own copy of F.E.A.R., as an archive that the port loads
after the game's. Nothing of the game is in this folder, and what this writes is the game's artwork: keep it on your Mac.

    python3 make.py <game folder> [output archive]

Needs numpy, scipy, opencv-python and Pillow. model00p.py reads and writes the models, refine.py makes the shapes, detail.py the maps,
and scene.py shows the results in Blender. Without an output archive it goes where the app looks for it:
~/Library/Application Support/FEAR Native/Models/FEARMacModels.Arch00"""
import io, os, struct, sys
import numpy as np
from PIL import Image
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)), os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools')]
import archive, detail, ltar, model00p, refine

PISTOL, PLAYER = 'guns/models_hh/pistol.model00p', 'chars/models/player.model00p'
GUN, ARMS = 'guns/skins_pv/pistol_%s.dds', 'chars/skins/player_new_%s.dds'


def picture(dds):
    return np.asarray(Image.open(io.BytesIO(dds)).convert('RGBA')).copy()


def like(alpha, shape):
    return np.asarray(Image.fromarray(alpha).resize((shape[1], shape[0]), Image.BICUBIC))


def files(game):
    def get(name):
        e = ltar.newest(game, name)
        if not e: raise SystemExit('%s is not in the game folder' % name)
        return e[1]
    maps = {n % k: picture(get(n % k)) for n in (GUN, ARMS) for k in 'dns'}
    flat = lambda n: maps[n][..., :3] / 127.5 - 1
    out, fine = [], {}

    m = model00p.Model(get(PISTOL)); new = {}
    for i, size in ((0, .6), (3, .4)):                         # the two meshes seen from nearby
        v, t = m.mesh(i); x = refine.Fine(v, t)
        x.faces(refine.inside(flat(GUN % 'n'), x.uv, t)); x.divide(lambda p, w: size); print('pistol', i, x.rounded(), flush=True)
        new[i] = refine.rows(x, model00p.VERTEX), x.tri; fine[i] = dict(uv=x.uv, tri=x.tri, pos=x.pos)
    out.append((PISTOL, m.with_meshes(new)))

    m = model00p.Model(get(PLAYER)); new = {}
    for i in (2, 5, 7):                                        # the body, the right and the left hand of the player's own view
        v, t = m.mesh(i); x = refine.Fine(v, t)
        arm = np.array([any(k in m.joints[j].name for k in ('arm', 'hand', 'shoulder')) for j in m.meshes[i].joints])
        x.divide((lambda p, w: np.where(w @ arm[:w.shape[1]] > .02, 1.02, 3.5)) if i == 2 else lambda p, w: .45)
        print('player', i, x.shape(refine.inside(flat(ARMS % 'n'), v['uv'].astype(float), t), smooth=.02, even=0 if i == 2 else 2), flush=True)
        new[i] = refine.rows(x, model00p.VERTEX), x.tri
    out.append((PLAYER, m.with_meshes(new)))

    n, s = detail.arms(maps[ARMS % 'd'], maps[ARMS % 'n'], maps[ARMS % 's'])
    out += [(ARMS % 'n', detail.dds(np.dstack([n, like(maps[ARMS % 'n'][..., 3], n.shape)]))), (ARMS % 's', detail.dds(s))]
    n, s, _ = detail.pistol(maps[GUN % 'd'], maps[GUN % 'n'], maps[GUN % 's'], fine)
    out += [(GUN % 'n', detail.dds(np.dstack([n, like(maps[GUN % 'n'][..., 3], n.shape)]))), (GUN % 's', detail.dds(s))]
    return out


def main():
    if len(sys.argv) not in (2, 3): raise SystemExit(__doc__)
    path = sys.argv[2] if len(sys.argv) == 3 else os.path.expanduser('~/Library/Application Support/FEAR Native/Models/FEARMacModels.Arch00')
    made = files(sys.argv[1])
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    archive.write(path, made)
    print('%s: %d files, %.1f MB' % (path, len(made), os.path.getsize(path) / 1e6))


if __name__ == '__main__':
    main()
