#!/bin/bash
# Gets the update archives of the last releases before a version, to make deltas from
# (technical-design.md §9.9). Usage: previous-archives.sh <version> <repo> <folder> [how many, default 5]
# ARCHIVES=<folder>: where <version>/carTerm-<version>.zip may be already. One that is the
# published one, byte for byte, is not downloaded again.
set -euo pipefail
. "$(dirname "$0")/again.sh"
version=$1 repo=$2 dir=$3 count=${4:-5}
mkdir -p "$dir"
# Every release's version and its archive's checksum. Releases from before the updater have no archive.
published=$(again gh api --paginate "repos/$repo/releases" --jq '.[] | select(.draft or .prerelease | not)
    | .tag_name[1:] as $v | .assets[] | select(.name == "carTerm-\($v).zip") | "\($v) \(.digest)"')
# Those older than this one, the newest last.
older=$({ printf '%s\n' "$published" | cut -d' ' -f1; echo "$version"; } | sort -uV | sed "/^$(printf %s "$version" | sed 's/\./\\./g')\$/,\$d" | tail -n "$count")
for v in $older; do
  have=${ARCHIVES:-/nowhere}/$v/carTerm-$v.zip
  if [ -r "$have" ] && printf '%s\n' "$published" | grep -qxF "$v sha256:$(shasum -a 256 "$have" | cut -d' ' -f1)"; then
    cp "$have" "$dir/"
  else
    again gh release download "v$v" -R "$repo" -p "carTerm-$v.zip" -D "$dir" --clobber
  fi
done
echo "archives to make deltas from: ${older:-none}" | tr '\n' ' '; echo
