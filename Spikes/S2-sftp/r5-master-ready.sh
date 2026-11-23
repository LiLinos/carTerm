#!/bin/zsh
# R5: how long until a freshly started terminal-style ssh becomes a usable master, and
# what an SFTP attempt does before that. Closes any existing master for the host first.
set -u
zmodload zsh/datetime
HOST=${1:-debian_NAS}
CM="$HOME/.carterm/cm/%C"
BIN=${0:A:h}/.build/release/s2sftp
ms() { printf "%4.0f ms" $(( (EPOCHREALTIME - T0) * 1000 )) }

ssh -o ControlPath="$CM" -O exit "$HOST" 2>/dev/null; sleep 0.5
T0=$EPOCHREALTIME
# Same flags the terminal uses (§5.1), with a short remote command.
ssh -o ControlMaster=auto -o ControlPath="$CM" -o ControlPersist=600 \
    -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -tt -- "$HOST" 'sleep 20' </dev/null >/dev/null 2>&1 &
TERM_PID=$!

echo "$(ms)  terminal ssh started (pid $TERM_PID)"
out=$("$BIN" --host "$HOST" --cm "$CM" info 2>&1 | head -2 | tr '\n' ' ')
echo "$(ms)  early SFTP attempt: $out"

n=0
until ssh -o ControlPath="$CM" -O check "$HOST" 2>/dev/null; do
  n=$((n+1)); sleep 0.3
  (( n > 400 )) && { echo "timeout"; exit 1; }
done
echo "$(ms)  -O check succeeded after $n polls"
out=$("$BIN" --host "$HOST" --cm "$CM" info 2>&1 | head -1)
echo "$(ms)  SFTP after ready: $out"
kill $TERM_PID 2>/dev/null; wait $TERM_PID 2>/dev/null
ssh -o ControlPath="$CM" -O check "$HOST" 2>&1 | sed "s/^/$(ms)  after terminal ssh exits: /"
