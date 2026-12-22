#!/bin/bash
# Builds and publishes a release on this Mac, step for step what .github/workflows/release.yml
# does, for when GitHub has no machine to spare (technical-design.md §9.5). For the author: it
# asks for the password of the signing certificate.
#
#   Scripts/dist/release-local.sh <version> [--no-publish]
#
# The tag v<version> must be on GitHub already. It is built from that tag in a worktree of its
# own, so what else is in the working copy does not matter.
# Keys: ~/carTerm-signing (KEYS=<folder> overrides), as made by make-signing-keys.sh.
set -euo pipefail
version=${1:?用法：Scripts/dist/release-local.sh <版本> [--no-publish]}
publish=1; [ "${2:-}" != --no-publish ] || publish=
tag=v$version
repo=${REPO:-LiLinos/carTerm}
keys=${KEYS:-$HOME/carTerm-signing}
root=$(cd "$(dirname "$0")/../.." && pwd)
tree=$root/build/release-$version
out=$root/build/dist/$version
stop() { echo "$1" >&2; exit 1; }
step() { printf '\n==> %s\n' "$1"; }
cd "$root"

for f in carTerm-signing.p12 sparkle-ed25519.key; do [ -r "$keys/$f" ] || stop "没有 $keys/$f"; done
command -v xcodegen > /dev/null || stop "缺少 xcodegen：brew install xcodegen"
commit=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || stop "本地没有标签 ${tag}"
remote=$(git ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}" | tail -1 | cut -f1)
[ "$remote" = "$commit" ] || stop "GitHub 上的 $tag 与本地的不是同一个提交，先推送标签。"
if [ -n "$publish" ]; then
  gh auth status > /dev/null 2>&1 || stop "gh 没有登录：gh auth login"
  if gh release view "$tag" -R "$repo" > /dev/null 2>&1; then stop "$tag 已经发布过了，不覆盖。"; fi
fi

read -rsp "签名证书的密码：" SIGNING_P12_PASSWORD; echo
work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-release.XXXXXX")
keychain=$work/signing.keychain-db
clean() {
  security delete-keychain "$keychain" 2> /dev/null || true
  rm -rf "$work"
  git worktree remove --force "$tree" 2> /dev/null || true
}
trap clean EXIT

step "取出 ${tag}（${commit:0:7}）"
git worktree remove --force "$tree" 2> /dev/null || true
git worktree add --quiet --detach "$tree" "$commit"
# The packages already downloaded here (a clone: takes no space).
if [ -d build/DerivedData/SourcePackages ]; then
  mkdir -p "$tree/build/DerivedData"
  cp -Rc build/DerivedData/SourcePackages "$tree/build/DerivedData/" 2> /dev/null || rm -rf "$tree/build/DerivedData/SourcePackages"
fi
cd "$tree"
. Scripts/dist/release-identity
Scripts/dist/release-notes.sh "$version" "$repo" "$tag" > "$work/notes.md"

step "证书"
SIGNING_P12=$(base64 -i "$keys/carTerm-signing.p12") SIGNING_P12_PASSWORD=$SIGNING_P12_PASSWORD \
  Scripts/dist/import-signing-cert.sh "$keychain" > /dev/null
unset SIGNING_P12_PASSWORD

quiet() { "$@" > "$work/log" 2>&1 || { tail -40 "$work/log" >&2; stop "失败：$*"; }; }
step "单元测试"
quiet make test
grep "Test run with" "$work/log"
step "构建、签名、打包"
quiet make dist VERSION="$version" SIGN_ID="$CERT_SHA1" SIGN_KEYCHAIN="$keychain" \
  FEED_URL="https://github.com/$repo/releases/latest/download/appcast.xml"
app=build/DerivedData/Build/Products/Release/CarTerm.app
Scripts/dist/check-identity.sh "$app"

step "增量更新"
Scripts/dist/previous-archives.sh "$version" "$repo" "$work/previous"
SPARKLE_ED_KEY=$(cat "$keys/sparkle-ed25519.key") \
  Scripts/dist/make-updates.sh "$app" "$version" "$work/previous" "$repo" "$tag" build/dist/updates > /dev/null

rm -rf "$out"; mkdir -p "$out"
cp "build/dist/carTerm-$version.dmg" "build/dist/carTerm-$version.dmg.sha256" build/dist/updates/* "$out/"
cp "$work/notes.md" "$out.notes.md"
step "做好了：$out"
ls -l "$out" | awk 'NR>1 {print $5, $9}'
[ -n "$publish" ] || exit 0

read -rp "发布到 https://github.com/$repo/releases ？输入 y 发布：" answer
[ "$answer" = y ] || stop "没有发布。文件留在 $out"
gh release create "$tag" "$out"/* -R "$repo" --verify-tag --title "carTerm $version" --notes-file "$out.notes.md"
