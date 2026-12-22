#!/usr/bin/env python3
"""Can this folder be converted? Used by the launcher (convert.py --inspect) and by prepare.py.

Any version and language of the single-player game can be used as long as its program files are plain: the converter reads
the machine code from the files, so a file whose code is encrypted by a copy protection has nothing to convert.
module_hashes.json lists the files of the version the port is tested with (1.08, as sold by GOG); other versions are
accepted and reported as untested. Nothing here executes game code or changes the game.
"""
import collections, hashlib, json, math, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'pydeps'))
sys.path.insert(0, os.path.join(HERE, '..', '.pydeps'))
import pefile  # noqa: E402
import ltar  # noqa: E402

IN_FOLDER = ['FEAR.exe', 'EngineServer.dll', 'GameDatabase.dll', 'StringEditRuntime.dll', 'LTMemory.dll', 'SndDrv.dll',
             'msvcr71.dll', 'msvcp71.dll', 'binkw32.dll']
IN_ARCHIVES = ['ClientFx.fxd', 'GameClient.dll', 'GameServer.dll']       # the newest archive that has them counts
TESTED = json.load(open(os.path.join(HERE, 'module_hashes.json')))
PROTECTIONS = {'.bind': 'Steam', '.securom': 'SecuROM', 'stxt774': 'SafeDisc', 'stxt371': 'SafeDisc'}
ENCRYPTED = 7.5         # bits per byte: x86 code has 6 to 6.7, encrypted or packed code almost 8


def entropy(data):
    n = len(data)
    return -sum(c / n * math.log2(c / n) for c in collections.Counter(data).values()) if n else 0.0


def module_problem(name, raw):
    """Why this module cannot be converted, for the player; None when it can."""
    try:
        pe = pefile.PE(data=raw, fast_load=True)
    except pefile.PEFormatError:
        return f'{name} is damaged. Copy or install the game again.'
    if pe.FILE_HEADER.Machine != 0x14c:
        return f'{name} is not a 32-bit Windows file.'
    sections = [(s.Name.rstrip(b'\0').decode('latin1'), s) for s in pe.sections]
    protection = next((PROTECTIONS[n.lower()] for n, _ in sections if n.lower() in PROTECTIONS), None)
    code = [s for _, s in sections if s.Characteristics & 0x20000000 and s.SizeOfRawData >= 4096]
    if protection or any(entropy(s.get_data()) > ENCRYPTED for s in code):
        return (f'{name} has {protection + " " if protection else ""}copy protection, which encrypts the program. '
                f'It can\'t be converted for the Mac. A copy without copy protection works, such as the one from GOG.')
    if not pe.OPTIONAL_HEADER.DATA_DIRECTORY[5].Size and pe.OPTIONAL_HEADER.AddressOfEntryPoint:
        return f'{name} was changed in a way that removed data the setup needs. Use the original file.'
    return None


def archives(game):
    return ltar.archive_list(game)


def inspect(game):
    """(True, 'tested' or 'untested') or (False, the problem for the player)."""
    missing = [n for n in IN_FOLDER if not os.path.isfile(os.path.join(game, n))]
    try:
        missing += [n for n in archives(game) if not os.path.isfile(os.path.join(game, n)) and not os.path.isdir(os.path.join(game, n))]
    except FileNotFoundError:
        missing.append('Default.archcfg')
    if missing:
        more = f' and {len(missing) - 1} more file{"s" if len(missing) > 2 else ""} are' if len(missing) > 1 else ' is'
        return False, f'This copy of the game is incomplete: {missing[0]}{more} missing. Copy or install the whole game again.'
    tested = True
    for name in IN_FOLDER + IN_ARCHIVES:
        if name in IN_FOLDER:
            raw = open(os.path.join(game, name), 'rb').read()
        else:
            found = ltar.newest(game, name)
            if not found:
                return False, f'This copy of the game is incomplete: {name} is not in its archives. Copy or install the whole game again.'
            raw = found[1]
        if hashlib.sha256(raw).hexdigest() != TESTED[name]:
            tested = False
            problem = module_problem(name, raw)
            if problem:
                return False, problem
    return True, 'tested' if tested else 'untested'


if __name__ == '__main__':
    print(*inspect(sys.argv[1]))
