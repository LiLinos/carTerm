#!/bin/bash
# Builds the Mac's part of a release on this Mac, adds the programs for Linux and Windows that
# GitHub has compiled from the same tag, and publishes it all (technical-design.md §9.5). For the author: it
# asks for the password of the signing certificate. No unit tests: those ran before the commit.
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
. Scripts/dist/again.sh

# What GitHub has under this tag: nothing, "draft" or "published".
state() { gh api --paginate "repos/$repo/releases" --jq ".[] | select(.tag_name == \"$tag\") | if .draft then \"draft\" else \"published\" end"; }
offline="连不上 GitHub，试了 10 次。先看看网络，再运行一次。"

for f in carTerm-signing.p12 sparkle-ed25519.key; do [ -r "$keys/$f" ] || stop "没有 $keys/$f"; done
for t in xcodegen cargo zig; do command -v $t > /dev/null || stop "缺少 ${t}：brew install xcodegen rust zig"; done
[ "$(rustup target list --installed --toolchain stable 2> /dev/null | grep -c linux-musl)" = 2 ] || stop "缺少给服务器编译用的部分：brew install rustup && rustup toolchain install stable --profile minimal --target x86_64-unknown-linux-musl --target aarch64-unknown-linux-musl"
commit=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || stop "本地没有标签 ${tag}"
remote=$(again git ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}") || stop "$offline"
remote=$(printf '%s\n' "$remote" | tail -1 | cut -f1)
[ "$remote" = "$commit" ] || stop "GitHub 上的 $tag 与本地的不是同一个提交，先推送标签。"
if [ -n "$publish" ]; then
  # Asks nobody: "gh auth status" calls a lost connection a missing login.
  gh auth token > /dev/null 2>&1 || stop "gh 没有登录：gh auth login"
  there=$(again state) || stop "$offline"
  case $there in *published*) stop "$tag 已经发布过了，不覆盖。" ;; esac
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-release.XXXXXX")
keychain=$work/signing.keychain-db
clean() {
  security delete-keychain "$keychain" 2> /dev/null || true
  rm -rf "$work"
  git -C "$root" worktree remove --force "$tree" 2> /dev/null || true
}
trap clean EXIT

# First, since the app has their checksums in it; and before the password, since it may take
# GitHub a few minutes.
step "Linux 和 Windows 用的程序，由 GitHub 编译"
got=0; Scripts/dist/linux-programs.sh "$repo" "$commit" "$work/programs" || got=$?
case $got in
  0) echo "取来了。" ;;
  3)
    read -rp "在这台 Mac 上编译它们？输入 y 继续：" answer; [ "$answer" = y ] || stop "没有发布。"
    rustup target list --installed --toolchain stable | grep -q windows-gnullvm || stop "缺少给 Windows 编译用的部分：rustup target add --toolchain stable x86_64-pc-windows-gnullvm"
    ;;
  *) exit 1 ;;
esac

# Checked here: a typing mistake should ask again, not end the run.
export SIGNING_P12_PASSWORD
for try in 1 2 3 4; do
  [ $try -lt 4 ] || stop "三次都不对。这是生成 carTerm-signing.p12 时设的密码，不是这台 Mac 或 GitHub 的密码。"
  read -rsp "签名证书的密码（输入时不显示）：" SIGNING_P12_PASSWORD; echo
  if /usr/bin/openssl pkcs12 -in "$keys/carTerm-signing.p12" -passin env:SIGNING_P12_PASSWORD -nokeys > /dev/null 2>&1
  then echo "密码正确，接下来约一分钟，最后会问要不要发布。"; break; fi
  echo "密码不对，再试一次。"
done

step "取出 ${tag}（${commit:0:7}）"
git worktree remove --force "$tree" 2> /dev/null || true
git worktree add --quiet --detach "$tree" "$commit"
# The packages already downloaded here (a clone: takes no space).
if [ -d build/DerivedData/SourcePackages ]; then
  mkdir -p "$tree/build/DerivedData"
  cp -Rc build/DerivedData/SourcePackages "$tree/build/DerivedData/" 2> /dev/null || rm -rf "$tree/build/DerivedData/SourcePackages"
