"""Finer people: the three who brief the player. Their heads, hands, clothes and gear get the shape that their own normal maps describe
(refine.py), and what those maps cannot say is modelled here. The joints, the texture places and the maps stay those of the game."""
import cv2
import numpy as np
import model00p, refine, fewer

# What lies on the clothes, as outlines on twice the size of the texture, with its height in game units (about a centimeter). An outline is moved to the
# nearest edge in the picture. metal: boxes in which everything as bright as that belongs to a buckle or to letters.
JANKOWSKI = [
    (.7, (85, 105, 150, 105, 163, 150, 160, 255, 140, 275, 110, 270, 95, 240, 92, 150)), (.7, (342, 120, 430, 120, 415, 180, 410, 250, 395, 272, 355, 272, 342, 240)),
    (.35, (192, 268, 318, 266, 312, 308, 192, 312)), (.35, (95, 318, 190, 305, 320, 305, 415, 318, 390, 372, 250, 358, 120, 375)),
    (.9, (118, 378, 250, 360, 390, 375, 405, 410, 392, 470, 380, 484, 130, 484, 112, 465, 100, 410)),
    (.6, (40, 520, 60, 514, 455, 514, 468, 535, 455, 566, 55, 566)), (.4, (212, 516, 295, 516, 295, 572, 212, 572)), (.3, (160, 514, 176, 514, 176, 570, 160, 570)), (.3, (330, 514, 346, 514, 346, 570, 330, 570)),
    (.7, (710, 90, 770, 85, 800, 170, 805, 215, 770, 222, 750, 205, 735, 150)), (.7, (975, 85, 1050, 85, 1020, 150, 1000, 215, 975, 224, 938, 210, 950, 150)),
    (.8, (805, 298, 940, 298, 960, 330, 1015, 368, 985, 462, 770, 466, 730, 368, 780, 335)), (.6, (670, 490, 690, 478, 1060, 478, 1078, 500, 1060, 530, 680, 530)),
    (.3, (815, 478, 830, 478, 830, 526, 815, 526)), (.3, (915, 478, 930, 478, 930, 526, 915, 526)),
    (.6, (1185, 66, 1400, 48, 1615, 65, 1615, 105, 1400, 88, 1190, 103)), (.6, (1188, 158, 1400, 142, 1612, 158, 1612, 196, 1400, 182, 1188, 196)),
    (.9, (1395, 212, 1515, 208, 1522, 220, 1515, 340, 1400, 344, 1393, 330)), (.4, (1415, 232, 1505, 232, 1495, 325, 1435, 325)),
    (.8, (1690, 50, 1800, 5, 1895, 45, 1860, 130, 1735, 135)), (.8, (1655, 280, 1680, 245, 1750, 240, 1760, 270, 1778, 280, 1770, 325, 1750, 335, 1750, 365, 1685, 365, 1680, 338, 1658, 335)),
    (.6, (1448, 820, 1565, 820, 1570, 975, 1448, 975))]
