#!/bin/sh
# Release notes for GitHub: the version's section of CHANGELOG.md, then the install text
# (technical-design.md §9.6). Fails if CHANGELOG.md has no section for the version.
# Usage: Scripts/dist/release-notes.sh VERSION REPO TAG
set -eu
version=$1 repo=$2 tag=$3
root=$(cd "$(dirname "$0")/../.." && pwd)
changes=$(LC_ALL=C awk -v v="$version" '
  /^## / {
    if (p) exit
    h = substr($0, 4)
    if (index(h, v) == 1) {
      rest = substr(h, length(v) + 1, 1)
      if (rest == "" || rest !~ /[0-9.]/) { p = 1; next }
    }
  }
  p { print }
' "$root/CHANGELOG.md" | sed -e '/./,$!d' \
  -e "s#](\\([A-Za-z0-9_./-]*\\.md\\)#](https://github.com/$repo/blob/$tag/\\1#g")
if [ -z "$(printf '%s' "$changes" | tr -d '[:space:]')" ]; then
  echo "CHANGELOG.md has no section for $version" >&2
  exit 1
fi
printf '## 更新内容\n\n%s\n\n' "$changes"
sed -e "s/{{VERSION}}/$version/g" -e "s|{{REPO}}|$repo|g" -e "s|{{TAG}}|$tag|g" "$root/Scripts/dist/release-notes.md"
