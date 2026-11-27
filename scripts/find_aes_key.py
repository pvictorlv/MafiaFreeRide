"""Acha a chave AES dos paks lendo a memória do jogo em execução.

Cada contêiner IoStore montado guarda a chave na memória para descriptografar
sob demanda. Este script lê (só leitura) a memória do processo e testa
candidatos de 32 bytes contra o índice criptografado de um .pak: a chave certa
faz o primeiro bloco virar o mount point "../../../".

Fase 1 (rápida): 16 bytes zerados (GUID da chave principal) seguidos de 32 bytes
            sem palavras zeradas, padrão de FGuid + FAESKey lado a lado.
Fase 2 (ampla): qualquer janela de 32 bytes, alinhada em 8, cujos 4 qwords não
            parecem ponteiros nem inteiros pequenos.

Uso: python -I find_aes_key.py [--pak CAMINHO] [--process NOME] [--phase2]
"""

from __future__ import annotations

import argparse
import ctypes
import ctypes.wintypes as wt
import struct
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
from Crypto.Cipher import AES

DEFAULT_PAK = Path(
    r"E:\SteamLibrary\steamapps\common\Mafia The Old Country\MafiaTheOldCountry"
    r"\Content\Paks\pakchunk0-Windows.pak"
)
DEFAULT_PROCESS = "MafiaTheOldCountry.exe"
PAK_MAGIC = 0x5A6F12E1
MOUNT_PREFIX = b"../../../"
CHUNK = 64 * 1024 * 1024

PROCESS_QUERY_INFORMATION = 0x0400
PROCESS_VM_READ = 0x0010
MEM_COMMIT = 0x1000
READABLE = {0x02, 0x04, 0x08, 0x20, 0x40, 0x80}  # R, RW, WC, XR, XRW, XWC
PAGE_GUARD = 0x100


class MemoryBasicInformation(ctypes.Structure):
    _fields_ = [
        ("BaseAddress", ctypes.c_void_p),
        ("AllocationBase", ctypes.c_void_p),
        ("AllocationProtect", wt.DWORD),
        ("PartitionId", wt.WORD),
        ("RegionSize", ctypes.c_size_t),
        ("State", wt.DWORD),
        ("Protect", wt.DWORD),
        ("Type", wt.DWORD),
    ]


kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
kernel32.OpenProcess.restype = wt.HANDLE
kernel32.VirtualQueryEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.POINTER(MemoryBasicInformation), ctypes.c_size_t]
kernel32.VirtualQueryEx.restype = ctypes.c_size_t
kernel32.ReadProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
kernel32.ReadProcessMemory.restype = wt.BOOL


def read_encrypted_index_block(pak: Path) -> bytes:
    """Primeiro bloco de 16 bytes do índice criptografado, via footer do pak."""
    size = pak.stat().st_size
    with pak.open("rb") as f:
        f.seek(size - 512)
        tail = f.read(512)
        pos = tail.rfind(struct.pack("<I", PAK_MAGIC))
        if pos < 0:
            raise SystemExit(f"Footer de pak não encontrado em {pak}")
        if tail[pos - 1] != 1:
            raise SystemExit("Índice deste pak não está criptografado")
        _version, index_offset, _index_size = struct.unpack_from("<IQQ", tail, pos + 4)
        f.seek(index_offset)
        return f.read(16)


def find_pid(process_name: str) -> int:
    out = subprocess.run(
        ["tasklist", "/FI", f"IMAGENAME eq {process_name}", "/FO", "CSV", "/NH"],
        capture_output=True, text=True, check=True,
    ).stdout
    for line in out.splitlines():
        parts = [p.strip('"') for p in line.split('","')]
        if len(parts) > 1 and parts[0].strip('"').lower() == process_name.lower():
            return int(parts[1])
    raise SystemExit(f"Processo {process_name} não está rodando")


