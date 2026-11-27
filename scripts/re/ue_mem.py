"""Leitura externa (só leitura) da memória do jogo e estruturas básicas da UE 5.4.

Usado para achar endereços que o UE4SS não encontra sozinho (GUObjectArray,
StaticConstructObject_Internal etc.) e gerar assinaturas para UE4SS_Signatures.
"""

from __future__ import annotations

import ctypes
import ctypes.wintypes as wt
import struct
import subprocess
from dataclasses import dataclass
from functools import cached_property

import numpy as np

PROCESS_NAME = "MafiaTheOldCountry.exe"

kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)
kernel32.OpenProcess.restype = wt.HANDLE
kernel32.ReadProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
kernel32.ReadProcessMemory.restype = wt.BOOL
psapi.EnumProcessModulesEx.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD), wt.DWORD]

IMAGE_SCN_MEM_EXECUTE = 0x20000000
IMAGE_SCN_MEM_WRITE = 0x80000000


@dataclass(frozen=True)
class Section:
    name: str
    va: int          # endereço absoluto
    size: int
    characteristics: int

    @property
    def executable(self) -> bool:
        return bool(self.characteristics & IMAGE_SCN_MEM_EXECUTE)

    @property
    def writable(self) -> bool:
        return bool(self.characteristics & IMAGE_SCN_MEM_WRITE)

    def contains(self, addr: int) -> bool:
        return self.va <= addr < self.va + self.size


