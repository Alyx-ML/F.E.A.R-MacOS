#!/usr/bin/env python3
"""Builds the options menu archive again with the choices that came after tools/options.py.

A change in tools/ makes every player convert the game again, which takes minutes. This takes a moment: it uses options.py as it
is, with a changed list. The launcher runs it when the archive does not have MARK yet.

usage: menu.py <game dir> <output archive>
"""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools'))
import options  # noqa: E402

MARK = 'PerformanceOptionSetting_MacFXTemporal'                  # gp_launcher.m looks for it


def change(record):
    rec, var, settings, score, label, tip = record
    if var == 'MacAntiAliasing':
        # The first setting is what the game's own presets choose: that stays SMAA 2x. 3: gp_enhance.m
        settings = [settings[0], (MARK, 3)] + settings[1:]
        label = 'Anti-Aliasing'
        tip = ('SMAA 2x combines two frames. MetalFX Temporal combines many: the calmest picture, also with MetalFX Upscaling, but slower.')
    elif var == 'MacHDR':
        settings = [(name, value or options.NONE) for name, value in settings]
    return rec, var, settings, score, label, tip


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    options.OPTIONS = [change(r) for r in options.OPTIONS]
    options.TEXTS[MARK] = 'MetalFX Temporal'
    options.build(sys.argv[1], sys.argv[2])
