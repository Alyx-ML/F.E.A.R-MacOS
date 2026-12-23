"""Writes a LithTech LTAR archive laid out as the game's own are: every folder once, below its parent, folders and files in order.
(tools/options.py writes a simpler one, which is enough for its two files. With several files in a folder, the game then misses some.)"""
import os, struct

NONE = 0xffffffff


def write(path, files):
    """files: (path in the archive with /, contents)"""
    tree = {}
    for full, data in files:
        at = tree
        *folders, name = full.split('/')
        for f in folders:
            at = at.setdefault(f, {})
        if name in at: raise ValueError('%s twice' % full)
        at[name] = data
    names, dirs, table, contents = bytearray(4), [], [], []

    def text(s):
        at = len(names); raw = s.encode('latin1') + b'\0'
        names.extend(raw + b'\0' * (-len(raw) % 4))
        return at

    def folder(full, d):
        me = len(dirs); mine = sorted((k for k in d if not isinstance(d[k], dict)), key=str.lower)
        dirs.append([text(full) if full else 0, NONE, NONE, len(mine)])
        for k in mine:
            table.append((text(k), len(d[k]))); contents.append(d[k])
        last = None
        for k in sorted((k for k in d if isinstance(d[k], dict)), key=str.lower):
            child = folder(full + '\\' + k if full else k, d[k])
            if last is None: dirs[me][1] = child
            else: dirs[last][2] = child
            last = child
        return me

    folder('', tree)
    offset = 48 + len(names) + 32 * len(table) + 16 * len(dirs)
    with open(path + '.tmp', 'wb') as f:
        f.write(struct.pack('<4s6I', b'LTAR', 3, len(names), len(dirs), len(table), 1, 0) + bytes(20) + bytes(names))
        for name, size in table:
            f.write(struct.pack('<IQQQI', name, offset, size, size, 0)); offset += size
        for d in dirs:
            f.write(struct.pack('<4I', *d))
        for c in contents:
            f.write(c)
    os.replace(path + '.tmp', path)
