"""The finish of the game's own weapon - how dark each part is, how shiny, where the paint has come off - for the new one in its place. It is read from
the player's copy when the weapon is made (make.py); solid.py then draws it anew, with the detail of the new texture."""
import numpy as np

LIGHT = 1.17                                                   # the old colors have the shade of corners in them, the new ones get their own
MIRROR, SHARP = (.45, .35), (112, .30)                         # how much of the old highlight the new steel mirrors: at least, and more where the old one did; its gloss alike


class Finish:
    def __init__(self, meshes, color, spec, reach, points=260000):
        """meshes: (vertices, triangles) of the game's weapon; color, spec: its textures (rgb and gloss); reach: over what length tones are evened out"""
        from scipy.spatial import cKDTree
        rng = np.random.default_rng(5); place = []; way = []; uv = []; area = []
        for v, t in meshes:
            p = v['pos'][t].astype(float); n = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0]); a = np.linalg.norm(n, axis=1) / 2
            place.append(p); way.append(n / np.maximum(2 * a, 1e-12)[:, None]); uv.append(v['uv'][t].astype(float)); area.append(a)
        place, way, uv, area = (np.concatenate(k) for k in (place, way, uv, area)); f = rng.choice(len(area), points, p=area / area.sum()); a, b = rng.random((2, points, 1)); far = a + b > 1; a, b = np.where(far, 1 - a, a), np.where(far, 1 - b, b)
        mix = lambda k: k[f][:, 0] * (1 - a - b) + k[f][:, 1] * a + k[f][:, 2] * b
        p, n, q = mix(place), way[f], mix(uv); front = np.concatenate([self.read(color, q)[:, :3], self.read(spec, q)], 1)
        self.reach = reach; self.tree = cKDTree(self.key(p, n)); self.bright = front[:, :3] @ (.3, .59, .11)
        few = rng.choice(points, points // 7, replace=False); _, near = cKDTree(self.key(p, n)).query(self.key(p, n)[few], 160, distance_upper_bound=reach, workers=-1)
        tone = np.empty((len(few), 7), 'f4')
        for i in range(0, len(few), 4000):                     # the middle of what is around: neither letters nor scratches count
            k = near[i:i + 4000]; x = np.where((k < points)[..., None], front[np.minimum(k, points - 1)], np.nan); tone[i:i + 4000] = np.nanmedian(x, axis=1)
        self.tone = tone; self.slow = cKDTree(self.key(p, n)[few])

    def key(self, p, n): return np.hstack([p, n * 1.4 * self.reach]).astype('f4')                                           # what faces elsewhere is far away

    @staticmethod
    def read(a, uv):
        from scipy.ndimage import map_coordinates
        h, w = a.shape[:2]; at = np.stack([(uv[:, 1] % 1) * h - .5, (uv[:, 0] % 1) * w - .5]); return np.stack([map_coordinates(a[..., k].astype('f4'), at, order=1, mode='grid-wrap') for k in range(a.shape[-1])], 1)

    def __call__(self, p, n):
        """for places on the new weapon: color, highlight, gloss, and how much brighter than its surroundings the old texture is there"""
        q = self.key(p, n); d, i = self.slow.query(q, 6, workers=-1); w = 1 / (d + .15 * self.reach) ** 2; w = (w / w.sum(1, keepdims=True)).astype('f4'); t = (self.tone[i] * w[..., None]).sum(1)
        d, i = self.tree.query(q, 3, workers=-1); w = 1 / (d + .02 * self.reach); b = (self.bright[i] * w).sum(1) / w.sum(1); return t[:, :3], t[:, 3:6], t[:, 6], b - t[:, :3] @ np.array((.3, .59, .11), 'f4')
