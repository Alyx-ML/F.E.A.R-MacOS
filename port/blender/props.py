"""What shape.py does to each kind of furniture. The numbers are places on the game's textures, where these show a rib, a frame or a button."""
import re
import numpy as np
import shape


def frame(a, b, c, d, A, B, C, D, h=1.5):
    """boards around the panel (a, b, c, d) of a side that reaches from (A, B) to (C, D)"""
    return [(A, B, a, D, h), (c, B, C, D, h), (A, B, C, b, h), (A, d, C, D, h)]


CRATE = frame(.058, .055, .469, .942, -.2, -.2, .505, 1.2) + frame(.537, .356, .967, .956, .505, .325, 1.2, 1.2) + frame(.545, .037, .956, .29, .505, -.2, 1.2, .325, 1)
BATTENS = [(.169, .05, .206, .95, 1.5), (.321, .05, .358, .95, 1.5), (.725, .35, .788, .96, 1.5)]
LID = [(1, 0), (.995, 1), (.93, 1), (.905, 0)]
RIM = [(LID,), ([(.63, 0), (.61, .45), (.56, .45), (.53, 0)],)]                         # the lid and the bottom of a drum: as large as they are
BUNGS = [(.252, .653, .017, .014, [(1, 0), (.95, .8), (.7, 1), (0, 1)]), (.252, .94, .012, .01, [(1, 0), (.95, .8), (.7, 1), (0, 1)])]
DRUM = lambda *ribs: dict(bevel=.5, step=8, slope=1.1, ribs=[(.02, .6), (.58, .6)] + [(k, .9) for k in ribs], rings=RIM + BUNGS)
KEYS = [(a, b, a + .04, b + .032, .45) for a in (.57, .63, .69) for b in (.763, .811, .859, .907)] + [(.877, b, .955, b + .022, .4) for b in (.672, .713, .755, .795, .836, .876, .917, .957)] + [(.8, .67, .845, .975, .3), (.57, .712, .645, .735, .4), (.69, .672, .73, .695, .4)]
TOWER = [(.07, .112, .388, .205, .5), (.07, .212, .388, .332, .35), (.07, .358, .293, .425, .35), (.07, .455, .388, .565, .35), (.62, .77, .77, .888, .4)]
BUTTONS = [(.225, .845, .013, .013, [(1, 0), (.9, .5), (.6, .65), (0, .65)]), (.225, .91, .018, .018, [(1, 0), (.9, .5), (.6, .65), (0, .65)])]
TRIM = [(1.24, 0), (1.2, .9), (1.1, 1.3), (1.02, 1), (1.0, 0)]
CAN = [(.213, .4, .1, .2, TRIM), (.777, .4, .1, .2, TRIM)]

RULES = [(re.compile(k), v) for k, v in (
    # barrels, crates and pallets
    (r'barrel_tech|barrel_tech_explosive', DRUM(.096, .194, .424, .518)),
    (r'barrelnew\d', dict(DRUM(.234, .406), rings=RIM)),
    (r'barrel03|barrel_burning|barrel\d*_leak|winebarrel|chemical_barrel|trafficbarrel', dict(bevel=.5, soft=35, step=10)),
    (r'barrel0[12]|barrel_ind', DRUM(.195, .383)),
    (r'crate_07', dict(bevel=.45, most=1, boxes=CRATE + BATTENS)),
    (r'crate_06', dict(bevel=.45, most=1, boxes=[(-.2, -.2, .505, .046, 1), (-.2, .955, .505, 1.2, 1), (.505, .322, 1.2, .35, 1), (.505, .955, 1.2, 1.2, 1)])),
    (r'crate_02|cratetech_01', dict(bevel=.45, most=1, boxes=CRATE)),
    (r'crate_plastic|plastic_crate', dict(bevel=.8, soft=35, step=10)),
    (r'pallet_jack', dict(bevel=.3, soft=40)),
    (r'^pallet', dict(bevel=.45, most=1)),
    # the office
    (r'pc_case', dict(bevel=.5, most=1, slope=.25, boxes=TOWER, rings=BUTTONS)),
    (r'desk_?monitor|dell_\d|computermonitor', dict(bevel=.4, most=1)),
    (r'trans_monitor|patientmonitor', dict(bevel=.5, most=1)),
    (r'^telephone$', dict(bevel=.25, soft=35, slope=.15, boxes=KEYS)),
    (r'cellphone', dict(bevel=.2, most=1)),
    (r'^telephone_ind|payphone', dict(bevel=.25, soft=50)),
    (r'extinguisherbox', dict(bevel=.5, soft=30, most=2)),
    (r'extinguisher', dict(bevel=.25, soft=50, step=10)),
    (r'chair', dict(bevel=.4, soft=50)),
    # lamps
    (r'barebulb', dict(bevel=.25, soft=50, most=3)),
    (r'lightcan|light_can', dict(bevel=0, soft=50, rings=CAN)),
    (r'light_(fluorescent|hanging|dome|wall|oval|wtf|worklight|floor_lamp|talldesklamp|streetlight|construction|sconce|slums|emergency|helilight|0|arenalamp)|crawlspace_light|lightfixture|examlight|oplight|recessedlight|hanging_light|streetlamp|walk_lamp|rustedlamp|^light_o', dict(bevel=.25, soft=50, step=10)))]
SKIP = re.compile(r'glow|light-desklamp|flicker|telephonepole|car_|bh_|shadow|sky|traffic(?!barrel)|screen$(?<!bluescreen)|inside|_cage|phonecage|_env')


def rule(material):
    """how to treat a material of the game, None: leave it"""
    material = material.lower().replace('/', '\\')
    name = material.rsplit('\\', 1)[-1].rsplit('.', 1)[0]
    if 'prefabs\\' not in material or SKIP.search(name): return None
    return next((v for k, v in RULES if k.search(name)), None)


def piece(v, t, how):
    """one piece made finer; one that is too simple or too fine already stays as it is"""
    if len(t) > 1200 or (len(t) < 8 and not how.get('rings')): return v, t
    if len(t) < 8: how = dict(how, bevel=0, most=1, boxes=None)
    for change in {}, dict(soft=0), dict(most=1, bevel=0):                     # a curve can swell where the game's shape is coarse
        w, f = shape.finer(v, t, **dict(how, **change)); a, b = v[:, :3], w[:, :3]
        if len(f) and np.isfinite(w).all() and max((a.min(0) - b.min(0)).max(), (b.max(0) - a.max(0)).max()) < 1.6: return w, f
    return v, t
