#!/bin/bash
# One update from v1 to v2. Usage: case.sh <name> <port> <sign1> <sign2> <delta|full|baddelta|forged|newkey|newkeyfirst>
# sign: adhoc | self. Installs /Applications/UpdateSpike<name>.app and removes it at the end.
set -uo pipefail
cd "$(dirname "$0")"; out=$PWD/out; name=$1 port=$2 s1=$3 s2=$4 mode=$5
id=dev.carterm.UpdateSpike.$name; w=$out/$name; app=/Applications/UpdateSpike$name.app; log=$w/log.txt
extra="<key>LSUIElement</key><true/>"
rm -rf "$w"; mkdir -p "$w/feed"
. ./build.sh
# newkey: the EdDSA key was lost; v2 has a new one and the same certificate.
edkey=ed.key; [ "$mode" = newkeyfirst ] && verifyfirst=1
build 1 "$s1" "$w/v1"
case $mode in newkey*) edkey=ed2.key edpub=ed2.pub ;; esac
build 2 "$s2" "$w/v2"
for v in 1 2; do ditto -c -k --keepParent "$w/v$v/UpdateSpike$name.app" "$w/feed/UpdateSpike$name-$v.zip"; done
deltas=5; case $mode in full|forged) deltas=0 ;; esac
"$out/bin/generate_appcast" --ed-key-file "$out/$edkey" --maximum-deltas $deltas --download-url-prefix "http://localhost:$port/" "$w/feed" > "$w/appcast.log" 2>&1 || { echo "$name: generate_appcast failed"; tail -3 "$w/appcast.log"; }
[ "$mode" = baddelta ] && for f in "$w"/feed/*.delta; do printf 'X' | dd of="$f" bs=1 seek=900 conv=notrunc 2>/dev/null; done
if [ "$mode" = forged ]; then # an intact, validly code-signed archive that our key did not sign; the feed gives its real length
  old=$(stat -f %z "$w/feed/UpdateSpike$name-2.zip"); f=$w/forged/UpdateSpike$name.app; ditto "$w/v2/UpdateSpike$name.app" "$f"
  echo forged > "$f/Contents/Resources/forged.txt"; codesign --force --deep --sign - "$f" 2>/dev/null
  rm "$w/feed/UpdateSpike$name-2.zip"; ditto -c -k --keepParent "$f" "$w/feed/UpdateSpike$name-2.zip"
  sed -i '' "s/length=\"$old\"/length=\"$(stat -f %z "$w/feed/UpdateSpike$name-2.zip")\"/" "$w/feed/appcast.xml"
fi
[ -e "$app" ] && { echo "$app exists"; exit 1; }
ditto "$w/v1/UpdateSpike$name.app" "$app"
./serve.py "$w/feed" "$port" > /dev/null 2> "$w/http.log" & srv=$!
sleep 1; open -g "$app"
for _ in $(seq 45); do sleep 1; grep -q "quit" "$log" 2>/dev/null && break; done
ver() { defaults read "$app/Contents/Info" CFBundleVersion 2>/dev/null; }
for _ in $(seq 10); do [ "$(ver)" = 2 ] && break; sleep 1; done
echo "installed $(ver), signature $(codesign --verify --deep --strict "$app" 2>&1 && echo ok)" >> "$log"
[ "$(ver)" = 2 ] && { diff -r "$app" "$w/v2/UpdateSpike$name.app" >/dev/null 2>&1 && echo "identical to v2" >> "$log"; open -g "$app"; sleep 5; }
kill $srv; wait $srv 2>/dev/null; pkill -f "$app/Contents/MacOS/UpdateSpike"
echo "=== $name $s1->$s2 $mode"; cat "$log"; grep -o '"GET [^"]*" [0-9]*' "$w/http.log" | sort | uniq -c
ls -l "$w/feed" | awk 'NR>1{print $5,$9}' | grep -E "zip|delta"
codesign -d -r- "$w/v1/UpdateSpike$name.app" 2>&1 | tail -1; codesign -d -r- "$w/v2/UpdateSpike$name.app" 2>&1 | tail -1
rm -rf "$app"; defaults delete "$id" 2>/dev/null; rm -rf "$HOME/Library/Caches/$id" "$HOME/Library/HTTPStorages/$id"
exit 0