JIN = [
    (.6, (540, 55, 615, 50, 630, 75, 628, 185, 610, 198, 560, 198, 545, 170, 533, 80)), (.6, (828, 50, 905, 50, 915, 75, 905, 180, 890, 198, 835, 195, 820, 170, 820, 75)),
    (.45, (555, 200, 612, 205, 590, 260, 583, 310, 530, 310, 528, 270)), (.45, (860, 198, 895, 200, 930, 260, 950, 305, 880, 308, 880, 260)),
    (.5, (515, 375, 965, 375, 965, 428, 515, 428)), (.45, (515, 430, 580, 430, 575, 500, 510, 505)), (.45, (888, 428, 962, 428, 965, 505, 885, 505)),
    (.7, (28, 540, 200, 528, 440, 545, 640, 548, 800, 548, 1010, 540, 1008, 640, 20, 640)),
    (.5, (105, 130, 165, 118, 235, 230, 250, 262, 215, 265, 175, 230)), (.5, (330, 118, 392, 130, 320, 215, 290, 262, 255, 262, 250, 235)),
    (.4, (0, 465, 165, 370, 210, 345, 215, 385, 120, 420, 10, 492)), (.4, (290, 345, 340, 370, 500, 468, 490, 490, 380, 430, 290, 385)), (.4, (195, 275, 290, 265, 315, 330, 290, 380, 210, 380, 182, 330)),
    (.7, (402, 655, 430, 645, 560, 655, 574, 680, 570, 770, 550, 780, 425, 772, 402, 745)), (.8, (600, 645, 915, 640, 945, 680, 982, 770, 975, 805, 620, 822, 595, 800, 580, 740, 582, 680)),
    (.5, (1026, 215, 1330, 215, 1335, 285, 1372, 320, 1350, 580, 1230, 598, 1218, 590, 1230, 265, 1097, 265, 1090, 605, 1026, 608)), (.5, (1470, 225, 1570, 215, 1570, 608, 1500, 580, 1485, 320, 1525, 290, 1525, 235, 1475, 245)),
    (.8, (1298, 600, 1345, 592, 1398, 602, 1402, 670, 1378, 745, 1325, 745, 1292, 670)), (.8, (1462, 602, 1510, 597, 1545, 605, 1548, 680, 1525, 750, 1480, 750, 1457, 680)),
    (.4, (1077, 78, 1137, 78, 1137, 125, 1077, 125)), (.4, (1178, 75, 1237, 75, 1237, 123, 1178, 123)), (.4, (1278, 75, 1337, 75, 1337, 123, 1278, 123)),
    (.4, (1815, 95, 1885, 95, 1885, 170, 1815, 170)), (.4, (1820, 185, 1875, 185, 1880, 315, 1815, 315))]
JIN_METAL = (.4, 118, [(545, 80, 625, 155), (828, 80, 905, 155), (515, 300, 592, 355), (868, 300, 960, 355), (640, 362, 702, 435), (758, 366, 792, 438), (670, 478, 782, 552), (482, 488, 580, 552), (875, 488, 970, 552),
             (175, 200, 235, 260), (258, 200, 320, 260), (160, 348, 205, 400), (205, 290, 290, 405), (290, 345, 335, 400), (190, 516, 218, 616), (232, 518, 296, 602)])
BETTERS = [
    (.4, (75, 430, 130, 405, 400, 408, 460, 440, 455, 490, 85, 495)), (.4, (80, 498, 455, 498, 465, 612, 68, 618)), (.4, (65, 625, 462, 625, 468, 745, 60, 748)),
    (.4, (0, 808, 565, 808, 620, 812, 860, 812, 995, 808, 995, 860, 640, 862, 560, 865, 10, 850)), (.5, (712, 808, 815, 808, 815, 860, 712, 860)), (.4, (662, 795, 692, 795, 692, 872, 662, 872)), (.4, (830, 795, 858, 795, 858, 872, 830, 872)),
    (.3, (133, 805, 155, 805, 155, 855, 133, 855)), (.3, (258, 805, 280, 805, 280, 855, 258, 855)), (.3, (372, 805, 392, 805, 392, 862, 372, 862)), (.3, (752, 450, 768, 450, 768, 805, 752, 805)),
    (.45, (540, 330, 570, 300, 625, 330, 650, 420, 745, 450, 740, 500, 615, 500, 590, 470, 560, 400)),
    *[(.3, (a, b, c, b, c, d, a, d)) for a, b, c, d in ((475, 635, 568, 668), (475, 688, 565, 720), (488, 745, 565, 780), (-4, 632, 52, 668), (-4, 690, 52, 720), (-4, 745, 48, 780), (950, 632, 1020, 668), (955, 688, 1020, 720), (955, 745, 1020, 780))],
    (.5, (590, 870, 940, 850, 935, 900, 865, 975, 790, 998, 720, 995, 660, 985, 600, 910)),
    (.35, (795, 68, 888, 60, 890, 130, 815, 135, 800, 110)), (.35, (800, 140, 888, 138, 888, 195, 815, 198, 800, 175)), (.35, (895, 60, 970, 55, 972, 140, 895, 145)), (.35, (385, 145, 485, 145, 485, 210, 395, 210)),
    (.35, (400, 235, 512, 228, 512, 290, 400, 295)), (.35, (38, 145, 125, 135, 125, 200, 38, 195)), (.35, (140, 135, 230, 135, 230, 198, 140, 198))]
