#!/usr/bin/env python3
"""List/extract files from LithTech LTAR v3 archives (.Arch00). Read-only on input."""
import struct, sys, os, zlib

def read(path):
    f = open(path, 'rb')
    magic, ver, nsz, ndir, nfile = struct.unpack('<4sIIII', f.read(20))
    if magic != b'LTAR' or ver != 3:
        raise SystemExit(f'{path}: not LTAR v3')
    f.seek(0x30)
    names = f.read(nsz)
    files = [struct.unpack('<IQQQI', f.read(32)) for _ in range(nfile)]
    dirs = [struct.unpack('<IIII', f.read(16)) for _ in range(ndir)]
    name = lambda o: names[o:names.index(b'\0', o)].decode('latin1')
    out, fi = [], 0
    for d in dirs:  # files are stored in directory order
        dn = name(d[0])
        for _ in range(d[3]):
            no, off, csz, sz, comp = files[fi]; fi += 1
            out.append((os.path.join(dn, name(no)).replace('\\', '/'), off, csz, sz, comp))
    assert fi == nfile, (fi, nfile)
    return f, out

def data(f, e):
    _, off, csz, sz, comp = e
    f.seek(off); b = f.read(csz)
    if comp:
        b = zlib.decompress(b)
    if len(b) != sz:
        raise SystemExit(f'{e[0]}: size {len(b)} != {sz}')
    return b

def archive_list(game):
    """The archives the engine opens, in order; a later one overrides an earlier one."""
    cfg = next((f for f in os.listdir(game) if f.lower() == 'default.archcfg'), None)
    if not cfg:
        raise FileNotFoundError('Default.archcfg')
    lines = [l.strip() for l in open(os.path.join(game, cfg), encoding='latin1')]
    return [l for l in lines if l and not l.startswith(';')]


def newest(game, wanted):
    """(path in the archive, contents) of the file the engine would use: the one in the last archive that holds it.
    wanted is a full path, or a file name alone."""
    wanted, full = wanted.lower(), '/' in wanted
    for name in reversed(archive_list(game)):
        path = os.path.join(game, name)
        if not os.path.isfile(path):                    # the list can also name a folder
            continue
        f, entries = read(path)
        with f:
            for e in entries:
                if (e[0] if full else os.path.basename(e[0])).lower() == wanted:
                    return e[0], data(f, e)
    return None


if __name__ == '__main__':
    f, ents = read(sys.argv[1])
    pat = sys.argv[2].lower() if len(sys.argv) > 2 else None
    for e in ents:
        if pat and pat not in e[0].lower(): continue
        if len(sys.argv) > 3:
            dst = os.path.join(sys.argv[3], os.path.basename(e[0]))
            open(dst, 'wb').write(data(f, e)); print('wrote', dst, e[3])
        else:
            print(e[0], e[3], 'z' if e[4] else '')