fi
# What the service is built from (§23.8), likewise.
if [ -d build/service ]; then mkdir -p "$tree/build" && cp -Rc build/service "$tree/build/" 2> /dev/null || rm -rf "$tree/build/service"; fi
if [ $got = 0 ]; then mkdir -p "$tree/build/service" && rm -rf "$tree/build/service/"{linux,windows} && cp -R "$work/programs/"* "$tree/build/service/"; fi
cd "$tree"
. Scripts/dist/release-identity
Scripts/dist/release-notes.sh "$version" "$repo" "$tag" > "$work/notes.md"

step "证书"
SIGNING_P12=$(base64 -i "$keys/carTerm-signing.p12") SIGNING_P12_PASSWORD=$SIGNING_P12_PASSWORD \
  Scripts/dist/import-signing-cert.sh "$keychain" > /dev/null
unset SIGNING_P12_PASSWORD

quiet() { "$@" > "$work/log" 2>&1 || { tail -40 "$work/log" >&2; stop "失败：$*"; }; }
step "构建、签名、打包"
quiet make dist VERSION="$version" SIGN_ID="$CERT_SHA1" SIGN_KEYCHAIN="$keychain" \
  FEED_URL="https://github.com/$repo/releases/latest/download/appcast.xml"
app=build/DerivedData/Build/Products/Release/CarTerm.app
Scripts/dist/check-identity.sh "$app"
quiet Service/build.sh windows
# Both compile them where they are of another source.
for s in linux windows; do [ $got != 0 ] || cmp -s "$work/programs/$s/list" build/service/$s/list || stop "GitHub 编译的不是这个版本的程序。"; done

step "增量更新"
ARCHIVES=$root/build/dist "$root/Scripts/dist/previous-archives.sh" "$version" "$repo" "$work/previous"
SPARKLE_ED_KEY=$(cat "$keys/sparkle-ed25519.key") \
  Scripts/dist/make-updates.sh "$app" "$version" "$work/previous" "$repo" "$tag" build/dist/updates > /dev/null

rm -rf "$out"; mkdir -p "$out"
Scripts/dist/server-files.sh "$app" "$repo" "$tag" "$out"
step "Linux 版和 Windows 版"
SPARKLE_ED_KEY=$(cat "$keys/sparkle-ed25519.key") Scripts/dist/linux-package.sh "$version" "$repo" "$tag" "$out"
cp "build/dist/carTerm-$version.dmg" "build/dist/carTerm-$version.dmg.sha256" build/dist/updates/* "$out/"
cp "$work/notes.md" "$out.notes.md"
step "做好了：$out"
ls -l "$out" | awk 'NR>1 {print $5, $9}'
[ -n "$publish" ] || exit 0

read -rp "发布到 https://github.com/$repo/releases ？输入 y 发布：" answer
[ "$answer" = y ] || stop "没有发布。文件留在 $out"
# A draft first, which nobody sees until every file is there: carTerm must never find a version
# whose files are missing. One left by a run that broke off is used again.
failed="没有发布成：还是一份草稿，别人看不见。网络好了再运行一次，会接着用它。"
draft() {
  local there; there=$(state) || return 1
  [ -z "$there" ] || return 0
  gh release create "$tag" -R "$repo" --draft --verify-tag --title "carTerm $version" --notes-file "$out.notes.md"
}
step "上传"
again draft > /dev/null || stop "$failed"
for f in "$out"/*; do
  again gh release upload "$tag" "$f" -R "$repo" --clobber > /dev/null || stop "$failed"
  echo "${f##*/}"
done
again gh release edit "$tag" -R "$repo" --title "carTerm $version" --notes-file "$out.notes.md" --draft=false --latest > /dev/null || stop "$failed"
step "已发布：https://github.com/$repo/releases/tag/$tag"