BETTERS_METAL = (.2, 112, [(800, 80, 826, 106), (800, 158, 824, 182), (918, 126, 942, 150), (388, 168, 412, 192), (398, 252, 422, 278), (600, 180, 620, 200), (924, 1272, 1000, 1434), (146, 890, 352, 952)])
PEOPLE = dict(
    jin=dict(head=0, hands=(4,), body=(3,), gear=JIN, metal=JIN_METAL, maps={0: 'chars/skins/partner_face_normal.dds', 3: 'chars/skins/partner_body_normal.dds', 4: 'chars/skins/partner_body_normal.dds'}, color='chars/skins/partner_body_diffuse.dds', hair=1, lashes=2),
    rowdy_field=dict(head=4, hands=(2,), body=(0, 1), gear=BETTERS, metal=BETTERS_METAL, maps={0: 'chars/skins/rowdy_field_n.dds', 1: 'chars/skins/rowdy_field_n.dds', 2: 'chars/skins/hand_n.dds', 3: 'chars/skins/rowdy_head_n.dds', 4: 'chars/skins/rowdy_head_n.dds'}, color='chars/skins/rowdy_field_d.dds'),
    jankowski=dict(head=0, hands=(1,), body=(2,), gear=JANKOWSKI, maps={0: 'chars/skins/jackowski_n.dds', 1: 'chars/skins/player_new_n.dds', 2: 'chars/skins/player_new_n.dds'}, color='chars/skins/player_new_d.dds'))
MODEL, HAIR = 'chars/models/%s.model00p', 'chars/materials/partnerhayer.mat00'


def heights(color, gear, metal=None, k=2):
    """how high what lies on the clothes is, at k times the size of the texture (that is what the outlines are drawn on), and how far each place is from
    the edge of something"""
    h, w = color.shape[0] * k, color.shape[1] * k; pic = cv2.resize(cv2.bilateralFilter(color[..., :3].astype('u1'), 7, 30, 3), (w, h), interpolation=cv2.INTER_CUBIC); out = np.zeros((h, w), 'f4'); edge = np.zeros((h, w), 'u1')
    disk = lambda r: cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1,) * 2)
    for z, p in gear:
        p = np.array(p).reshape(-1, 2); a = np.zeros((h, w), 'u1'); cv2.fillPoly(a, [p.astype('i4')], 1); r = 5 if min(np.ptp(p, axis=0)) > 30 else 2; inside = cv2.erode(a, disk(r)); near = cv2.dilate(a, disk(r))
        x0, y0 = np.maximum(p.min(0) - 12, 0); x1, y1 = np.minimum(p.max(0) + 13, (w, h)); s = np.s_[y0:y1, x0:x1]; mark = np.where(near[s] == 0, 1, np.where(inside[s] > 0, 2, 0)).astype('i4')
        if (mark == 1).any() and (mark == 2).any(): cv2.watershed(np.ascontiguousarray(pic[s]), mark)
        m = np.zeros((h, w), 'u1'); m[s] = mark == 2; m = cv2.dilate(m, disk(1)); m = (cv2.GaussianBlur(m.astype('f4'), (0, 0), 2) > .5).astype('u1'); out += z * m; edge |= cv2.morphologyEx(m, cv2.MORPH_GRADIENT, disk(1))
    if metal:
        z, least, boxes = metal; l = pic.astype('f4').min(-1); m = np.zeros((h, w), 'u1')
        for x0, y0, x1, y1 in boxes: m[y0:y1, x0:x1] = l[y0:y1, x0:x1] > least
        m = (cv2.GaussianBlur(m.astype('f4'), (0, 0), 1) > .5).astype('u1'); out += z * m; edge |= cv2.morphologyEx(m, cv2.MORPH_GRADIENT, disk(1))
    return cv2.GaussianBlur(out, (0, 0), 1.8), cv2.distanceTransform(1 - edge, cv2.DIST_L2, 5)


