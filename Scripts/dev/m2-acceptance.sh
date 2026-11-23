#!/bin/zsh
# M2 acceptance (technical-design.md §11): 1 GiB file and a 5000-file directory, both
# directions, through the app's transfer path; echo latency on the same master meanwhile.
# Writes only under /tmp/carterm-m2 on the server and removes it at the end.
set -euo pipefail
HOST=${1:-debian_NAS}
ROOT=${0:A:h:h:h}
TOOL="$ROOT/Packages/CarTermKit/.build/release/carterm-transfer"
WORK=${WORK:-$(mktemp -d)}
CM="$HOME/.carterm/cm/%C"
R=/tmp/carterm-m2
SSHM=(ssh -o ControlMaster=no -o "ControlPath=$CM" -o BatchMode=yes "$HOST")

ssh -o ControlPath="$CM" -O check "$HOST" 2>/dev/null || ssh -o ControlMaster=auto -o ControlPath="$CM" -o ControlPersist=600 -fN "$HOST"
$SSHM "rm -rf $R && mkdir -p $R/up $R/src"

echo "== preparing local data in $WORK"
mkdir -p "$WORK/down"
[[ -f $WORK/big.bin ]] || dd if=/dev/urandom of="$WORK/big.bin" bs=1m count=1024 status=none
if [[ ! -d $WORK/small ]]; then
  python3 - "$WORK/small" <<'PY'
import os, random, sys
root = sys.argv[1]; random.seed(7)
for i in range(5000):
    d = os.path.join(root, f"d{i % 50:02d}", f"s{i % 7}")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, f"f{i:04d}.txt"), "wb") as f:
        f.write(os.urandom(random.randint(200, 8000)))
PY
fi
python3 ${0:A:h}/echo-latency.py "$HOST" 8 idle

echo "== 1 GiB upload (with latency probe)"
python3 ${0:A:h}/echo-latency.py "$HOST" 20 "during-put" &
"$TOOL" --host "$HOST" put "$WORK/big.bin" $R/up
wait
echo "== 1 GiB download (with latency probe)"
python3 ${0:A:h}/echo-latency.py "$HOST" 10 "during-get" &
"$TOOL" --host "$HOST" get $R/up/big.bin "$WORK/down"
wait
echo "== 5000 files upload"
"$TOOL" --host "$HOST" put "$WORK/small" $R/up
echo "== 5000 files download"
"$TOOL" --host "$HOST" get $R/up/small "$WORK/down"

echo "== verify"
L1=$(shasum -a 256 "$WORK/big.bin" | cut -d' ' -f1)
R1=$($SSHM "sha256sum $R/up/big.bin" | cut -d' ' -f1)
D1=$(shasum -a 256 "$WORK/down/big.bin" | cut -d' ' -f1)
[[ $L1 == $R1 && $L1 == $D1 ]] && echo "big.bin: sha256 match (local, remote, downloaded)" || echo "big.bin: MISMATCH"
L2=$(cd "$WORK/small" && find . -type f | sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
R2=$($SSHM "cd $R/up/small && find . -type f | sort | xargs sha256sum | sha256sum" | cut -d' ' -f1)
D2=$(cd "$WORK/down/small" && find . -type f | sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
N=$(find "$WORK/down/small" -type f | wc -l | tr -d ' ')
[[ $L2 == $R2 && $L2 == $D2 ]] && echo "small/: $N files, tree digest match (local, remote, downloaded)" || echo "small/: MISMATCH ($N files)"

$SSHM "rm -rf $R"
rm -rf "$WORK/down"
echo "server cleaned ($R removed); local test data kept in $WORK"
