#!/usr/bin/env python3
"""S13, item 4: ways for a service without TLS of its own to reach another service, measured.
  line.py serve <address> <port> [<cert.pem> <key.pem>]   echoes what comes; with a certificate: over TLS
  line.py stdio                                            echoes its input (the far end of `ssh machine …`)
  line.py probe tcp:<address>:<port> | cmd:<command …>     connects, or talks through that command's input and output
"""
import os, socket, ssl, subprocess, sys, threading, time

def pump(read, write, close):
    try:
        while d := read(65536): write(d)
    except OSError: pass
    close()

def serve(address, port, cert=None, key=None):
    c = None
    if cert:
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(cert, key)
    s = socket.create_server((address, int(port)))
    print('listening', address, port, 'tls' if c else 'plain', flush=True)
    def one(k):
        try:
            k.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            if c: k = c.wrap_socket(k, server_side=True)
        except (OSError, ssl.SSLError): return k.close()
        pump(k.recv, k.sendall, k.close)
    while True: threading.Thread(target=one, args=(s.accept()[0],), daemon=True).start()

def stdio():
    i, o = sys.stdin.buffer.raw, sys.stdout.buffer.raw
    pump(lambda n: i.read(n), lambda d: (o.write(d), o.flush()), lambda: None)

class Line:
    """Both kinds of line look the same from here."""
    def __init__(self, how):
        t = time.perf_counter()
        if how.startswith('tcp:'):
            a, p = how[4:].rsplit(':', 1)
            self.s = socket.create_connection((a, int(p)), timeout=10); self.s.settimeout(None); self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1); self.p = None
            self.send, self.recv = self.s.sendall, self.s.recv
        else:
            self.p = subprocess.Popen(how[4:], shell=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
            self.send = lambda d: (self.p.stdin.write(d), self.p.stdin.flush())
            self.recv = lambda n: self.p.stdout.read(n)
        # Up when the first byte has come back.
        self.send(b'?'); got = self.recv(1)
        if got != b'?':
            raise SystemExit(f'no line: {got!r} {self.p.stderr.read(600).decode(errors="replace") if self.p else ""}')
        self.up = (time.perf_counter() - t) * 1000
    def exactly(self, n):
        b = bytearray()
        while len(b) < n:
            d = self.recv(n - len(b))
            if not d: raise SystemExit('the line ended')
            b += d
        return bytes(b)
    def close(self):
        if self.p:
            self.p.stdin.close(); time.sleep(0.2); self.p.kill(); self.p.wait()
        else: self.s.close()

def probe(how, megabytes=32, pings=400):
    l = Line(how)
    # Every value a byte can have, and lines that a program reading a terminal would take as commands.
    odd = bytes(range(256)) * 4 + b'\nQ\nR\n~.\n\r\n\x00\xff' + os.urandom(3000)
    l.send(odd); whole = l.exactly(len(odd)) == odd
    ms = []
    for _ in range(pings):
        t = time.perf_counter(); l.send(os.urandom(64)); l.exactly(64); ms.append((time.perf_counter() - t) * 1000)
    ms.sort()
    n, block = megabytes << 20, os.urandom(1 << 16); t = time.perf_counter()
    w = threading.Thread(target=lambda: [l.send(block) for _ in range(n >> 16)]); w.start()
    l.exactly(n); w.join(); rate = megabytes / (time.perf_counter() - t)
    l.close()
    print(f'up {l.up:6.0f} ms   there and back {ms[len(ms) // 2]:6.2f} ms (19 of 20 under {ms[len(ms) * 95 // 100]:.2f})   {rate:6.1f} MB/s both ways   bytes unchanged: {whole}', flush=True)

if __name__ == '__main__':
    a = sys.argv[1:]
    {'serve': lambda: serve(*a[1:]), 'stdio': stdio, 'probe': lambda: probe(a[1], *map(int, a[2:]))}[a[0]]()
