"""Mede FPS médio ao vivo e testa CVars de renderização (A/B) pela ponte.

Uso: python scripts/perf_ab.py "cvar valor" ["cvar valor" ...]
Cada CVar é aplicado sozinho, medido, e depois restaurado ao valor original.
Mudanças só valem para a sessão atual do jogo.
"""

from __future__ import annotations

import statistics
import sys
import time

from bridge import call

CHANNEL = "e"
SAMPLES = 25


def lua_delta() -> str:
    return "print(UEHelpers.GetGameplayStatics():GetWorldDeltaSeconds(UEHelpers.GetWorld()))"


def measure(label: str) -> float:
    time.sleep(2.0)  # deixa o efeito da mudança assentar
    deltas = []
    for _ in range(SAMPLES):
        out = call(CHANNEL, lua_delta(), timeout=20).strip()
        try:
            deltas.append(float(out.splitlines()[-1]))
        except ValueError:
            pass
        time.sleep(0.15)
    med = statistics.median(deltas)
    p90 = sorted(deltas)[int(len(deltas) * 0.9) - 1]
    print(f"{label:45} {1 / med:5.1f} fps (mediana {med * 1000:5.1f} ms, p90 {p90 * 1000:5.1f} ms)")
    return 1 / med


def console(cmd: str) -> None:
    call(CHANNEL, f"""
local ks = StaticFindObject('/Script/Engine.Default__KismetSystemLibrary')
ks:ExecuteConsoleCommand(UEHelpers.GetWorld(), '{cmd}', UEHelpers.GetPlayerController())
""", timeout=20)


def read_cvar(name: str) -> float:
    out = call(CHANNEL, f"print(StaticFindObject('/Script/Engine.Default__KismetSystemLibrary'):GetConsoleVariableFloatValue('{name}'))", timeout=20)
    return float(out.strip().splitlines()[-1])


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    base = measure("base")
    for spec in sys.argv[1:]:
        name, value = spec.split()
        original = read_cvar(name)
        console(f"{name} {value}")
        fps = measure(f"{name} {value} (era {original:g})")
        print(f"{'':45} {fps - base:+.1f} fps vs base")
        console(f"{name} {original:g}")
    measure("base (depois de restaurar)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
