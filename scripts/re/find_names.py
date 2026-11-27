"""Acha o FNamePool (GNames) e o GUObjectArray pelo formato dos dados, sem AOB.

FNamePool (UE5): FRWLock(8) CurrentBlock(u32) CurrentByteCursor(u32) Blocks[8192]*
  Bloco 0 começa com as entradas "None", "ByteProperty", ...
  Entrada: header u16 = (Len << 6) | (ProbeHash << 1) | bIsWide, depois os chars.
FUObjectArray (UE5.4): ObjFirstGCIndex, ObjLastNonGCIndex, MaxObjectsNotConsideredByGC (i32),
  OpenForDisregardForGC (bool) | +0x10 ObjObjects: Objects**, PreAllocatedObjects*,
  MaxElements, NumElements, MaxChunks, NumChunks (i32)
"""

from __future__ import annotations

import struct
import sys

import numpy as np

from ue_mem import Process

ELEMENTS_PER_CHUNK = 64 * 1024


def find_name_pool(p: Process) -> int | None:
    """Procura nas seções graváveis um ponteiro para um bloco que começa com None/ByteProperty."""
    for sec in p.data_sections:
        blob = p.section_bytes(sec)
        q = np.frombuffer(blob[: len(blob) // 8 * 8], dtype=np.uint64)
        # Candidatos: qword que parece ponteiro de heap, precedido por CurrentBlock/Cursor plausíveis.
        for i in np.flatnonzero((q > 0x10000) & (q < 0x7FFFFFFFFFFF)):
            if i < 2:
                continue
            ptr = int(q[i])
            head = p.read(ptr, 32)
            if not head or head[2:6] != b"None":
                continue
            if b"ByteProperty" not in head[6:32]:
                continue
            pool = sec.va + int(i) * 8 - 0x10
            cur_block, cursor = struct.unpack_from("<II", blob, int(i) * 8 - 8)
            print(f"FNamePool @ {pool:#x}  Blocks[0]={ptr:#x}  CurrentBlock={cur_block} Cursor={cursor:#x}")
            return pool
    return None


class Names:
    def __init__(self, p: Process, pool: int):
        self.p, self.pool = p, pool
        self.cache: dict[int, str] = {}

    def entry(self, comparison_index: int) -> str:
        if comparison_index in self.cache:
            return self.cache[comparison_index]
        block, offset = comparison_index >> 16, (comparison_index & 0xFFFF) * 2
        base = self.p.u64(self.pool + 0x10 + block * 8)
        if not base:
            return f"<bad {comparison_index:#x}>"
        hdr = self.p.read(base + offset, 2)
        if not hdr:
            return f"<bad {comparison_index:#x}>"
        h = struct.unpack("<H", hdr)[0]
        wide, length = h & 1, h >> 6
        raw = self.p.read(base + offset + 2, length * (2 if wide else 1)) or b""
        s = raw.decode("utf-16-le" if wide else "latin-1", errors="replace")
        self.cache[comparison_index] = s
        return s

    def fname(self, addr: int) -> str:
        b = self.p.read(addr, 8)
        if not b:
            return "<?>"
        idx, num = struct.unpack("<II", b)
        s = self.entry(idx)
        return f"{s}_{num - 1}" if num else s


def find_guobjectarray(p: Process) -> int | None:
    for sec in p.data_sections:
        blob = p.section_bytes(sec)
        for off in range(0, len(blob) - 0x30, 8):
            objects, prealloc, max_el, num_el, max_chunks, num_chunks = struct.unpack_from("<QQiiii", blob, off)
            if not (10_000 < num_el <= max_el <= 10_000_000):
                continue
            if num_chunks != -(-num_el // ELEMENTS_PER_CHUNK) or max_chunks != -(-max_el // ELEMENTS_PER_CHUNK):
                continue
            if not (0x10000 < objects < 0x7FFFFFFFFFFF):
                continue
            addr = sec.va + off - 0x10
            print(f"GUObjectArray @ {addr:#x}  Objects={objects:#x} Num={num_el} Max={max_el} Chunks={num_chunks}/{max_chunks}")
            return addr
    return None


def object_at(p: Process, guobjectarray: int, index: int, item_size: int = 20) -> int | None:
    objects = p.u64(guobjectarray + 0x10)
    chunk = p.u64(objects + (index // ELEMENTS_PER_CHUNK) * 8)
    if not chunk:
        return None
    return p.u64(chunk + (index % ELEMENTS_PER_CHUNK) * item_size)


def main() -> int:
    p = Process()
    pool = find_name_pool(p)
    gua = find_guobjectarray(p)
    if not pool or not gua:
        print("Falhou:", "FNamePool" if not pool else "", "GUObjectArray" if not gua else "")
        return 1
    names = Names(p, pool)
    print("Primeiros nomes:", [names.entry(i) for i in (0, 3, 10)])
    # UObjectBase: vtable(8) ObjectFlags(4) InternalIndex(4) ClassPrivate(8) NamePrivate(8) OuterPrivate(8)
    for idx in range(8):
        obj = object_at(p, gua, idx)
        if not obj:
            continue
        internal = p.i32(obj + 0x0C)
        cls = p.u64(obj + 0x10)
        print(f"  [{idx}] {obj:#x} InternalIndex={internal} name={names.fname(obj + 0x18)} class={names.fname(cls + 0x18) if cls else None}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
