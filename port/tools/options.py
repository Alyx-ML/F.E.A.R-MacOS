#!/usr/bin/env python3
"""Adds the Mac graphics options to the game's own options menu.

F.E.A.R. builds Options > Performance > Graphics Card from records in its game database: "Performance/Options" holds one
record per option (name, help, the setting names and the console variables each setting writes) and
"Performance/Groups" lists the options of each heading. This tool reads the player's own FEAR.gamdb00p and
FEAR.Strdb00p, adds the records and texts below, and writes both files into a small archive in the converter's cache.
The runtime offers that archive to the engine as the last one in the archive list, so it overrides the originals the
same way the game's patches do. The player's game folder is not changed.

usage: options.py <game dir> <output archive>
"""
import os, struct, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ltar  # noqa: E402

DB, STR = 'database/fear.gamdb00p', 'stringdatabase/fear.strdb00p'
ON, OFF = 'PerformanceOptionSetting_On', 'PerformanceOptionSetting_Off'
HIGH, MEDIUM, LOW = 'PerformanceOptionSetting_Maximum', 'PerformanceOptionSetting_Medium', 'PerformanceOptionSetting_MacLow'

# record, console variable, [(setting text, value) highest first], (score range of the automatic detection), name, help.
# The variables are read by runtime/gp_enhance.m. Records are found by name in sorted order: the names sort last.
DEFAULT_ON, DEFAULT_OFF = (0.0, 1.0), (1.0e9, 2.0e9)              # the automatic detection picks the highest or the last setting
NITS = lambda values: [(f'PerformanceOptionSetting_MacNits{v}', v) for v in values]
AUTO = 'PerformanceOptionSetting_MacAutomatic'
NONE = -1                                                        # Off of the options where 0 means never chosen (gp_enhance.m)
OPTIONS = [
    ('ZMac0_AntiAliasing', 'MacAntiAliasing', [('PerformanceOptionSetting_MacSMAA2x', 2), ('PerformanceOptionSetting_MacSMAA1x', 1), (OFF, NONE)], DEFAULT_ON,
     'Anti-Aliasing (SMAA)',
     'Smooths jagged edges. SMAA 2x also combines two frames, which calms fine lines that flicker when you move.'),
    ('ZMacA_AmbientOcclusion', 'MacAmbientOcclusion', [(HIGH, 3), (MEDIUM, 2), (LOW, 1), (OFF, 0)], DEFAULT_ON,
     'Ambient Occlusion (CORTAO)',
     'Darkens corners, creases and the places where objects touch. Higher settings are smoother but slower.'),
    ('ZMacB_Bloom', 'MacBloom', [(HIGH, 3), (MEDIUM, 2), (LOW, 1), (OFF, NONE)], DEFAULT_ON,
     'Bloom (Dual Kawase)',
     'Bright lights glow softly. Higher settings glow more strongly.'),
    ('ZMacC_SoftShadows', 'MacPCSS', [(HIGH, 3), (MEDIUM, 2), (LOW, 1), (OFF, 0)], DEFAULT_ON,
     'Contact-Hardening Shadows (PCSS)',
     'Shadows are sharp at the point of contact and soften with distance. Off uses the original shadows.'),
    ('ZMacD_HDR', 'MacHDR', [(ON, 1), (OFF, 0)], DEFAULT_OFF,
     'HDR Display Output (EDR)',
     'Shows bright lights above normal white on Apple XDR and other HDR displays.'),
    ('ZMacE_HDRPaperWhite', 'MacHDRPaperWhite', NITS([500, 400, 300, 250, 203, 150, 100, 80]) + [(AUTO, 0)], DEFAULT_OFF,
     'HDR Paper White',
     'Brightness of the white of menus and of normal surfaces, in nits. Automatic follows the brightness of your display.'),
    ('ZMacF_HDRPeak', 'MacHDRPeak', NITS([4000, 3000, 2000, 1600, 1400, 1200, 1000, 800, 600, 400]) + [(AUTO, 0)], DEFAULT_OFF,
     'HDR Peak Brightness',
     'Brightest light your display can show, in nits. Automatic uses what the display reports. Turn on the HDR Test Image to adjust it.'),
    ('ZMacG_HDRTestImage', 'MacHDRCalibration', [(ON, 1), (OFF, 0)], DEFAULT_OFF,
     'HDR Test Image',
     'With HDR on, shows a test image. Raise HDR Peak Brightness until the disc in the square just disappears.'),
    ('ZMacH0_IndirectLight', 'MacIndirectLight', [(HIGH, 3), (MEDIUM, 2), (LOW, 1), (OFF, NONE)], DEFAULT_ON,
     'Indirect Light',
     'Lit surfaces softly light what is around them, in their own color. Higher settings are smoother but slower.'),
    ('ZMacH_LessBanding', 'MacLessBanding', [(ON, 1), (OFF, NONE)], DEFAULT_ON,
     'Reduced Color Banding',
     'Draws the picture with 16 bits per color so that fog, smoke and dark walls show smooth gradients.'),
    ('ZMacI_MetalFX', 'MacMetalFX', [('PerformanceOptionSetting_MacFXWindow', 100), ('PerformanceOptionSetting_MacFXQuality', 67),
                                    ('PerformanceOptionSetting_MacFXBalanced', 59), ('PerformanceOptionSetting_MacFXPerformance', 50), (OFF, NONE)], DEFAULT_OFF,
     'MetalFX Upscaling',
     'Draws the 3D picture smaller and scales it up with MetalFX: faster, less sharp. Full Size only scales the finished picture to the window.'),
    ('ZMacJ_Reflections', 'MacReflections', [(HIGH, 3), (MEDIUM, 2), (LOW, 1), (OFF, NONE)], DEFAULT_ON,
     'Screen-Space Reflections',
     'Polished floors, metal and glass mirror what is on the screen. Higher settings are sharper but slower.'),
    ('ZMacK_ToneMapping', 'MacToneMapping', [('PerformanceOptionSetting_MacGT7', 1), ('PerformanceOptionSetting_MacOriginal', 0)], DEFAULT_ON,
     'Tone Mapping',
     'GT7 keeps detail and color in bright lights that the original game clips to white.'),
]
TEXTS = {LOW: 'Low', 'PerformanceOptionSetting_MacSMAA1x': 'SMAA 1x', 'PerformanceOptionSetting_MacSMAA2x': 'SMAA 2x',
         'PerformanceOptionSetting_MacGT7': 'GT7', 'PerformanceOptionSetting_MacOriginal': 'Original',
         AUTO: 'Automatic', 'PerformanceOptionSetting_MacFXWindow': 'Full Size', 'PerformanceOptionSetting_MacFXQuality': 'Quality (67%)',
         'PerformanceOptionSetting_MacFXBalanced': 'Balanced (59%)', 'PerformanceOptionSetting_MacFXPerformance': 'Performance (50%)',
         **{key: f'{v} nits' for _, _, settings, *_ in OPTIONS for key, v in settings if 'MacNits' in key},
         'PerformanceOptionGroup_Mac': 'Mac',
         'PerformanceOptionGroupHelp_Mac': 'Graphics features added by the Mac version.'}
