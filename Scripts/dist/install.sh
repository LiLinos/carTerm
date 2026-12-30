#!/bin/sh
# carTerm for Linux (technical-design.md §23.12):
#   curl -fsSL https://github.com/LiLinos/carTerm/releases/latest/download/install.sh | sh
# Into ~/.carterm, with a link in ~/.local/bin; no administrator rights are needed or used.
# `carterm remove` takes it away.
set -eu
version='@VERSION@' from="${CARTERM_FROM:-@FROM@}"
x86_64='@x86_64@' aarch64='@aarch64@'

case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in zh*) zh=1 ;; *) zh= ;; esac
say() { if [ -n "$zh" ]; then printf '%s\n' "$1"; else printf '%s\n' "$2"; fi; }
stop() { say "$1" "$2" >&2; exit 1; }
has() { command -v "$1" > /dev/null 2>&1; }

# As a function: a download that breaks off runs nothing.
main() {
  [ "$(uname -s)" = Linux ] || stop "这是给 Linux 的。Mac 上请从 https://github.com/LiLinos/carTerm/releases 下载 dmg。" "This is for Linux. For a Mac, get the dmg from https://github.com/LiLinos/carTerm/releases."
  case $(uname -m) in
    x86_64 | amd64) kind=x86_64 sum=$x86_64 ;;
    aarch64 | arm64) kind=aarch64 sum=$aarch64 ;;
    *) stop "这台机器的处理器是 $(uname -m)，目前只有 x86-64 和 ARM64 的。" "This machine has a $(uname -m) processor; there are only builds for x86-64 and ARM64." ;;
  esac
  for t in tar gzip sha256sum; do has $t || stop "缺少 $t，先装上它。" "$t is missing."; done
  has curl || has wget || stop "缺少 curl 或者 wget，先装一个。" "curl or wget is needed."
  mkdir -p "$HOME/.carterm" && chmod 700 "$HOME/.carterm" || stop "写不了 ~/.carterm。" "~/.carterm cannot be written."
  # Not in /tmp: programs may not be allowed to run there.
  dir=$(mktemp -d "$HOME/.carterm/install.XXXXXX")
  trap 'rm -rf "$dir"' EXIT
  trap 'exit 1' HUP INT TERM
  say "正在下载 carTerm $version…" "Downloading carTerm $version…"
  file=carterm-linux-$kind.tar.gz
  if has curl; then
    if [ -t 2 ]; then curl -fL --retry 2 --progress-bar -o "$dir/pack" "$from/$file"; else curl -fsSL --retry 2 -o "$dir/pack" "$from/$file"; fi
  else wget -nv -O "$dir/pack" "$from/$file"; fi || stop "下载不了 $from/$file" "$from/$file cannot be downloaded"
  [ "$(sha256sum < "$dir/pack" | cut -c1-64)" = "$sum" ] || stop "下载的内容不对，什么都没有装。" "What came is not what was expected; nothing was installed."
  mkdir "$dir/out" && tar -xzf "$dir/pack" -C "$dir/out"
  "$dir/out/bin/carterm-service" --build > /dev/null 2>&1 || stop "程序在这台机器上运行不了。家目录可能不许运行程序（noexec）。" "The program does not run here: perhaps no programs may run in the home folder (noexec)."
  has ssh || say "没有 ssh：装上 openssh-client 才能连别的机器。" "There is no ssh: other machines can be reached once openssh-client is installed."
  # The rest is the program's own.
  "$dir/out/bin/carterm" install < /dev/null
}
main
