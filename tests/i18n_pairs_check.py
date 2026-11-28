"""Checks that the bundle's T(pt, en) pairs can be swapped by value.

MafiaFreeRide relocalizes text already built at load (F12 names, CONFIG fields) by looking the
current string up in one dictionary shared by every bundled module (MFR.text / relocalize in
mods/lua/MafiaFreeRide/Scripts/main.lua). That only works when, across the bundle:
  * a Portuguese text has one English translation,
  * an English text comes from one Portuguese text,
  * no string is the Portuguese side of one pair and the English side of another.
Only literal T("...", "...") calls are checked; computed arguments are reported as a count.

Usage: python tests/i18n_pairs_check.py   (needs: pip install luaparser)
Exit code 1 when a conflict is found.
"""
import os
import re
import sys

from luaparser import ast, astnodes

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD_SCRIPT = os.path.join(ROOT, 'scripts', 'build-freeride.ps1')


def bundled_mods():
    """Source mod folders the bundle is built from, read from the build script."""
    text = open(BUILD_SCRIPT, encoding='utf-8').read()
    return re.findall(r"'[a-z_]+'\s*=\s*'(Mafia\w+)'", text)


def literal(node):
    if isinstance(node, astnodes.String):
        return node.s.decode() if isinstance(node.s, bytes) else node.s
    return None


def main():
    to_en, to_pt, computed = {}, {}, 0
    for mod in bundled_mods():
        path = os.path.join(ROOT, 'mods', 'lua', mod, 'Scripts', 'main.lua')
        tree = ast.parse(open(path, encoding='utf-8').read())
        for node in ast.walk(tree):
            if not (isinstance(node, astnodes.Call) and isinstance(node.func, astnodes.Name)
                    and node.func.id == 'T' and len(node.args) == 2):
                continue
            pt, en = literal(node.args[0]), literal(node.args[1])
            if pt is None or en is None:
                computed += 1
                continue
            if pt == en:
                continue
            to_en.setdefault(pt, set()).add((en, mod))
            to_pt.setdefault(en, set()).add((pt, mod))

    problems = []
    for pt, uses in sorted(to_en.items()):
        if len({en for en, _ in uses}) > 1:
            problems.append(f'Portuguese text with two translations: {pt!r} -> {sorted(uses)}')
    for en, uses in sorted(to_pt.items()):
        if len({pt for pt, _ in uses}) > 1:
            problems.append(f'English text from two Portuguese texts: {en!r} <- {sorted(uses)}')
    for both in sorted(set(to_en) & set(to_pt)):
        problems.append(f'String is Portuguese in one pair and English in another: {both!r}')

    print(f'{len(to_en)} pairs checked across {len(bundled_mods())} bundled mods '
          f'({computed} T calls with computed arguments not checked)')
    for p in problems:
        print('CONFLICT ' + p)
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
