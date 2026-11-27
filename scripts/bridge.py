"""Cliente da ponte de comandos do MafiaDevTools (Lua dentro do jogo).

Uso:
  python scripts/bridge.py -c a "print(UEHelpers.GetPlayer():GetFullName())"
  python scripts/bridge.py -c b -f meu_script.lua
  echo "print(1+1)" | python scripts/bridge.py -c c -

Cada agente deve usar um canal próprio (a..h). O código roda no game thread;
funções auxiliares disponíveis: print, props(obj[, withValues]), funcs(obj[, stopAt]),
cls(obj), path(obj), UEHelpers.
"""

from __future__ import annotations

import argparse
import os
import sys
import time
from pathlib import Path

BRIDGE_DIR = Path(r"E:\MafiaTOC-Modding\bridge")


def call(channel: str, code: str, timeout: float = 60.0) -> str:
    BRIDGE_DIR.mkdir(exist_ok=True)
    inp = BRIDGE_DIR / f"in_{channel}.lua"
    out = BRIDGE_DIR / f"out_{channel}.txt"
    if out.exists():
        out.unlink()
    tmp = inp.with_suffix(".tmp")
    tmp.write_text(code, encoding="utf-8")
    os.replace(tmp, inp)
    deadline = time.time() + timeout
    while time.time() < deadline:
        if out.exists():
            time.sleep(0.05)
            text = out.read_text(encoding="utf-8", errors="replace")
            out.unlink()
            return text
        time.sleep(0.1)
    if inp.exists():
        inp.unlink()
        raise SystemExit("Timeout: o jogo não leu o comando (jogo fechado, UE4SS fora do ar ou mod não carregado)")
    raise SystemExit(f"Timeout: comando lido mas sem resposta em {timeout}s (travou ou demorou demais)")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-c", "--channel", default="a", choices=list("abcdefghuvwxyz"))
    ap.add_argument("-f", "--file", help="arquivo .lua para enviar")
    ap.add_argument("-t", "--timeout", type=float, default=60.0)
    ap.add_argument("code", nargs="?", help="código Lua, ou - para ler do stdin")
    args = ap.parse_args()
    if args.file:
        code = Path(args.file).read_text(encoding="utf-8")
    elif args.code == "-":
        code = sys.stdin.read()
    elif args.code:
        code = args.code
    else:
        ap.error("informe código, -f arquivo ou -")
    sys.stdout.reconfigure(encoding="utf-8")
    print(call(args.channel, code, args.timeout), end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