def readable_regions(handle):
    address = 0
    mbi = MemoryBasicInformation()
    while kernel32.VirtualQueryEx(handle, ctypes.c_void_p(address), ctypes.byref(mbi), ctypes.sizeof(mbi)):
        base, size = mbi.BaseAddress or 0, mbi.RegionSize
        if mbi.State == MEM_COMMIT and (mbi.Protect & 0xFF) in READABLE and not mbi.Protect & PAGE_GUARD:
            yield base, size
        address = base + size
        if address >= 0x7FFFFFFFFFFF:
            break


def read_chunks(handle, base: int, size: int):
    offset = 0
    while offset < size:
        n = min(CHUNK, size - offset)
        buf = (ctypes.c_char * n)()
        got = ctypes.c_size_t()
        if kernel32.ReadProcessMemory(handle, ctypes.c_void_p(base + offset), buf, n, ctypes.byref(got)) and got.value:
            yield base + offset, bytes(buf[: got.value])
        offset += n


def phase1_candidates(data: bytes):
    """16 bytes zero + 32 bytes sem dword zero, alinhado em 4."""
    words = np.frombuffer(data, dtype=np.uint32, count=len(data) // 4)
    if len(words) < 12:
        return
    zero = words == 0
    n = len(words) - 11
    mask = zero[0:n] & zero[1:n + 1] & zero[2:n + 2] & zero[3:n + 3]
    for k in range(4, 12):
        mask &= ~zero[k:n + k]
    for i in np.flatnonzero(mask):
        start = (int(i) + 4) * 4
        yield data[start:start + 32]


def phase2_candidates(data: bytes):
    """Janelas de 32 bytes alinhadas em 8 cujos qwords não parecem ponteiro/int."""
    q = np.frombuffer(data, dtype=np.uint64, count=len(data) // 8)
    if len(q) < 4:
        return
    hi = q >> np.uint64(48)
    ok = (hi != 0) & (hi != 0xFFFF)
    n = len(q) - 3
    mask = ok[0:n] & ok[1:n + 1] & ok[2:n + 2] & ok[3:n + 3]
    for i in np.flatnonzero(mask):
        start = int(i) * 8
        yield data[start:start + 32]


def key_variants(key: bytes):
    yield key
    # Alguns jogos guardam a chave com cada dword invertido.
    yield b"".join(key[i:i + 4][::-1] for i in range(0, 32, 4))


def is_key(key: bytes, block: bytes) -> bool:
    plain = AES.new(key, AES.MODE_ECB).decrypt(block)
    length = struct.unpack_from("<i", plain)[0]
    return 0 < length <= 1024 and plain[4:13] == MOUNT_PREFIX


def scan(handle, block: bytes, candidates_fn, label: str) -> bytes | None:
    tested: set[bytes] = set()
    scanned = 0
    started = time.time()
    for base, size in readable_regions(handle):
        for _addr, data in read_chunks(handle, base, size):
            scanned += len(data)
            for cand in candidates_fn(data):
                if cand in tested or len(set(cand)) < 16:
                    continue
                tested.add(cand)
                for key in key_variants(cand):
                    if is_key(key, block):
                        return key
        print(f"\r[{label}] {scanned / 2**30:6.2f} GiB lidos, {len(tested):,} candidatos, "
              f"{time.time() - started:5.0f}s", end="", flush=True)
    print()
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pak", type=Path, default=DEFAULT_PAK)
    parser.add_argument("--process", default=DEFAULT_PROCESS)
    parser.add_argument("--phase2", action="store_true", help="pula direto para a busca ampla")
    args = parser.parse_args()

    block = read_encrypted_index_block(args.pak)
    pid = find_pid(args.process)
    handle = kernel32.OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, False, pid)
    if not handle:
        raise SystemExit(f"OpenProcess falhou (erro {ctypes.get_last_error()})")
    print(f"PID {pid}, bloco do índice {block.hex()}")

    phases = [("ampla", phase2_candidates)] if args.phase2 else [
        ("GUID+chave", phase1_candidates), ("ampla", phase2_candidates)]
    for label, fn in phases:
        key = scan(handle, block, fn, label)
        if key:
            print(f"\nCHAVE AES ENCONTRADA: 0x{key.hex().upper()}")
            return 0
        print(f"Fase '{label}' não achou a chave.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