def finer(m, i, who, image):
    """one mesh; image: a function from the name of a texture to its pixels"""
    v, t = m.mesh(i); v = v.copy(); v['pos'] = joined(v['pos']); v, t = mended(v, t); x = refine.Fine(v, t); names = [m.joints[j].name for j in m.meshes[i].joints]; n = who['maps'].get(i)
    slope = refine.inside(image(n)[..., :3] / 127.5 - 1, v['uv'].astype(float), t) if n else np.tile([0., 0, 1], (8, 8, 1)); goal = 0; stay = 0; most = 1.
    if i in who['body']:
        up, far = heights(image(who['color']), who['gear'], who.get('metal')); a = x.pos[t]; b = x.uv[t] * (up.shape[1], up.shape[0]); per = (np.linalg.norm(np.cross(a[:, 1] - a[:, 0], a[:, 2] - a[:, 0]), axis=1).sum() / abs((b[:, 1, 0] - b[:, 0, 0]) * (b[:, 2, 1] - b[:, 0, 1]) - (b[:, 1, 1] - b[:, 0, 1]) * (b[:, 2, 0] - b[:, 0, 0])).sum()) ** .5
        x.divide(lambda p, w: (.7 + .6 * per * refine.sample(far[..., None], x.mid_uv)[:, 0]).clip(.7, 2.7), slope, 1.4, .15)
        h = refine.sample(up[..., None], x.uv)[:, 0]; k = x.wid.max() + 1; g = np.zeros((k, 3)); c = np.zeros(k); np.add.at(g, x.wid, refine.unit(x.n) * h[:, None]); np.add.at(c, x.wid, 1); goal = g / c[:, None]; stay = 4. * (np.linalg.norm(goal, axis=1) > .02); most = 1.6
    else: x.divide(lambda p, w: {who['head']: 1.1, who.get('hair'): .95}.get(i, 1.), slope, .62, .08)
    others = np.concatenate([m.mesh(j)[0]['pos'] for j in range(len(m.meshes)) if j != i]); on, fold = folds(x, others)
    if i == who['head']:                                       # lips keep closed, and lids fit the eyes
        from scipy.spatial import cKDTree
        lip = np.array(['Lip' in s or 'Eye' in s for s in names]); first = np.unique(x.wid, return_index=True)[1]; near = x.known & (x.w @ lip[:x.w.shape[1]] > .4)
        k = (1.6 - cKDTree(x.at[near]).query(x.at[first])[0] / 1.2).clip(0, 1); stay = 60 * ((k - .2) / .6).clip(0, 1); fold[k > .2] = 0
    stay = np.where(on > 0, 200, stay); goal = goal + fold
    told = x.shape(slope, smooth=.02, even=1, limit=most, stay=stay, goal=goal * np.ones((len(on), 1))); x.pos[:, 1] = np.maximum(x.pos[:, 1], x.at[:, 1].min())      # the soles stay on the floor
    for k in ('n', 't', 'b'): setattr(x, k, refine.unit(getattr(x, k)))
    return x, told




