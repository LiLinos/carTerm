#!/bin/bash
# The programs for servers as files of a release (technical-design.md §23.7): copies those that
# the app's list names to <out>, after checking that they are what the list says, that the list
# leads to this release, and that the app does not bring them along.
# Usage: server-files.sh <CarTerm.app> <repo> <tag> <out>
set -euo pipefail
app=$1 repo=$2 tag=$3 out=$4
from=$(cd "$(dirname "$0")/../.." && pwd)/build/service/linux
list=$app/Contents/Resources/servers/list
stop() { echo "programs for servers: $1" >&2; exit 1; }
[ -f "$list" ] || stop "the app has no list of them"
[ "$(ls "$(dirname "$list")")" = list ] || stop "they are in the app"
grep -qx "from https://github.com/$repo/releases/download/$tag/" "$list" || stop "the list leads elsewhere: $(grep '^from' "$list")"
mkdir -p "$out"
n=0
while read -r kind name size sum program; do
  case $kind in build | from) continue ;; esac
  f=$from/$name
  [ "$(stat -f %z "$f")" = "$size" ] && [ "$(shasum -a 256 < "$f" | cut -c1-64)" = "$sum" ] || stop "$name is not the one of the list"
  [ "$(gzip -dc "$f" | shasum -a 256 | cut -c1-64)" = "$program" ] || stop "$name does not hold the program of the list"
  cp "$f" "$out/"
  n=$((n + 1))
done < "$list"
[ $n = 2 ] || stop "$n instead of 2"
