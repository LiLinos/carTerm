#!/bin/bash
# Leaves in the app what carTerm uses of Sparkle (technical-design.md §9.9): arm64, Chinese and
# English, no XPC services (for sandboxed apps), no headers. Before signing. Usage: trim-sparkle.sh <CarTerm.app>
set -euo pipefail
f=$1/Contents/Frameworks/Sparkle.framework
[ -d "$f/Versions/B" ] || { echo "no Sparkle.framework in $1" >&2; exit 1; }
for d in XPCServices Headers PrivateHeaders Modules; do rm -rf "${f:?}/$d" "$f/Versions/B/$d"; done
find "$f/Versions/B/Resources" -maxdepth 1 -name '*.lproj' ! -name zh_CN.lproj ! -name Base.lproj ! -name en.lproj -exec rm -rf {} +
for b in Sparkle Autoupdate Updater.app/Contents/MacOS/Updater; do
  b=$f/Versions/B/$b
  if [ "$(lipo -archs "$b")" != arm64 ]; then lipo -thin arm64 "$b" -output "$b.thin"; chmod 755 "$b.thin"; mv "$b.thin" "$b"; fi
done