GROUP = 'ZMac'
T_FLOAT, T_INT, T_STRING, T_VECTOR2, T_LINK, T_STRUCT = 2, 3, 4, 6, 9, 10


def newest(game, wanted):
    """The file the engine would use: the last archive of default.archcfg that holds it."""
    cfg = next(f for f in os.listdir(game) if f.lower() == 'default.archcfg')
    found = None
    for line in open(os.path.join(game, cfg), encoding='latin1'):
        name = line.strip()
        path = os.path.join(game, name)
        if not name or name.startswith(';') or not os.path.isfile(path):
            continue
        f, entries = ltar.read(path)
        for e in entries:
            if e[0].lower() == wanted:
                found = (path, e)
        f.close()
    if not found:
        raise SystemExit(f'options menu: {wanted} is not in the game archives')
    f, _ = ltar.read(found[0])
    return found[1][0], ltar.data(f, found[1])


# ------------------------------------------------------------------ game database ("GADB" version 3)
# Header, string table, then a stream of 32-bit words: categories > records > attributes (name, type, usage, values).
class Database:
    def __init__(self, data):
        magic, ver, ssize, ncat, nrec, nattr, nval = struct.unpack_from('<4s6I', data)
        if magic != b'GADB' or ver != 3:
            raise SystemExit('options menu: this game database format is not supported')
        self.strings = bytearray(data[28:28 + ssize])
        body = data[28 + ssize:]
        w = struct.unpack(f'<{len(body) // 4}I', body)
        self.cats, i = [], 1
        for _ in range(w[0]):
            cat, n = w[i:i + 2]; i += 2
            recs = []
            for _ in range(n):
                rec, k = w[i:i + 2]; i += 2
                attrs = []
                for _ in range(k):
                    name, typ, usage, m = w[i:i + 4]; i += 4
                    attrs.append([name, typ, usage, list(w[i:i + m])]); i += m
                recs.append([rec, attrs])
            self.cats.append([cat, recs])
        if i != len(w) or w[0] != ncat or self.counts() != (nrec, nattr, nval):
            raise SystemExit('options menu: the game database does not have the expected layout')
        self.index = {}
        for c in self.cats:
            for s in [c[0]] + [r[0] for r in c[1]] + [a[0] for r in c[1] for a in r[1]]:
                self.index.setdefault(self.text(s), s)

    def counts(self):
        r = [x for c in self.cats for x in c[1]]
        a = [x for y in r for x in y[1]]
        return len(r), len(a), sum(len(x[3]) for x in a)

    def text(self, off):
        return self.strings[off:self.strings.index(0, off)].decode('latin1')

    def intern(self, s):
        if s not in self.index:
            self.index[s] = len(self.strings)
            raw = s.encode('latin1') + b'\0'
            self.strings += raw + b'\0' * (-len(raw) % 4)
        return self.index[s]

    def blob(self, raw):
        off = len(self.strings)
        self.strings += raw
        return off

    def category(self, name):
        for i, c in enumerate(self.cats):
            if self.text(c[0]) == name:
                return i, c[1]
        raise SystemExit(f'options menu: the game database has no {name}')

    def attr(self, rec, name):
        return next(a for a in rec[1] if self.text(a[0]) == name)

    def write(self):
        w = [len(self.cats)]
        for name, recs in self.cats:
            w += [name, len(recs)]
            for rec, attrs in recs:
                w += [rec, len(attrs)]
                for a in attrs:
                    w += [a[0], a[1], a[2], len(a[3])] + a[3]
        return (struct.pack('<4s6I', b'GADB', 3, len(self.strings), len(self.cats), *self.counts()) +
                bytes(self.strings) + struct.pack(f'<{len(w)}I', *w))


