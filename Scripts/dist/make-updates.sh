#!/bin/bash
# What Sparkle downloads (technical-design.md §9.9): the app as a zip, deltas from the archives
# in <previous> and appcast.xml, signed with SPARKLE_ED_KEY (environment).
# Usage: make-updates.sh <CarTerm.app> <version> <previous> <repo> <tag> <out>
set -euo pipefail
app=$1 version=$2 previous=$3 repo=$4 tag=$5 out=$6
here=$(cd "$(dirname "$0")" && pwd)
bin=${SPARKLE_BIN:-$here/../../build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin}
[ -n "${SPARKLE_ED_KEY:-}" ] || { echo "SPARKLE_ED_KEY missing: see Scripts/dist/make-signing-keys.sh" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-updates.XXXXXX")
trap 'rm -rf "$work"' EXIT
rm -rf "$out"; mkdir -p "$out"

# A zip, not the dmg: Sparkle opens those with hdiutil (§9.3).
name=carTerm-$version
find "$previous" -name 'carTerm-*.zip' -exec cp {} "$work" \;
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$name.zip"
"$here/release-notes.sh" "$version" "$repo" "$tag" | sed '/^## 安装/,$d' > "$work/$name.md"
printf %s "$SPARKLE_ED_KEY" | "$bin/generate_appcast" --ed-key-file - --embed-release-notes \
  --maximum-versions 1 --maximum-deltas 5 --link "https://github.com/$repo/releases" \
  --download-url-prefix "https://github.com/$repo/releases/download/$tag/" "$work"

# The feed must offer exactly this version, with files that are there, signed by the key the
# app knows (its public half: this also catches a wrong SPARKLE_ED_KEY).
/usr/bin/python3 -I - "$work/appcast.xml" "$version" "$tag" "$work" > "$work/signatures" <<'P'
import os, sys
import xml.etree.ElementTree as ET
feed, version, tag, folder = sys.argv[1:]
S = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ET.parse(feed).getroot().findall("channel/item")
if [i.findtext(S + "version") for i in items] != [version]:
    sys.exit("the feed should offer %s only" % version)
for e in items[0].iter("enclosure"):
    path = os.path.join(folder, e.get("url").rsplit("/", 1)[1])
    if "/download/%s/" % tag not in e.get("url") or os.path.getsize(path) != int(e.get("length")):
        sys.exit("wrong address or length: " + e.get("url"))
    print(e.get(S + "edSignature"), path, sep="\t")
P
cat > "$work/verify.swift" <<'S'
import CryptoKit
import Foundation
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: CommandLine.arguments[1])!)
let lines = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8).split(separator: "\n")
guard !lines.isEmpty else { fatalError("nothing to verify") }
for line in lines {
    let f = line.split(separator: "\t").map(String.init)
    let file = try Data(contentsOf: URL(fileURLWithPath: f[1]))
    guard let s = Data(base64Encoded: f[0]), key.isValidSignature(s, for: file) else {
        FileHandle.standardError.write(Data("not signed by ED_PUBLIC_KEY of release-identity: \(f[1])\n".utf8)); exit(1)
    }
}
S
. "$here/release-identity"
xcrun swift "$work/verify.swift" "$ED_PUBLIC_KEY" "$work/signatures"
cut -f2 "$work/signatures" | while read -r f; do cp "$f" "$out/"; done
cp "$work/appcast.xml" "$out/"
ls -l "$out" | awk 'NR>1 {print $5, $9}'