def strands(x, seed=5, loose=220, tail=170):
    """thin hairs that lie a little above the shape of the hair and leave it at its edges, and locks at the end of the ponytail. On the hair's texture
    they run along v: that gives their way over the head"""
    from scipy.spatial import cKDTree
    r = np.random.default_rng(seed); P = x.pos[x.tri]; W = x.uv[x.tri]; a, b = P[:, 1] - P[:, 0], P[:, 2] - P[:, 0]; ua, ub = W[:, 1] - W[:, 0], W[:, 2] - W[:, 0]
    d = ua[:, 0] * ub[:, 1] - ub[:, 0] * ua[:, 1]; ok = abs(d) > 1e-9; way = refine.unit((a * -ub[:, :1] + b * ua[:, :1]) / np.where(ok, d, 1)[:, None]) * ok[:, None]     # where v grows and u stays
    mid = P.mean(1); area = np.linalg.norm(np.cross(a, b), axis=1); n = refine.unit(x.n[x.tri].mean(1)); tree = cKDTree(mid); point = cKDTree(x.pos); is_tail = mid[:, 2] < mid[:, 2].min() + 7.5; low = mid[is_tail, 1].min()
    out, tri, base = [], [], 0; root = r.choice(len(P), loose, p=area * (ok & ~is_tail) / (area * (ok & ~is_tail)).sum()).tolist(); at = np.flatnonzero(is_tail & ok & (mid[:, 1] > low + 1.5) & (mid[:, 1] < low + 9)); ends = r.choice(at, tail).tolist()
    for k, f in enumerate(root + ends):
        end = k >= loose; p = mid[f].copy(); s = way[f]
        if s @ (0, -1, 0) < 0 and end: s = -s
        length = r.uniform(4, 7) if end else r.uniform(3, 8); steps = 9; width = r.uniform(.12, .42) if end else r.uniform(.035, .06); high = r.uniform(.02, .12) if end else r.uniform(.01, .05); line, up = [], []
        for i in range(steps):
            g = tree.query(p)[1]; near = p - mid[g]; over = near @ n[g]; on = np.linalg.norm(near - over * n[g]) < .9 and not (end and p[1] < low + 1.2)
            if on: p = p - over * n[g] + n[g] * high; q = way[g] * (1 if way[g] @ s >= 0 else -1); q = q if q.any() else s; s = refine.unit(.35 * s + .65 * q); u = n[g]
            else: s = refine.unit(s + (0, -.3, 0) + r.normal(0, .06, 3)); u = refine.unit(u - (u @ s) * s) if line else n[g]
            line.append(p.copy()); up.append(u); p = p + s * length / steps
        line, up = np.array(line), np.array(up); along = refine.unit(np.gradient(line, axis=0)); side = refine.unit(np.cross(along, up)); up = refine.unit(np.cross(side, along)); w = width / 2 * np.minimum(1, np.minimum((np.arange(steps) + .4) / 1.5, (steps - 1 - np.arange(steps) + .06) / (4 if end else 3)))[:, None]
        pick = [0, 1, 3, 5, 7, 8] if end else [0, 2, 4, 6, 8]; line, up, along, side, w = (z[pick] for z in (line, up, along, side, w)); h = len(pick)       # flat ones, with the normals of round ones
        v = np.concatenate([line - side * w, line + side * w]); g = point.query(line)[1]; u0 = x.uv[point.query(mid[f])[1]]; du = width / 2 / 60
        uv = np.concatenate([np.stack([np.full(h, u0[0] + z), u0[1] + .015 * np.array(pick)], 1) for z in (-du, du)]); uv[:, 1] = uv[:, 1].clip(.2, .9)
        N = refine.unit(np.concatenate([up - .8 * side, up + .8 * side])); i = np.arange(h - 1); T = np.concatenate([np.stack([i, h + i, h + i + 1], 1), np.stack([i, h + i + 1, i + 1], 1)]); fn = np.cross(v[T[:, 1]] - v[T[:, 0]], v[T[:, 2]] - v[T[:, 0]])
        if (fn * N[T[:, 0]]).sum() < 0: T = T[:, ::-1]
        t3 = np.tile(side, (2, 1)); b3 = np.tile(along, (2, 1)); out.append((v, N, uv, refine.unit(t3 - (t3 * N).sum(1)[:, None] * N), b3, x.w[np.tile(g, 2)])); tri.append(np.concatenate([T, T[:, ::-1]]) + base if end else T + base); base += len(v)
    e = refine.Fine.__new__(refine.Fine); e.pos, e.n, e.uv, e.t, e.b, e.w = (np.concatenate(z) for z in zip(*out)); e.tri = np.concatenate(tri); return e


