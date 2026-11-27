#!/bin/sh
# uso: ticks.sh N [intervalo_s]
n=${1:-10}; dt=${2:-0.5}
for i in $(seq 1 $n); do
  python E:/MafiaTOC-Modding/scripts/bridge.py -c g -t 15 -f E:/MafiaTOC-Modding/mods/lua/MafiaPolice/tests/status.lua 2>&1 | tail -6 || exit 1
  sleep $dt
done
