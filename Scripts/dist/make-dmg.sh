#!/bin/bash
# Packs a built CarTerm.app into a compressed dmg with an /Applications link
# (technical-design.md §9.3). Usage: make-dmg.sh <CarTerm.app> <version> <out-dir>
set -euo pipefail

app=$1 version=$2 out=$3
[ -d "$app" ] || { echo "no app at $app" >&2; exit 1; }
[ -n "$version" ] || { echo "version missing" >&2; exit 1; }

name="carTerm-$version"
dmg="$out/$name.dmg"
stage=$(mktemp -d "${TMPDIR:-/tmp}/carterm-dmg.XXXXXX")
trap 'rm -rf "$stage"' EXIT

mkdir -p "$out"
rm -f "$dmg" "$dmg.sha256"
# ditto keeps the code signature, symlinks and extended attributes intact.
ditto "$app" "$stage/CarTerm.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "carTerm $version" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"
(cd "$out" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
echo "$dmg"
