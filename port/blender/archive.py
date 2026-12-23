"""Writes a LithTech LTAR archive laid out as the game's own are: every folder once, below its parent, folders and files in order.
(tools/options.py writes a simpler one, which is enough for its two files. With several files in a folder, the game then misses some.)"""
import bisect, io, os, struct

NONE = 0xffffffff


def head(files):
    """what comes before the contents, and the contents in their order. files: (path in the archive with /, contents, size)"""
    tree = {}
    for full, data, size in files:
        at = tree
        *folders, name = full.split('/')
        for f in folders:
            at = at.setdefault(f, {})
        if name in at: raise ValueError('%s twice' % full)
        at[name] = data, size
    names, dirs, table, contents = bytearray(4), [], [], []

    def text(s):
        at = len(names); raw = s.encode('latin1') + b'\0'
        names.extend(raw + b'\0' * (-len(raw) % 4))
        return at

    def folder(full, d):
        me = len(dirs); mine = sorted((k for k in d if not isinstance(d[k], dict)), key=str.lower)
        dirs.append([text(full) if full else 0, NONE, NONE, len(mine)])
        for k in mine:
            table.append((text(k), d[k][1])); contents.append(d[k][0])
        last = None
        for k in sorted((k for k in d if isinstance(d[k], dict)), key=str.lower):
            child = folder(full + '\\' + k if full else k, d[k])
            if last is None: dirs[me][1] = child
            else: dirs[last][2] = child
            last = child
        return me

    folder('', tree)
    offset = 48 + len(names) + 32 * len(table) + 16 * len(dirs)
    f = io.BytesIO(); f.write(struct.pack('<4s6I', b'LTAR', 3, len(names), len(dirs), len(table), 1, 0) + bytes(20) + bytes(names))
    for name, size in table:
        f.write(struct.pack('<IQQQI', name, offset, size, size, 0)); offset += size
    for d in dirs:
        f.write(struct.pack('<4I', *d))
    return f.getvalue(), contents


def write(path, files):
    """files: (path in the archive with /, contents)"""
    first, contents = head([(n, d, len(d)) for n, d in files])
    with open(path + '.tmp', 'wb') as f:
        f.write(first)
        for c in contents:
            f.write(c)
    os.replace(path + '.tmp', path)


# An archive that has most of its contents in others: the port puts it together while the game reads it (runtime/gp_joined.c). It starts with
#     8 bytes JOINED1\0, u64 size of the archive as the game sees it, u32 number of sources, u32 number of pieces
#     each source: u64 size, 1024 bytes path
#     each piece, in order and without gaps: u64 place in the archive, u64 length, u64 place in the source, u64 source (0: this file, 1: the first)
JOINED = b'JOINED1\0'


def write_joined(path, files):
    """files: (path in the archive with /, [contents: bytes, (file, from, to), or with True after these: a copy of that])"""
    size = lambda p: len(p) if isinstance(p, bytes) else p[2] - p[1]
    first, contents = head([(n, d, sum(map(size, d))) for n, d in files]); sources, parts, own, at, kept = [], [], [], 0, 0
    for p in [first] + [p for c in contents for p in c]:
        n = size(p)
        if not n: continue
        if isinstance(p, bytes) or len(p) == 4: parts.append([at, n, kept, 0]); own.append(p); kept += n
        else:
            if p[0] not in sources: sources.append(p[0])
            parts.append([at, n, p[1], sources.index(p[0]) + 1])
        at += n
    begin = 24 + 1032 * len(sources) + 32 * len(parts)
    with open(path + '.tmp', 'wb') as f:
        f.write(JOINED + struct.pack('<Q2I', at, len(sources), len(parts)))
        for s in sources:
            raw = os.fsencode(os.path.abspath(s))
            if len(raw) > 1023: raise ValueError('%s: the path is too long' % s)
            f.write(struct.pack('<Q1024s', os.path.getsize(s), raw))
        for a, n, b, s in parts: f.write(struct.pack('<4Q', a, n, b if s else begin + b, s))
        for p in own:
            if not isinstance(p, bytes):
                with open(p[0], 'rb') as g: g.seek(p[1]); p = g.read(p[2] - p[1])
            f.write(p)
    os.replace(path + '.tmp', path)


class Joined(io.RawIOBase):
    """reads such an archive as the game does"""
    def __init__(self, path):
        self.own = open(path, 'rb'); magic, self.size, ns, np = struct.unpack('<8sQ2I', self.own.read(24))
        if magic != JOINED: raise ValueError('%s is not a joined archive' % path)
        self.files = [self.own]
        for _ in range(ns): _, raw = struct.unpack('<Q1024s', self.own.read(1032)); self.files.append(open(os.fsdecode(raw.rstrip(b'\0')), 'rb'))
        self.parts = [struct.unpack('<4Q', self.own.read(32)) for _ in range(np)]; self.starts = [p[0] for p in self.parts]; self.at = 0

    def seek(self, to, how=0): self.at = to + (0, self.at, self.size)[how]; return self.at

    def read(self, n=-1):
        n = self.size - self.at if n < 0 else min(n, self.size - self.at); out = []
        while n > 0:
            a, l, b, s = self.parts[bisect.bisect_right(self.starts, self.at) - 1]; k = min(n, a + l - self.at); f = self.files[s]; f.seek(b + self.at - a); d = f.read(k)
            if len(d) != k: raise ValueError('the source is shorter than it should be')
            out.append(d); self.at += k; n -= k
        return b''.join(out)
