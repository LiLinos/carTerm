#!/bin/sh
# x.sh where <tab id>: on the machine the tab is connected to, where its program hangs.
# Finds the tab's processes by the mark that carTerm puts in their environment (as `probe` does).
[ "$1" = where ] || exit 2
m="LC_CARTERM_SESSION=$2"
pids=$(grep -lsF -- "$m" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3)
[ -n "$pids" ] || { echo none; exit 3; }
for p in $pids; do
  case "$(cat /proc/$p/comm 2>/dev/null)" in
    tmux*client*)
      t=$(readlink /proc/$p/fd/0)
      d=$({ tr '\000' '\n' <"/proc/$p/environ"; } 2>/dev/null | sed -n 's/^TMUX_TMPDIR=//p'); d=${d:-/tmp}
      for s in "$d"/tmux-$(id -u)/*; do
        n=$(tmux -S "$s" list-clients -F '#{client_tty} #{session_name}' 2>/dev/null | awk -v t="$t" '$1 == t { print $2 }')
        [ -n "$n" ] && { echo "tmux $s $n"; exit 0; }
      done ;;
  esac
done
for p in $pids; do
  case "$(readlink /proc/$p/fd/0)" in /dev/pts/*) ;; *) continue ;; esac
  fg=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f6)
  [ -n "$fg" ] && [ "$fg" -gt 0 ] 2>/dev/null && d=$(readlink "/proc/$fg/cwd") && { echo "dir $d"; exit 0; }
done
echo none; exit 4
