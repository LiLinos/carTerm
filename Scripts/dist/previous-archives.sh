#!/bin/bash
# Downloads the update archives of the last releases before a version, to make deltas from
# (technical-design.md §9.9). Usage: previous-archives.sh <version> <repo> <folder> [how many, default 5]
set -euo pipefail
version=$1 repo=$2 dir=$3 count=${4:-5}
mkdir -p "$dir"
# Every release's versions, older than this one, newest first. Releases from before the updater have no archive.
gh api --paginate "repos/$repo/releases" --jq '.[] | select(.draft or .prerelease | not)
    | .tag_name[1:] as $v | select(any(.assets[]; .name == "carTerm-\($v).zip")) | $v' > "$dir/versions"
older=$(printf '%s\n' "$version" | cat "$dir/versions" - | sort -uV | sed "/^$(printf %s "$version" | sed 's/\./\\./g')\$/,\$d" | tail -n "$count")
rm "$dir/versions"
for v in $older; do gh release download "v$v" -R "$repo" -p "carTerm-$v.zip" -D "$dir"; done
echo "archives to make deltas from: ${older:-none}" | tr '\n' ' '; echo