def hair_relief(color, k=4):
    """a normal map with the single hairs of the texture"""
    import detail
    l = cv2.resize(color[..., :3].mean(-1), None, fx=k, fy=k, interpolation=cv2.INTER_CUBIC); g = np.random.default_rng(3).standard_normal((1, l.shape[1])).astype('f4'); fine = cv2.GaussianBlur(np.repeat(g, l.shape[0], 0), (0, 0), 1.2)
    y = np.linspace(0, 6, l.shape[0]); wave = np.stack(np.meshgrid(np.arange(l.shape[1]), np.arange(l.shape[0])), -1).astype('f4'); wave[..., 0] += 9 * np.sin(y[:, None] + wave[..., 0] / 97); fine = cv2.remap(fine, wave[..., 0], wave[..., 1], cv2.INTER_LINEAR, borderMode=cv2.BORDER_WRAP)
    streak = cv2.GaussianBlur(l, (0, 0), sigmaX=1.2, sigmaY=9); streak = streak - cv2.GaussianBlur(streak, (0, 0), sigmaX=16, sigmaY=16); streak /= np.sqrt(cv2.GaussianBlur(streak ** 2, (0, 0), 24)) + 1; height = 1.1 * streak + .9 * fine / fine.std() * .6
    return detail.normals(detail.raised(np.zeros((*l.shape, 2), 'f4'), height * .5))


def joined(pos, near=.004):
    """points that are nearly at one place are at one place"""
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    from scipy.spatial import cKDTree
    q = cKDTree(pos).query_pairs(near, output_type='ndarray'); l = connected_components(coo_matrix((np.ones(len(q)), (q[:, 0], q[:, 1])), shape=(len(pos),) * 2), directed=False)[1]
    first = np.full(l.max() + 1, len(pos)); np.minimum.at(first, l, np.arange(len(pos))); return np.round(pos[first[l]].astype(float), 3).astype(pos.dtype)


def mended(v, t):
    """where a corner of one triangle lies on the side of another, the game's meshes have a triangle without a size between them. Here the other one is
    divided there, so that both sides stay together when they are bent"""
    v = v.copy(); t = np.asarray(t, int)
    for _ in range(200):
        w, _ = refine.weld(v['pos']); q = w[t]; p = v['pos'][t].astype(float); size = np.linalg.norm(np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0]), axis=1); l = np.linalg.norm(p - np.roll(p, -1, 1), axis=2)
        flat = np.flatnonzero((size < 4e-3 * l.max(1)) & (q[:, 0] != q[:, 1]) & (q[:, 1] != q[:, 2]) & (q[:, 0] != q[:, 2]))
        for f in flat:
            k = int(l[f].argmax()); a, c, b = t[f, k], t[f, (k + 1) % 3], t[f, (k + 2) % 3]
            other = [(i, j) for i in np.flatnonzero((q == w[a]).any(1) & (q == w[c]).any(1)) if i != f for j in range(3) if {q[i, j], q[i, (j + 1) % 3]} == {w[a], w[c]}]
            if len(other) != 1: continue
            i, j = other[0]; x, y, z = t[i, j], t[i, (j + 1) % 3], t[i, (j + 2) % 3]; d = (v['pos'][y] - v['pos'][x]).astype(float); s = float(np.clip((v['pos'][b] - v['pos'][x]) @ d / (d @ d), 0, 1)); new = v[[x if s < .5 else y]].copy()
            for n in ('normal', 'uv', 'tangent', 'binormal'): new[n] = v[n][x] * (1 - s) + v[n][y] * s
            new['pos'] = v['pos'][b]; n = len(v); v = np.concatenate([v, new]); t = np.concatenate([np.delete(t, [i, f], 0), [[x, n, z], [n, y, z]]]); break
        else: return v, t
    return v, t


