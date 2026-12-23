"""Whether a player's archive with the new weapons is there and up to date. Needs nothing but Python, so that the launcher gets a quick answer.

    python3 pack.py <game folder> <archive>        ends with 0 if there is nothing to do"""
import hashlib, os, sys

VERSION = 1                                                    # raise it when make.py makes something else than before: every player's weapons are then made again


def stamp(game):
    """what the weapons are made with and from"""
    h = hashlib.sha256(b'%d' % VERSION)
    for n in sorted(os.listdir(game), key=str.lower):
        if '.arch0' in n.lower(): h.update(('%s:%d\n' % (n.lower(), os.path.getsize(os.path.join(game, n)))).encode())
    return h.hexdigest()[:16]


def note(archive): return archive + '.made'


def finished(game, archive):
    with open(note(archive), 'w') as f: f.write('%s %d\n' % (stamp(game), os.path.getsize(archive)))


def current(game, archive):
    try:
        with open(note(archive)) as f: return f.read().split() == [stamp(game), str(os.path.getsize(archive))]
    except OSError: return False


if __name__ == '__main__':
    if len(sys.argv) != 3: raise SystemExit(__doc__)
    sys.exit(0 if current(*sys.argv[1:]) else 1)
