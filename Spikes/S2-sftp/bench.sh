#!/bin/zsh
# S2 throughput benchmark: system sftp vs s2sftp, both through the same ControlMaster.
# Usage: ./bench.sh [host] [runs] [size_mib]
# Writes only under /tmp/carterm-s2 on the server and removes it at the end.
set -euo pipefail
zmodload zsh/datetime

HOST=${1:-debian_NAS}
RUNS=${2:-3}
MIB=${3:-100}
CM="$HOME/.carterm/cm/%C"
HERE=${0:A:h}
OUT="$HERE/out"
BIN="$HERE/.build/release/s2sftp"
SRC="$OUT/src-${MIB}m.bin"
RDIR=/tmp/carterm-s2
SSHOPTS=(-o ControlMaster=no -o "ControlPath=$CM" -o BatchMode=yes)

mkdir -p "$OUT"
[[ -f "$SRC" ]] || dd if=/dev/urandom of="$SRC" bs=1m count="$MIB" status=none
SUM=$(shasum -a 256 "$SRC" | cut -d' ' -f1)

ssh "${SSHOPTS[@]}" -O check "$HOST" 2>/dev/null || { echo "no ControlMaster for $HOST"; exit 1; }
ssh "${SSHOPTS[@]}" "$HOST" "mkdir -p $RDIR"

mibps() { printf "%.1f" $(( MIB / $1 )) }

timeit() {  # prints elapsed seconds of "$@"
  local t0=$EPOCHREALTIME
  "$@" >/dev/null
  printf "%.3f" $(( EPOCHREALTIME - t0 ))
}

sys_put() { print -l "put $SRC $RDIR/sys.bin" | sftp "${SSHOPTS[@]}" -b - "$HOST"; }
sys_get() { print -l "get $RDIR/sys.bin $OUT/sys-back.bin" | sftp "${SSHOPTS[@]}" -b - "$HOST"; }
s2_put() { "$BIN" --host "$HOST" --cm "$CM" --chunk $1 --window $2 put "$SRC" "$RDIR/s2.bin"; }
s2_get() { "$BIN" --host "$HOST" --cm "$CM" --chunk $1 --window $2 get "$RDIR/s2.bin" "$OUT/s2-back.bin"; }

verify() {
  local local_sum remote_sum
  local_sum=$(shasum -a 256 "$1" | cut -d' ' -f1)
  remote_sum=$(ssh "${SSHOPTS[@]}" "$HOST" "sha256sum $2" | cut -d' ' -f1)
  [[ "$local_sum" == "$SUM" && "$remote_sum" == "$SUM" ]] && echo ok || echo "MISMATCH"
}

# chunk 0 = limits@openssh.com (255 KiB). Override: S2_CONFIGS="0 16;32768 64"
CONFIGS=(${(s:;:)${S2_CONFIGS:-32768 16;32768 64;0 16;0 64}})

printf "%-22s %-4s %8s %10s %8s %10s\n" client run "put s" "put MiB/s" "get s" "get MiB/s"
run_sys() {
  p=$(timeit sys_put); g=$(timeit sys_get)
  printf "%-22s %-4s %8s %10s %8s %10s  %s\n" "system sftp" $run $p $(mibps $p) $g $(mibps $g) "$(verify $OUT/sys-back.bin $RDIR/sys.bin)"
}
run_s2() {
  for cfg in $CONFIGS; do
    set -- ${=cfg}
    p=$(timeit s2_put $1 $2); g=$(timeit s2_get $1 $2)
    label="s2 chunk=$( [[ $1 == 0 ]] && echo lim || echo 32k ) w=$2"
    printf "%-22s %-4s %8s %10s %8s %10s  %s\n" "$label" $run $p $(mibps $p) $g $(mibps $g) "$(verify $OUT/s2-back.bin $RDIR/s2.bin)"
  done
}
for run in $(seq 1 $RUNS); do
  # Alternate order each round so neither client always runs first.
  if (( run % 2 )); then run_sys; run_s2; else run_s2; run_sys; fi
done

ssh "${SSHOPTS[@]}" "$HOST" "rm -rf $RDIR"
rm -f "$OUT/sys-back.bin" "$OUT/s2-back.bin"