def folds(x, others=None, least=70, bend=50):
    """the sharp folds of the coarse mesh, as at lips, lids and the brim of a cap: which points of the fine one lie on them, and how far each is
    from a round line through the fold's corners. Where the mesh meets another one (others: its points) both follow the same line"""
    T = x.wid[x.coarse]; C = x.at[x.coarse]; fn = np.cross(C[:, 1] - C[:, 0], C[:, 2] - C[:, 0]); fn = refine.unit(fn); E = {}
    for i, a in enumerate(T.tolist()):
        for k in range(3): E.setdefault((min(a[k], a[(k + 1) % 3]), max(a[k], a[(k + 1) % 3])), []).append(i)
    hard = [e for e, s in E.items() if len(s) == 1 or len(s) == 2 and fn[s[0]] @ fn[s[1]] < np.cos(np.radians(least))]
    m = x.wid.max() + 1; at = np.zeros((m, 3)); at[x.wid] = x.at
    if others is not None: from scipy.spatial import cKDTree; meets = cKDTree(others).query(at)[0] < .02; hard += [e for e in E if meets[e[0]] and meets[e[1]] and e not in set(hard)]
    ends = {}; on = np.zeros(m); goal = np.zeros((m, 3)); n = np.zeros(m)
    for a, b in hard: ends.setdefault(a, []).append(b); ends.setdefault(b, []).append(a)
    along = {}
    for v, q in ends.items():                                  # two folds that go on in nearly the same direction are one line
        d = refine.unit(at[q] - at[v]); c = d @ d.T; free = set(range(len(q)))
        for i in np.argsort(c, axis=None):
            a, b = divmod(int(i), len(q))
            if c[a, b] > -np.cos(np.radians(bend)): break
            if a in free and b in free: t = refine.unit(at[q[b]] - at[q[a]]); along[v, q[a]] = -t; along[v, q[b]] = t; free -= {a, b}
    from scipy.spatial import cKDTree
    tree = cKDTree(at)
    for a, b in hard:
        p, d = at[a], at[b] - at[a]; l = np.linalg.norm(d)
        if l < 1e-6: continue
        near = np.array(tree.query_ball_point(p + d / 2, l / 2 + 1e-3)); s = (at[near] - p) @ d / l ** 2; off = np.linalg.norm(at[near] - p - s[:, None] * d, axis=1); hit = (off < 1e-3) & (s > -1e-6) & (s < 1 + 1e-6)
        near, s = near[hit], s[hit][:, None]; f, g = along.get((a, b), d / l) * l, -along.get((b, a), -d / l) * l
        h = (s ** 3 - 2 * s ** 2 + s) * (f - d) + (s ** 3 - s ** 2) * (g - d); goal[near] += h; n[near] += 1; on[near] = 1
    return on, goal / np.maximum(n, 1)[:, None]


def person(name, get, image):
    """the files of one person"""
    who = PEOPLE[name]; path = MODEL % name; m = model00p.Model(get(path)); new = {}; out = []
    for i in range(len(m.meshes)):
        x, _ = finer(m, i, who, image); e = strands(x) if i == who.get('hair') else None
        fewer.fewer(x, .045 if i == who['head'] else .14 if i in who['body'] else .06); v, t = refine.rows(x, model00p.VERTEX), x.tri
        if e: t = np.concatenate([t, e.tri + len(v)]); v = np.concatenate([v, refine.rows(e, model00p.VERTEX)])
        new[i] = v, t
    out.append((path, m.with_meshes(new)))
    if 'hair' in who:                                          # the hair has no normal map of its own
        import detail
        d = get(HAIR); old, to = b'Tex\\flat_normal_map.dds', b'chars\\skins\\partner_hair_n.dds'
        if d.count(old) != 1: raise SystemExit('%s is not as expected' % HAIR)
        n = hair_relief(image('chars/skins/partner_hair_specular.dds')); out += [(HAIR, d.replace(len(old).to_bytes(2, 'little') + old, len(to).to_bytes(2, 'little') + to)), ('chars/skins/partner_hair_n.dds', detail.dds(np.dstack([n, np.full(n.shape[:2], 255)])))]
    print(name, sum(len(v) for v, _ in new.values()), 'points,', sum(len(t) for _, t in new.values()), 'triangles', flush=True)
    return out
