"""Whether a player's archives with the new weapons and the finer things in the levels are there and up to date. Needs nothing but Python, so that the
launcher gets a quick answer.

    python3 pack.py <game folder> <archive of the weapons>        ends with 0 if there is nothing to do"""
import hashlib, os, sys

VERSION = 2                                                    # raise it when make.py makes something else than before: every player's weapons are then made again
LEVELS = 1                                                     # the same for what levels.py makes


def beside(archive): return os.path.join(os.path.dirname(os.path.abspath(archive)), 'FEARMacProps.Arch00')


def stamp(game, levels=False):
    """what the weapons, or the levels, are made with and from"""
    h = hashlib.sha256(b'%d' % (LEVELS if levels else VERSION)); folders = [game]
    if levels: h.update(b'levels ' + os.fsencode(os.path.realpath(game))); folders += [d for d in (os.path.join(game, k) for k in ('FEARXP', 'FEARXP2')) if os.path.isdir(d)]     # these point into the game's folder
    for d in folders:
        for n in sorted(os.listdir(d), key=str.lower):
            if '.arch0' in n.lower(): h.update(('%s:%d\n' % (n.lower(), os.path.getsize(os.path.join(d, n)))).encode())
    return h.hexdigest()[:16]


def note(archive): return archive + '.made'


def finished(game, archive, levels=False):
    with open(note(archive), 'w') as f: f.write('%s %d\n' % (stamp(game, levels), os.path.getsize(archive)))


def current(game, archive, levels=False):
    try:
        with open(note(archive)) as f: return f.read().split() == [stamp(game, levels), str(os.path.getsize(archive))]
    except OSError: return False


if __name__ == '__main__':
    if len(sys.argv) != 3: raise SystemExit(__doc__)
    sys.exit(0 if current(*sys.argv[1:]) and current(sys.argv[1], beside(sys.argv[2]), True) else 1)
