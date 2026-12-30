#!/bin/bash
# Fetches the programs for Linux that GitHub has compiled from a commit (.github/workflows/linux.yml),
# waiting for it where it is still at work, and checks them against their list.
# Usage: linux-programs.sh <repo> <commit> <new folder>
# Ends with 3 where GitHub has not made them: no run of that commit, or it failed.
set -euo pipefail
. "$(dirname "$0")/again.sh"
repo=$1 commit=$2 out=$3 told='' none=0
stop() { echo "$1" >&2; exit "${2:-1}"; }
while :; do
  runs=$(again gh api "repos/$repo/actions/workflows/linux.yml/runs?head_sha=$commit" \
    --jq '.workflow_runs[] | "\(.status) \(.conclusion) \(.id) \(.html_url)"') || stop "连不上 GitHub，试了 10 次。先看看网络，再运行一次。"
  run=$(awk '$2 == "success" {print $3; exit}' <<< "$runs")
  [ -z "$run" ] || break
  if [ -z "$runs" ]; then
    # Just pushed: it takes GitHub a moment to begin.
    none=$((none + 1)); [ $none -lt 6 ] || stop "GitHub 没有编译过这个提交。" 3
  elif ! grep -qv '^completed ' <<< "$runs"; then
    stop "GitHub 上没有编译成：$(head -1 <<< "$runs" | cut -d' ' -f4)" 3
  fi
  [ -n "$told" ] || { echo "等 GitHub 编译，一次大约 7 分钟…"; told=1; }
  sleep 10
done
again gh run download "$run" -R "$repo" -n linux -D "$out" || stop "下载不下来，再运行一次。"
n=0
while read -r kind name size sum _; do
  [ "$kind" != build ] || continue
  [ "$(wc -c < "$out/$name" | tr -d ' ')" = "$size" ] && [ "$(shasum -a 256 < "$out/$name" | cut -c1-64)" = "$sum" ] || stop "下载的 $name 不完整，再运行一次。"
  n=$((n + 1))
done < "$out/list"
[ $n = 2 ] || stop "少了程序：$(tr '\n' ' ' < "$out/list")"
