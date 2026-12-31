#!/usr/bin/env python3
"""S13, item 5: stand-ins for services that a page is connected to all at once, each of which can
be made to go away in its own way while the page looks on.
  backs.py <address> <first port> <how many> [folder for what the page says]
The first port has the page, the switch (/ctl?b=<n>&mode=on|refuse|cut|stall) and /say; the ports
after it are the services: a WebSocket at /line that says a number every 50 ms and answers what it
is told, and /api/ping. Everybody may ask (as a service does for the other services' pages)."""
import base64, hashlib, json, os, socket, struct, sys, threading, time
from urllib.parse import urlparse, parse_qs

ADDRESS, FIRST, MANY = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
FOLDER = sys.argv[4] if len(sys.argv) > 4 else '.'
HERE = os.path.dirname(os.path.abspath(__file__))
CORS = 'Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: Authorization, Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\n'

def answer(s, status, body=b'', kind='application/json'):
    s.sendall(f'HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {len(body)}\r\nCache-Control: no-store\r\n{CORS}Connection: close\r\n\r\n'.encode() + body)
def request(s):
    b = b''
    while b'\r\n\r\n' not in b:
        d = s.recv(65536)
        if not d: return None
        b += d
    head, rest = b.split(b'\r\n\r\n', 1); lines = head.decode(errors='replace').split('\r\n')
    method, path, _ = lines[0].split(' ', 2); h = {k.lower(): v.strip() for k, v in (l.split(':', 1) for l in lines[1:] if ':' in l)}
    n = int(h.get('content-length', 0))
    while len(rest) < n: rest += s.recv(65536)
    return method, path, h, rest
def frame(text): 
    b = text.encode(); n = len(b)
    return bytes([0x81]) + (bytes([n]) if n < 126 else bytes([126]) + struct.pack('>H', n)) + b

class Back:
    def __init__(self, n):
        self.n, self.port, self.mode, self.all, self.l = n, FIRST + 1 + n, 'on', [], None
        self.listen(); threading.Thread(target=self.accepts, daemon=True).start()
    def listen(self):
        self.l = socket.socket(); self.l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); self.l.bind((ADDRESS, self.port)); self.l.listen(64)
    def set(self, mode):
        was, self.mode = self.mode, mode
        if mode in ('refuse', 'cut'):
            for s in self.all:
                try: s.shutdown(socket.SHUT_RDWR); s.close()
                except OSError: pass
            self.all = []
        if mode == 'refuse' and self.l: l, self.l = self.l, None; l.close()
        if mode == 'cut': self.mode = 'on'
        if mode == 'on' and was == 'stall':
            # A machine that was away knows nothing of the old connections.
            for s in self.all:
                try: s.shutdown(socket.SHUT_RDWR); s.close()
                except OSError: pass
            self.all = []
        if self.mode == 'on' and not self.l: self.listen()
    def accepts(self):
        while True:
            l = self.l
            if self.mode != 'on' or not l: time.sleep(0.02); continue
            try: l.settimeout(0.1); s, _ = l.accept()
            except OSError: continue
            s.settimeout(None); s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            threading.Thread(target=self.serve, args=(s,), daemon=True).start()
    def serve(self, s):
        try:
            r = request(s)
            if not r: return s.close()
            method, path, h, _ = r
            if self.mode == 'stall': self.all.append(s); return
            if method == 'OPTIONS': return answer(s, '204 No Content')
            if path.startswith('/api/ping'): answer(s, '200 OK', json.dumps({'back': self.n}).encode()); return s.close()
            if path.startswith('/line') and 'websocket' in h.get('upgrade', '').lower():
                key = base64.b64encode(hashlib.sha1((h['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest()).decode()
                s.sendall(f'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {key}\r\n\r\n'.encode())
                self.all.append(s); threading.Thread(target=self.hears, args=(s,), daemon=True).start()
                i = 0
                while s in self.all:
                    if self.mode != 'stall': i += 1; s.sendall(frame(json.dumps({'back': self.n, 'n': i})))
                    time.sleep(0.05)
                return
            answer(s, '404 Not Found'); s.close()
        except OSError: pass
    def hears(self, s):
        """What the page says comes back, as long as this one is there."""
        try:
            b = b''
            while True:
                d = s.recv(65536)
                if not d: break
                if self.mode == 'stall': continue
                b += d
                while len(b) >= 6:
                    n = b[1] & 127; at = 2
                    if n == 126: n = struct.unpack('>H', b[2:4])[0]; at = 4
                    if len(b) < at + 4 + n: break
                    mask, body = b[at:at + 4], b[at + 4:at + 4 + n]; op = b[0] & 15; b = b[at + 4 + n:]
                    if op == 8: raise OSError
                    if op == 1: s.sendall(frame(bytes(c ^ mask[i % 4] for i, c in enumerate(body)).decode()))
        except OSError: pass
        if s in self.all: self.all.remove(s)
        try: s.close()
        except OSError: pass

backs = [Back(n) for n in range(MANY)]
front = socket.socket(); front.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); front.bind((ADDRESS, FIRST)); front.listen(64)
print(f'page and switch {ADDRESS}:{FIRST}, services', *(b.port for b in backs), flush=True)
def one(s):
    try:
        r = request(s)
        if not r: return
        method, path, h, body = r; u = urlparse(path); q = parse_qs(u.query)
        if method == 'OPTIONS': answer(s, '204 No Content')
        elif u.path == '/ctl': backs[int(q['b'][0])].set(q['mode'][0]); answer(s, '200 OK', b'{}')
        elif u.path == '/say':
            open(os.path.join(FOLDER, 'said.jsonl'), 'ab').write(body.strip() + b'\n'); answer(s, '200 OK', b'{}')
        elif u.path in ('/page.html', '/'): answer(s, '200 OK', open(os.path.join(HERE, 'page.html'), 'rb').read(), 'text/html; charset=utf-8')
        else: answer(s, '404 Not Found')
    except (OSError, KeyError, ValueError, IndexError): pass
    finally: s.close()
while True:
    s, _ = front.accept(); threading.Thread(target=one, args=(s,), daemon=True).start()