def fbits(f):
    return struct.unpack('<I', struct.pack('<f', f))[0]


def add_options(db):
    s = db.intern
    oi, options = db.category('Performance/Options')
    gi, groups = db.category('Performance/Groups')
    if any(db.text(r[0]).lower() > 'zm' for r in options + groups):
        raise SystemExit('options menu: the game database already has the Mac options')
    links = []
    for rec, var, settings, score, _, _ in OPTIONS:
        links.append((oi << 16) | len(options))
        options.append([s(rec), [
            [s('ActivationFlags'), T_INT, 0, [0]],
            [s('AdditionalData'), T_FLOAT, 0, [0]],
            [s('AutoDetect'), T_STRUCT, 0, [0]],
            [s('AutoDetect.0.Threshold'), T_VECTOR2, 0, [db.blob(struct.pack('<2f', *score))]],
            [s('AutoDetect.0.Value'), T_STRING, 0, [s('GPU Fill Rate PS 2.0 (MegaPixels/sec)')]],
            [s('Configurations'), T_INT, 0, [0, 0, 0]],
            [s('DetailNames'), T_STRING, 0, [s(n) for n, _ in settings]],
            [s('Help'), T_STRING, 0, [s('PerformanceOptionHelp_' + rec)]],
            [s('Name'), T_STRING, 0, [s('PerformanceOption_' + rec)]],
            [s('Variables'), T_STRUCT, 0, [0]],
            [s('Variables.0.DetailValues'), T_FLOAT, 0, [fbits(v) for _, v in settings]],
            [s('Variables.0.Variable'), T_STRING, 0, [s(var)]],
            [s('VideoMemory'), T_FLOAT, 0, [0]],
        ]])
    group = (gi << 16) | len(groups)
    groups.append([s(GROUP), [
        [s('Help'), T_STRING, 0, [s('PerformanceOptionGroupHelp_Mac')]],
        [s('Name'), T_STRING, 0, [s('PerformanceOptionGroup_Mac')]],
        [s('Options'), T_LINK, 0, links],
    ]])
    for rec in db.category('Performance/Global')[1]:           # the graphics card page and the full list show the group
        if db.text(rec[0]) in ('GPU', 'Global'):
            db.attr(rec, 'GroupOrder')[3].append(group)


