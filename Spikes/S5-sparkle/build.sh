# Sourced by case.sh and manual.sh.
build() { # version sign dest; also uses $name $id $port $log $out and $extra (more Info.plist keys)
  local a=$3/UpdateSpike$name.app c=$3/UpdateSpike$name.app/Contents
  mkdir -p "$c/MacOS" "$c/Frameworks" "$c/Resources"
  cp "$out/UpdateSpike" "$c/MacOS/"; ditto "$out/Sparkle.framework" "$c/Frameworks/Sparkle.framework"
  # Something for the delta to leave alone, and something it has to change.
  head -c 3000000 /dev/zero | /usr/bin/openssl enc -aes-128-ctr -K 00 -iv 00 2>/dev/null > "$c/Resources/same.bin"; echo "version $1" > "$c/Resources/changed.txt"
  cat > "$c/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>UpdateSpike</string><key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>UpdateSpike$name</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$1</string><key>CFBundleShortVersionString</key><string>$1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>$extra
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>SUFeedURL</key><string>http://localhost:$port/${feed:-}appcast.xml</string><key>SUPublicEDKey</key><string>$(cat "$out/${edpub:-ed.pub}")</string>${verifyfirst:+<key>SUVerifyUpdateBeforeExtraction</key><true/>}
<key>SUEnableAutomaticChecks</key><true/><key>SUAutomaticallyUpdate</key><true/><key>SpikeLog</key><string>$log</string>
</dict></plist>
P
  if [ "$2" = self ]; then codesign --force --deep --keychain "$out/spike.keychain-db" --sign "$(cat "$out/cert.sha1")" "$a"
  else codesign --force --deep --sign - "$a"; fi 2>&1 | grep -v "replacing existing" || true
  codesign --verify --deep --strict "$a" || echo "bad signature v$1"
}