def find_pid(name: str = PROCESS_NAME) -> int:
    out = subprocess.run(["tasklist", "/FI", f"IMAGENAME eq {name}", "/FO", "CSV", "/NH"],
                         capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        parts = line.strip().strip('"').split('","')
        if len(parts) > 1 and parts[0].lower() == name.lower():
            return int(parts[1])
    raise SystemExit(f"{name} não está rodando")


class Process:
    def __init__(self, name: str = PROCESS_NAME):
        self.pid = find_pid(name)
        self.handle = kernel32.OpenProcess(0x0410, False, self.pid)
        if not self.handle:
            raise SystemExit(f"OpenProcess falhou: {ctypes.get_last_error()}")
        mods = (ctypes.c_void_p * 1024)()
        need = wt.DWORD()
        psapi.EnumProcessModulesEx(self.handle, mods, ctypes.sizeof(mods), ctypes.byref(need), 3)
        self.base: int = mods[0]
        self._section_cache: dict[str, bytes] = {}

    # ---- leitura primitiva -------------------------------------------------
    def read(self, addr: int, n: int) -> bytes | None:
        buf = (ctypes.c_char * n)()
        got = ctypes.c_size_t()
        if not kernel32.ReadProcessMemory(self.handle, ctypes.c_void_p(addr), buf, n, ctypes.byref(got)):
            return None
        return bytes(buf[: got.value])

    def u64(self, addr: int) -> int | None:
        b = self.read(addr, 8)
        return struct.unpack("<Q", b)[0] if b and len(b) == 8 else None

    def u32(self, addr: int) -> int | None:
        b = self.read(addr, 4)
        return struct.unpack("<I", b)[0] if b and len(b) == 4 else None

    def i32(self, addr: int) -> int | None:
        b = self.read(addr, 4)
        return struct.unpack("<i", b)[0] if b and len(b) == 4 else None

    # ---- imagem PE ---------------------------------------------------------
    @cached_property
    def sections(self) -> list[Section]:
        hdr = self.read(self.base, 0x1000)
        pe = struct.unpack_from("<I", hdr, 0x3C)[0]
        nsec = struct.unpack_from("<H", hdr, pe + 6)[0]
        optsz = struct.unpack_from("<H", hdr, pe + 20)[0]
        first = pe + 24 + optsz
        out = []
        for i in range(nsec):
            name, vsize, va = struct.unpack_from("<8sII", hdr, first + i * 40)
            chars = struct.unpack_from("<I", hdr, first + i * 40 + 36)[0]
            out.append(Section(name.rstrip(b"\0").decode(errors="replace"), self.base + va, vsize, chars))
        return out

    def section_of(self, addr: int) -> Section | None:
        return next((s for s in self.sections if s.contains(addr)), None)

    def is_code(self, addr: int) -> bool:
        s = self.section_of(addr)
        return bool(s and s.executable)

    def section_bytes(self, sec: Section) -> bytes:
        """Lê a seção inteira, página a página (páginas ilegíveis viram zero)."""
        if sec.name in self._section_cache:
            return self._section_cache[sec.name]
        chunks, page = [], 0x1000
        step = 16 * 1024 * 1024
        for off in range(0, sec.size, step):
            n = min(step, sec.size - off)
            data = self.read(sec.va + off, n)
            if data is None or len(data) < n:
                data = b"".join(self.read(sec.va + off + p, page) or b"\0" * page for p in range(0, n, page))[:n]
            chunks.append(data)
        blob = b"".join(chunks)
        self._section_cache[sec.name] = blob
        return blob

    @property
    def code_sections(self) -> list[Section]:
        return [s for s in self.sections if s.executable]

    @property
    def data_sections(self) -> list[Section]:
        return [s for s in self.sections if s.writable and not s.executable]


# ---- RIP-relative ----------------------------------------------------------
def rip_targets(blob: bytes, sec_va: int, disp_offset: int, instr_len: int) -> np.ndarray:
    """Para cada posição i, alvo = sec_va + i + instr_len + int32(blob[i+disp_offset])."""
    arr = np.frombuffer(blob, dtype=np.uint8)
    n = len(arr) - instr_len
    d = (arr[disp_offset:disp_offset + n].astype(np.int64)
         | (arr[disp_offset + 1:disp_offset + 1 + n].astype(np.int64) << 8)
         | (arr[disp_offset + 2:disp_offset + 2 + n].astype(np.int64) << 16)
         | (arr[disp_offset + 3:disp_offset + 3 + n].astype(np.int64) << 24))
    d = np.where(d >= 2**31, d - 2**32, d)
    return sec_va + np.arange(n, dtype=np.int64) + instr_len + d


def find_rip_refs(proc: Process, target_lo: int, target_hi: int):
    """Instruções 48/4C 8B|8D|89 modrm(rip) que apontam para [target_lo, target_hi)."""
    hits = []
    for sec in proc.code_sections:
        blob = proc.section_bytes(sec)
        arr = np.frombuffer(blob, dtype=np.uint8)
        tg = rip_targets(blob, sec.va, 3, 7)
        n = len(tg)
        rex = (arr[:n] == 0x48) | (arr[:n] == 0x4C)
        op = (arr[1:n + 1] == 0x8B) | (arr[1:n + 1] == 0x8D) | (arr[1:n + 1] == 0x89)
        modrm = (arr[2:n + 2] & 0xC7) == 0x05
        mask = rex & op & modrm & (tg >= target_lo) & (tg < target_hi)
        for i in np.flatnonzero(mask):
            hits.append((sec.va + int(i), int(tg[i])))
    return hits


def call_targets(proc: Process) -> dict[int, int]:
    """Contagem de alvos de CALL rel32 (E8) que caem em código."""
    counts: dict[int, int] = {}
    for sec in proc.code_sections:
        blob = proc.section_bytes(sec)
        arr = np.frombuffer(blob, dtype=np.uint8)
        tg = rip_targets(blob, sec.va, 1, 5)
        mask = arr[: len(tg)] == 0xE8
        vals, cnts = np.unique(tg[mask], return_counts=True)
        for v, c in zip(vals.tolist(), cnts.tolist()):
            if proc.is_code(v):
                counts[v] = counts.get(v, 0) + c
    return counts


# ---- AOB -------------------------------------------------------------------
def make_sig(proc: Process, addr: int, n_instr: int) -> str:
    """AOB das n_instr instruções a partir de addr, com curinga em disp RIP e rel32 de call/jmp."""
    import capstone
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
    md.detail = True
    code = proc.read(addr, n_instr * 15)
    parts: list[str] = []
    for count, ins in enumerate(md.disasm(code, addr)):
        if count >= n_instr:
            break
        raw = [f"{b:02X}" for b in ins.bytes]
        wild: set[int] = set()
        if ins.disp_size and any(op.type == capstone.x86.X86_OP_MEM and op.mem.base == capstone.x86.X86_REG_RIP for op in ins.operands):
            wild.update(range(ins.disp_offset, ins.disp_offset + ins.disp_size))
        if ins.group(capstone.CS_GRP_JUMP) or ins.group(capstone.CS_GRP_CALL):
            if ins.imm_size == 4:
                wild.update(range(ins.imm_offset, ins.imm_offset + 4))
        parts.extend("??" if i in wild else b for i, b in enumerate(raw))
    return " ".join(parts)


def unique_sig(proc: Process, addr: int, min_instr: int = 3, max_instr: int = 12) -> str | None:
    """Menor assinatura a partir de addr que só casa em addr."""
    for n in range(min_instr, max_instr + 1):
        sig = make_sig(proc, addr, n)
        if len(sig.replace("??", "").split()) < 6:
            continue
        hits = aob_matches(proc, sig)
        if hits == [addr]:
            return sig
        if addr not in hits:
            return None
    return None

def aob_to_regex(aob: str):
    import re
    parts = aob.split()
    return re.compile(b"".join(b"." if p == "??" else re.escape(bytes([int(p, 16)])) for p in parts), re.DOTALL)


def aob_matches(proc: Process, aob: str) -> list[int]:
    rx = aob_to_regex(aob)
    out = []
    for sec in proc.code_sections:
        blob = proc.section_bytes(sec)
        out.extend(sec.va + m.start() for m in rx.finditer(blob))
    return out
