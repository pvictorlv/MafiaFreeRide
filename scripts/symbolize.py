"""Traduz offsets da pilha de um crash (UE4SS + offset) em nomes de função via dbghelp + UE4SS.pdb.

Uso: python scripts/symbolize.py <CrashContext.runtime-xml>
"""

from __future__ import annotations

import ctypes
import ctypes.wintypes as wt
import re
import sys
from pathlib import Path

UE4SS_DLL = Path(r"E:\SteamLibrary\steamapps\common\Mafia The Old Country\MafiaTheOldCountry\Binaries\Win64\ue4ss\UE4SS.dll")
FAKE_BASE = 0x10000000


class SYMBOL_INFO(ctypes.Structure):
    _fields_ = [("SizeOfStruct", wt.ULONG), ("TypeIndex", wt.ULONG), ("Reserved", ctypes.c_ulonglong * 2),
                ("Index", wt.ULONG), ("Size", wt.ULONG), ("ModBase", ctypes.c_ulonglong), ("Flags", wt.ULONG),
                ("Value", ctypes.c_ulonglong), ("Address", ctypes.c_ulonglong), ("Register", wt.ULONG),
                ("Scope", wt.ULONG), ("Tag", wt.ULONG), ("NameLen", wt.ULONG), ("MaxNameLen", wt.ULONG),
                ("Name", ctypes.c_char * 1024)]


class IMAGEHLP_LINE64(ctypes.Structure):
    _fields_ = [("SizeOfStruct", wt.DWORD), ("Key", ctypes.c_void_p), ("LineNumber", wt.DWORD),
                ("FileName", ctypes.c_char_p), ("Address", ctypes.c_ulonglong)]


def main() -> int:
    xml = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
    m = re.search(r"<PCallStack>(.*?)</PCallStack>", xml, re.S)
    frames = re.findall(r"(\S+) 0x[0-9a-fA-F]+ \+ ([0-9a-fA-F]+)", m.group(1)) if m else []
    dbg = ctypes.WinDLL("dbghelp")
    proc = wt.HANDLE(0x1234)
    dbg.SymSetOptions(0x2 | 0x10)  # UNDNAME | LOAD_LINES
    if not dbg.SymInitialize(proc, str(UE4SS_DLL.parent).encode(), False):
        raise SystemExit("SymInitialize falhou")
    dbg.SymLoadModuleEx.restype = ctypes.c_ulonglong
    base = dbg.SymLoadModuleEx(proc, None, str(UE4SS_DLL).encode(), None, ctypes.c_ulonglong(FAKE_BASE), 0, None, 0)
    if not base:
        raise SystemExit("SymLoadModuleEx falhou")
    for module, off in frames[:25]:
        if module != "UE4SS":
            print(f"{module}+{off}")
            continue
        addr = ctypes.c_ulonglong(base + int(off, 16))
        sym = SYMBOL_INFO(SizeOfStruct=ctypes.sizeof(SYMBOL_INFO) - 1024, MaxNameLen=1024)
        disp = ctypes.c_ulonglong()
        name = sym.Name.decode(errors="replace") if dbg.SymFromAddr(proc, addr, ctypes.byref(disp), ctypes.byref(sym)) else "?"
        line = IMAGEHLP_LINE64(SizeOfStruct=ctypes.sizeof(IMAGEHLP_LINE64))
        d32 = wt.DWORD()
        where = ""
        if dbg.SymGetLineFromAddr64(proc, addr, ctypes.byref(d32), ctypes.byref(line)):
            where = f"  ({Path(line.FileName.decode(errors='replace')).name}:{line.LineNumber})"
        print(f"UE4SS+{off}  {name}{where}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
