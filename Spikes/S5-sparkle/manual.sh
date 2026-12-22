#!/bin/bash
# The hands-on part: a quarantined dmg with two apps, as if downloaded from GitHub. Fixed is
# signed with the self-signed certificate, Adhoc ad hoc. Serve out/M/feed on port 8760 meanwhile.
set -euo pipefail
cd "$(dirname "$0")"; out=$PWD/out; w=$out/M; port=8760; rm -rf "$w"; mkdir -p "$w/dmg" "$w/feed"
extra='<key>Interactive</key><true/><key>NSDesktopFolderUsageDescription</key><string>更新实验：看授权在更新后是否保留。</string>'
. ./build.sh
one() { # suffix sign
  feed=$1/ name=$1 id=dev.carterm.UpdateSpike.$1 log=$w/$1.log; mkdir -p "$w/feed/$1"
  for v in 1 2; do build $v "$2" "$w/$1-v$v"; ditto -c -k --keepParent "$w/$1-v$v/UpdateSpike$1.app" "$w/feed/$1/UpdateSpike$1-$v.zip"; done
  "$out/bin/generate_appcast" --ed-key-file "$out/ed.key" --download-url-prefix "http://localhost:$port/$1/" "$w/feed/$1" >/dev/null
  ditto "$w/$1-v1/UpdateSpike$1.app" "$w/dmg/UpdateSpike$1.app"
}
one Fixed self; one Adhoc adhoc
ln -s /Applications "$w/dmg/Applications"
hdiutil create -quiet -volname "carTerm update test" -srcfolder "$w/dmg" -fs HFS+ -format UDRO "$w/plain.dmg"
hdiutil convert -quiet "$w/plain.dmg" -format UDZO -o "$w/UpdateTest.dmg"; rm "$w/plain.dmg"
xattr -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;$(uuidgen)" "$w/UpdateTest.dmg"
