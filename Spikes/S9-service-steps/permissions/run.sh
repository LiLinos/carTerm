#!/bin/bash
# Builds the little app, runs every case, prints who was held responsible. Touches nothing of carTerm.
set -e; cd "$(dirname "$0")"; W=${1:?a folder for the work}; rm -rf "$W"; mkdir -p "$W/notes"; A="$W/S9Probe.app"; LS=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
make_app() { rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Helpers"; clang -O1 -framework CoreFoundation -o "$A/Contents/MacOS/S9Probe" probe.c; cp "$A/Contents/MacOS/S9Probe" "$A/Contents/Helpers/service"
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.carterm.s9probe</string><key>CFBundleExecutable</key><string>S9Probe</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>%s</string><key>LSBackgroundOnly</key><true/></dict></plist>' "$1" > "$A/Contents/Info.plist"
  codesign -s - -i dev.carterm.s9probe.service "$A/Contents/Helpers/service" 2>/dev/null; codesign -s - "$A" 2>/dev/null; }
tell() { echo "$*" > "$W/do.new"; mv "$W/do.new" "$W/notes/do"; for i in $(seq 100); do [ -e "$W/notes/do" ] || break; sleep .1; done; sleep .6; }
start() { open -g -n "$A" --args "$W/notes" $1; sleep 2; }
app() { sed -n 's/^app pid //p' "$W/notes/out" | tail -1; }
make_app 1; T0=$(date '+%Y-%m-%d %H:%M:%S'); start with-service
tell run "service, app running"
kill -9 "$(app)"; sleep 1; tell run "service, app killed"
tell exec; sleep .5; tell run "service after exec, app gone"
make_app 2; start; tell run "service, a new app at its place"
kill -9 "$(app)"; sleep .5; mv "$A" "$W/moved.app"; tell run "service, the app moved away" || true
tell end; cat "$W/notes/out"; sleep 1
/usr/bin/log show --start "$T0" --info --debug --style compact --predicate 'process == "tccd" AND eventMessage CONTAINS "s9probe"' 2>/dev/null > "$W/tccd.txt" || true
grep -oE "responsible=\{[^}]*\}" "$W/tccd.txt" | sed -E 's/(auid|euid|pid)=[0-9]+,? ?//g' | sort | uniq -c
$LS -u "$A" 2>/dev/null || true; $LS -u "$W/moved.app" 2>/dev/null || true
