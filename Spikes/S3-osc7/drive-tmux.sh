#!/bin/zsh
# S3: drive a tmux session that the S1 app is attached to, and print timestamped step
# markers to correlate with ~/Library/Logs/carTerm/S1-events.log (PWD lines).
# Usage: drive-tmux.sh <tmux-binary> <socket>
set -u
zmodload zsh/datetime
ts() { local t=$EPOCHREALTIME s; TZ=UTC strftime -s s %H:%M:%S ${t%.*}; print -n "$s.${${t#*.}[1,3]}"; }
TMUX_BIN=$1; SOCK=$2; SSH_HOST=${SSH_HOST:-debian_NAS}
CM="$HOME/.carterm/cm/%C"
r() { ssh -o ControlMaster=no -o ControlPath="$CM" -o BatchMode=yes "$SSH_HOST" "$TMUX_BIN -L $SOCK $*"; }
step() { print -r -- "[$(ts)] STEP $1"; shift; r "$@"; sleep ${PAUSE:-1.2}; }

print "== $(r -V)  client features: $(r list-clients -F '#{client_termfeatures}')"
print "== set-titles: $(r show -gv set-titles)  messages: $(r show-messages | grep -iE 'error|unknown|invalid' | head -3)"
step "cd plain (pane 1)"           send-keys -t s3 "'cd /tmp/carterm-s3/plain'" Enter
step "cd 中文 目录 (pane 1)"        send-keys -t s3 "'cd \"/tmp/carterm-s3/中文 目录\"'" Enter
step "split -h, new pane cd a%b"   split-window -h -t s3
step "  (pane 2) cd a%b"           send-keys -t s3 "'cd /tmp/carterm-s3/a%b'" Enter
step "select-pane -L (pane 1)"     select-pane -L -t s3
step "select-pane -R (pane 2)"     select-pane -R -t s3
step "new-window (cwd ~)"          new-window -t s3
step "  (window 2) cd sp ace"      send-keys -t s3 "'cd \"/tmp/carterm-s3/sp ace\"'" Enter
step "previous-window"             previous-window -t s3
step "next-window"                 next-window -t s3
step "set-titles off"              set -g set-titles off
step "  cd plain with titles off"  send-keys -t s3 "'cd /tmp/carterm-s3/plain'" Enter
step "  previous-window (off)"     previous-window -t s3
step "set-titles on"               set -g set-titles on
step "  cd ~ with titles on"       send-keys -t s3 "'cd'" Enter
