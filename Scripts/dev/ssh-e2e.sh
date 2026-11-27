#!/bin/sh
# End-to-end checks over real ssh (nothing under ~/.ssh is read or written): connection
# proxies and jump hosts (technical-design.md §5.10, ProxyEndToEndTests) and rsync transfers
# (§6.3 rsync, RsyncEndToEndTests). Starts a throwaway sshd bound to 127.0.0.1 and a small
# Python proxy, both in a temporary folder with their own keys and known_hosts, runs the
# tests, stops both.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
for port in 22422 23128 21080 21081; do
  if nc -z 127.0.0.1 $port 2>/dev/null; then echo "port $port is in use" >&2; exit 1; fi
done
work=$(mktemp -d /tmp/carterm-ssh-e2e.XXXXXX)
cleanup() {
  [ -f "$work/sshd.pid" ] && kill "$(cat "$work/sshd.pid")" 2>/dev/null || true
  [ -n "${proxy_pid:-}" ] && kill "$proxy_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT INT TERM
cd "$work"
ssh-keygen -q -t ed25519 -N '' -f hostkey
ssh-keygen -q -t ed25519 -N '' -f clientkey
mkdir "hop keys"
ssh-keygen -q -t ed25519 -N '' -f "hop keys/k"
cat clientkey.pub "hop keys/k.pub" > authorized_keys
cat > sshd_config <<EOF
Port 22422
ListenAddress 127.0.0.1
HostKey $work/hostkey
PidFile $work/sshd.pid
AuthorizedKeysFile $work/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
AllowTcpForwarding yes
EOF
cat > client_config <<EOF
Host *
  IdentityFile $work/clientkey
  IdentitiesOnly yes
  UserKnownHostsFile $work/known_hosts
  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking accept-new
  BatchMode yes
  ControlMaster no
  ControlPath none
EOF
printf '#!/bin/sh\nexec /usr/bin/ssh -F %s/client_config "$@"\n' "$work" > ssh-t
chmod +x ssh-t
cat > proxy.py <<'PY'
# HTTP CONNECT on 23128, SOCKS5 on 21080, SOCKS4 on 21081 (no auth); logs "<kind> <host>:<port>".
import socket, struct, sys, threading
log = open(sys.argv[1], 'a', buffering=1)
def pipe(a, b):
    try:
        while (d := a.recv(65536)): b.sendall(d)
    except OSError: pass
    finally:
        for s in (a, b):
            try: s.shutdown(socket.SHUT_RDWR)
            except OSError: pass
def relay(c, host, port, kind):
    log.write(f"{kind} {host}:{port}\n")
    u = socket.create_connection((host, port))
    threading.Thread(target=pipe, args=(c, u), daemon=True).start(); pipe(u, c)
def recvn(c, n):
    b = b""
    while len(b) < n: b += c.recv(n - len(b))
    return b
def http(c):
    buf = b""
    while b"\r\n\r\n" not in buf: buf += c.recv(4096)
    host, port = buf.split(b"\r\n")[0].decode().split(" ")[1].rsplit(":", 1)
    c.sendall(b"HTTP/1.0 200 Connection established\r\n\r\n"); relay(c, host.strip("[]"), int(port), "http")
def socks5(c):
    _, n = recvn(c, 2); recvn(c, n); c.sendall(b"\x05\x00")
    _, _, _, atyp = recvn(c, 4)
    if atyp == 1: host = socket.inet_ntoa(recvn(c, 4))
    elif atyp == 3: host = recvn(c, recvn(c, 1)[0]).decode()
    else: host = socket.inet_ntop(socket.AF_INET6, recvn(c, 16))
    port = struct.unpack(">H", recvn(c, 2))[0]
    c.sendall(b"\x05\x00\x00\x01" + b"\0" * 6); relay(c, host, port, "socks5")
def socks4(c):
    recvn(c, 2); port = struct.unpack(">H", recvn(c, 2))[0]; ip = socket.inet_ntoa(recvn(c, 4))
    while recvn(c, 1) != b"\0": pass
    c.sendall(b"\x00\x5a" + b"\0" * 6); relay(c, ip, port, "socks4")
def serve(port, fn):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port)); s.listen(16)
    while True:
        c, _ = s.accept(); threading.Thread(target=fn, args=(c,), daemon=True).start()
for port, fn in ((23128, http), (21080, socks5), (21081, socks4)):
    threading.Thread(target=serve, args=(port, fn), daemon=True).start()
threading.Event().wait()
PY
/usr/sbin/sshd -f sshd_config -E "$work/sshd.log"
/usr/bin/python3 -I proxy.py "$work/proxy.log" &
proxy_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do nc -z 127.0.0.1 22422 && nc -z 127.0.0.1 21081 && break; sleep 0.3; done
cd "$root/Packages/CarTermKit"
CARTERM_PROXY_E2E=$work CARTERM_RSYNC_E2E=$work xcrun swift test --no-parallel --filter 'ProxyEndToEndTests|RsyncEndToEndTests'