# ------------------------------------------------------------------ string database ("SKDB" version 2)
# Header, sorted keys, UTF-16 texts, voice file names, then (text, voice) for every key.
def add_texts(data, texts):
    magic, ver, nkeys, ntotal, nvoices, size = struct.unpack_from('<4s5I', data)
    if magic != b'SKDB' or ver != 2:
        raise SystemExit('options menu: this string database format is not supported')
    blob, ntexts = data[24:24 + size], ntotal - nkeys
    refs = struct.unpack(f'<{2 * nkeys}I', data[24 + size:])
    pos, keys, wide = 0, [], []
    for _ in range(nkeys):
        end = blob.index(b'\0', pos)
        keys.append(blob[pos:end]); pos = (end + 4) & ~3
    for _ in range(ntexts):
        end = pos
        while blob[end:end + 2] != b'\0\0':
            if end >= size:
                raise SystemExit('options menu: the string database does not have the expected layout')
            end += 2
        wide.append(blob[pos:end]); pos = (end + 5) & ~3
    voices = blob[pos:]
    pairs = list(zip(refs[::2], refs[1::2]))
    silent = pairs[keys.index(b'PerformanceOption_SoftShadows')][1]    # the empty voice name
    for key, text in texts.items():
        k = key.encode('ascii')
        if k in keys:
            raise SystemExit(f'options menu: the string database already has {key}')
        keys.append(k); pairs.append((len(wide), silent)); wide.append(text.encode('utf-16le'))
    order = sorted(range(len(keys)), key=lambda i: keys[i].lower())
    pad = lambda b: b + b'\0' * (-len(b) % 4)
    out = b''.join(pad(keys[i] + b'\0') for i in order) + b''.join(pad(w + b'\0\0') for w in wide) + voices
    return (struct.pack('<4s5I', magic, ver, len(keys), len(keys) + len(wide), nvoices, len(out)) + out +
            b''.join(struct.pack('<2I', *pairs[i]) for i in order))


# ------------------------------------------------------------------ archive ("LTAR" version 3)
def write_archive(path, files):
    names, dirs, table = bytearray(4), [], []
    def name(s):
        off = len(names); raw = s.encode('latin1') + b'\0'
        names.extend(raw + b'\0' * (-len(raw) % 4))
        return off
    for full, _ in files:
        d, f = full.rsplit('/', 1)
        dirs.append(name(d.replace('/', '\\'))); table.append(name(f))
    offset = 48 + len(names) + 32 * len(files) + 16 * (len(files) + 1)
    out = struct.pack('<4s6I', b'LTAR', 3, len(names), len(files) + 1, len(files), 1, 0) + b'\0' * 20 + bytes(names)
    for n, (_, data) in zip(table, files):
        out += struct.pack('<IQQQI', n, offset, len(data), len(data), 0); offset += len(data)
    none = 0xffffffff                                            # directories: name, first child, next sibling, files
    out += struct.pack('<4I', 0, 1, none, 0)
    for i, d in enumerate(dirs):
        out += struct.pack('<4I', d, none, i + 2 if i + 1 < len(dirs) else none, 1)
    with open(path + '.tmp', 'wb') as f:
        f.write(out + b''.join(data for _, data in files))
    os.replace(path + '.tmp', path)


def build(game, out):
    db_name, raw = newest(game, DB)
    db = Database(raw)
    if db.write() != raw:
        raise SystemExit('options menu: the game database could not be reproduced exactly')
    add_options(db)
    str_name, texts = newest(game, STR)
    if add_texts(texts, {}) != texts:
        raise SystemExit('options menu: the string database could not be reproduced exactly')
    new = dict(TEXTS)
    for rec, _, _, _, label, tip in OPTIONS:
        new['PerformanceOption_' + rec] = label
        new['PerformanceOptionHelp_' + rec] = tip
    write_archive(out, [(db_name, db.write()), (str_name, add_texts(texts, new))])


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    build(sys.argv[1], sys.argv[2])
