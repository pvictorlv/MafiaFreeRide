"""Iteração dos UObjects do jogo a partir de GUObjectArray + FNamePool."""

from __future__ import annotations

from ue_mem import Process
from find_names import Names

GUOBJECTARRAY = 0x14B03F1F0
FNAMEPOOL = 0x14AF52540
ITEM_SIZE = 20
CHUNK = 64 * 1024

# UObjectBase (confirmado): ClassPrivate +0x10, NamePrivate +0x18, OuterPrivate +0x20
OFF_CLASS, OFF_NAME, OFF_OUTER = 0x10, 0x18, 0x20


class World:
    def __init__(self, p: Process | None = None):
        self.p = p or Process()
        self.names = Names(self.p, FNAMEPOOL)

    def objects(self):
        p = self.p
        num = p.i32(GUOBJECTARRAY + 0x10 + 0x14)
        chunks = p.u64(GUOBJECTARRAY + 0x10)
        for c in range(-(-num // CHUNK)):
            base = p.u64(chunks + c * 8)
            count = min(CHUNK, num - c * CHUNK)
            raw = p.read(base, count * ITEM_SIZE)
            for i in range(count):
                obj = int.from_bytes(raw[i * ITEM_SIZE: i * ITEM_SIZE + 8], "little")
                if obj:
                    yield c * CHUNK + i, obj

    def name(self, obj: int) -> str:
        return self.names.fname(obj + OFF_NAME)

    def class_name(self, obj: int) -> str:
        cls = self.p.u64(obj + OFF_CLASS)
        return self.name(cls) if cls else "?"

    def outer(self, obj: int) -> int:
        return self.p.u64(obj + OFF_OUTER) or 0

    def path(self, obj: int) -> str:
        parts = []
        while obj:
            parts.append(self.name(obj))
            obj = self.outer(obj)
        return ".".join(reversed(parts))

    def find(self, name: str, outer_name: str | None = None, class_name: str | None = None) -> list[int]:
        out = []
        for _, obj in self.objects():
            if self.name(obj) != name:
                continue
            if outer_name and self.name(self.outer(obj)) != outer_name:
                continue
            if class_name and self.class_name(obj) != class_name:
                continue
            out.append(obj)
        return out
