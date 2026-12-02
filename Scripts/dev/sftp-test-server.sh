#!/bin/sh
# Scripts/dev/sftp-test-server.sh up <dir> | scenario <name> | down
# A throwaway SSH server for technical-design.md §6.5 in a local alpine:3.20 container
# (OrbStack or Docker), listening on 127.0.0.1:2299 only. `up` writes a test key and an ssh
# config (<dir>/ssh_config, for `ssh -F`) with two hosts: sftptest-root and sftptest-demo
# (a user with fish as login shell and sudo behind the password "demo-pw"). Nothing of
# ~/.ssh is read or written. Scenarios:
#   subsystem     sshd with its SFTP subsystem (the usual server)
#   direct        sftp-server installed, no Subsystem line in sshd_config
#   missing       no sftp-server; sshd_config points at the missing program
#   dropbear      dropbear instead of sshd, no sftp-server
#   maxsessions   sshd with SFTP, but one session per connection (MaxSessions 1)
set -e
NAME=carterm-sftptest
case "$1" in
up)
  D=$2; mkdir -p "$D"
  [ -f "$D/key" ] || ssh-keygen -q -t ed25519 -N '' -C carterm-sftptest -f "$D/key"
  cat > "$D/ssh_config" <<CFG
Host sftptest-root
  User root
Host sftptest-demo
  User demo
Host sftptest-*
  HostName 127.0.0.1
  Port 2299
  IdentityFile $D/key
  IdentitiesOnly yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
CFG
  docker rm -f $NAME >/dev/null 2>&1 || true
  docker run -d --init --name $NAME -p 127.0.0.1:2299:22 alpine:3.20 sleep infinity >/dev/null
  docker exec -i $NAME sh -s "$(cat "$D/key.pub")" <<'SETUP'
set -e
apk add -q openssh-server openssh-sftp-server sudo fish dropbear >/dev/null
ssh-keygen -A >/dev/null; sed -i "s/^AllowTcpForwarding no/AllowTcpForwarding yes/" /etc/ssh/sshd_config  # a jump host forwards
echo "AcceptEnv LANG LC_*" >> /etc/ssh/sshd_config  # carTerm marks its sessions with LC_CARTERM_SESSION
mkdir -p /root/.ssh /etc/dropbear; echo "$1" > /root/.ssh/authorized_keys; chmod 700 /root/.ssh; chmod 600 /root/.ssh/authorized_keys
adduser -D -s /usr/bin/fish demo; echo 'demo:demo-pw' | chpasswd >/dev/null 2>&1
addgroup demo wheel; echo '%wheel ALL=(ALL) ALL' > /etc/sudoers.d/wheel; chmod 440 /etc/sudoers.d/wheel
mkdir -p /home/demo/.ssh; echo "$1" > /home/demo/.ssh/authorized_keys; chown -R demo:demo /home/demo/.ssh; chmod 700 /home/demo/.ssh; chmod 600 /home/demo/.ssh/authorized_keys
echo "a file in demo's home" > /home/demo/readme.txt; chown demo:demo /home/demo/readme.txt
echo "a file in root's home" > /root/readme.txt
SETUP
  echo "up: $NAME on 127.0.0.1:2299, config $D/ssh_config"
  ;;
scenario)
  docker exec -i $NAME sh -s "$2" <<'SCEN'
set -e
pkill sshd 2>/dev/null || true; pkill dropbear 2>/dev/null || true; sleep 0.3
conf=/etc/ssh/sshd_config; sed -i '/^Subsystem/d; /^MaxSessions/d' $conf
case "$1" in
subsystem) apk add -q openssh-sftp-server >/dev/null; echo 'Subsystem sftp /usr/lib/ssh/sftp-server' >> $conf; /usr/sbin/sshd ;;
direct) apk add -q openssh-sftp-server >/dev/null; /usr/sbin/sshd ;;
missing) apk del -q openssh-sftp-server >/dev/null 2>&1 || true; echo 'Subsystem sftp /usr/lib/ssh/sftp-server' >> $conf; /usr/sbin/sshd ;;
dropbear) apk del -q openssh-sftp-server >/dev/null 2>&1 || true; dropbear -R -p 22 ;;
maxsessions) apk add -q openssh-sftp-server >/dev/null; echo 'Subsystem sftp /usr/lib/ssh/sftp-server' >> $conf; echo 'MaxSessions 1' >> $conf; /usr/sbin/sshd ;;
*) echo "unknown scenario $1" >&2; exit 2 ;;
esac
echo "scenario $1: sftp-server $( [ -x /usr/lib/ssh/sftp-server ] && echo present || echo absent ), $(grep -c '^Subsystem' $conf) Subsystem line(s), $(pgrep -x dropbear >/dev/null && echo dropbear || echo sshd)"
SCEN
  ;;
down)
  docker rm -f $NAME >/dev/null 2>&1 && echo "down: $NAME removed" ;;
*) echo "usage: $0 up <dir> | scenario <name> | down" >&2; exit 2 ;;
esac
