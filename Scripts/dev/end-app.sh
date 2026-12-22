#!/bin/bash
# Scripts/dev/end-app.sh <CarTerm.app>
# Ends the carTerm that runs from there, if one does, and waits until it has gone; says
# "running" when there was one. What runs in its tabs goes on, and is in them again when it is
# opened (technical-design.md §20). The MCP servers agents run (`CarTerm --mcp`) are left alone.
set -u
exe=$1/Contents/MacOS/CarTerm
pids=$(ps -axo pid=,args= | awk -v e="$exe" '{ p = $1; sub(/^ *[0-9]+ +/, "") } index($0, e) == 1 && $0 !~ / --mcp( |$)/ { print p }')
[ -n "$pids" ] || exit 0
# Run inside a carTerm that has no keeper (0.8.0 and earlier), this would end its own terminal
# half way.
p=$$
while [ "${p:-1}" -gt 1 ]; do
  for a in $pids; do
    if [ "$p" = "$a" ] && ! pgrep -P "$a" -x carterm-keeper >/dev/null; then
      echo "正在运行的这个 carTerm 退出时会结束标签里的程序，包括这条命令。请在别的终端里运行。" >&2
      exit 1
    fi
  done
  p=$(ps -o ppid= -p "$p" | tr -d ' ')
done
kill $pids 2>/dev/null
# It hands its tabs over first, and goes after 5 s whatever happens.
for _ in $(seq 80); do
  alive=; for a in $pids; do kill -0 "$a" 2>/dev/null && alive=1; done
  [ -n "$alive" ] || { echo running; exit 0; }
  sleep 0.1
done
echo "carTerm 没有退出，什么都没有改动。" >&2
exit 1
