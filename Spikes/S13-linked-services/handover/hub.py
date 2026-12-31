"""S13, item 3: a service that keeps tabs, started for the trial in a home of its own, and the
few messages of §23.3 that handing a tab over needs. Nothing of the product is changed."""
import json, os, re, socket, struct, subprocess, time

class Line:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX); self.s.connect(path); self.buf = b''; self.fds = []
        self.hello = self.json()
    def _more(self):
        d, fds, _, _ = socket.recv_fds(self.s, 1 << 16, 4)
        if not d: raise EOFError
        self.buf += d; self.fds += fds
    def frame(self, timeout=None):
        """(kind, body): 0 a message, 1 what the terminal printed. None: nothing within `timeout`."""
        self.s.settimeout(timeout)
        try:
            while len(self.buf) < 5: self._more()
            n, kind = struct.unpack('>IB', self.buf[:5])
            self.s.settimeout(None if timeout is None else max(timeout, 5))
            while len(self.buf) < 4 + n: self._more()
        except (TimeoutError, socket.timeout): return None
        body, self.buf = self.buf[5:4 + n], self.buf[4 + n:]
        return kind, body
    def json(self, timeout=20):
        while f := self.frame(timeout):
            if f[0] == 0: return json.loads(f[1])
        raise TimeoutError('no answer')
    def send(self, kind, body, fd=None):
        b = struct.pack('>IB', len(body) + 1, kind) + body
        socket.send_fds(self.s, [b], [fd]) if fd is not None else self.s.sendall(b)
    def ask(self, t, fd=None, **more): self.send(0, json.dumps({'t': t, **more}).encode(), fd)
    def output(self, seconds=None, until=None, limit=60):
        """What the terminal prints for `seconds`, or until `until` (a pattern) is in it. Messages end up in .told."""
        out, self.told, end = b'', [], time.time() + (seconds if seconds is not None else limit)
        while time.time() < end:
            try: f = self.frame(max(0.01, end - time.time()))
            except EOFError: self.told.append({'t': 'gone'}); break
            if f is None: break
            if f[0] == 1: out += f[1]
            elif f[0] == 0:
                self.told.append(json.loads(f[1]))
                if self.told[-1].get('t') in ('exit', 'taken'): break
            if until and re.search(until, out): break
        return out
    def close(self):
        for f in self.fds: os.close(f)
        self.s.close()

class Hub:
    def __init__(self, program, home, name='hub'):
        self.home, self.dir = home, os.path.join(home, '.carterm', name); os.makedirs(self.dir, exist_ok=True)
        self.path = os.path.join(self.dir, 'service')
        if os.path.exists(self.path): os.remove(self.path)
        l = socket.socket(socket.AF_UNIX); l.bind(self.path); l.listen(16)
        def as_three():
            if l.fileno() != 3: os.dup2(l.fileno(), 3)
            else: os.set_inheritable(3, True)
        self.p = subprocess.Popen([program], env={'HOME': home, 'USER': os.environ.get('USER', 'me'), 'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'}, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=open(os.path.join(self.dir, 'err.log'), 'w'), preexec_fn=as_three, close_fds=False, start_new_session=True)
        l.close(); self.stay = self.line()   # one line keeps it from ending when it has no terminal
    def line(self): return Line(self.path)
    def open(self, id, argv, env=None, cwd='/', cols=100, rows=30, host=None):
        l = self.line(); l.ask('open', id=id, argv=argv, env=env or {}, cwd=cwd, cols=cols, rows=rows, host=host)
        a = l.json()
        if a.get('t') != 'opened': raise RuntimeError(a)
        return l
    def picture(self, id, far=True):
        """As another service asks for it: all that the tab shows and its history."""
        l = self.line(); l.ask('attach', id=id, want='picture', far=far); a = l.json()
        if a.get('t') != 'attached': raise RuntimeError(a)
        p = b''
        if a['length']:
            while len(p) < a['length']:
                k, b = l.frame(20)
                if k == 1: p += b
        return l, a, p
    def take(self, id, master, shown, cols=100, rows=30):
        l = self.line(); l.ask('take', fd=master, id=id, cols=cols, rows=rows, look={'foreground': [220, 220, 220], 'background': [10, 10, 10], 'dark': True, 'name': 'carTerm S13'})
        l.send(1, shown); a = l.json(); l.close(); return a
    def one(self, t, **more):
        l = self.line(); l.ask(t, **more); a = l.json(); l.close(); return a
    def listed(self): return self.one('list')
    def end(self, *ids): return self.one('end', ids=list(ids))
    def kill(self):
        """As when its machine loses power: no word to anybody."""
        os.killpg(self.p.pid, 9); self.p.wait()
    def quit(self):
        try: self.one('quit')
        except Exception: pass
        try: self.p.wait(5)
        except Exception: self.p.kill()

def plain(b):
    """The text of terminal output, without what steers the terminal."""
    b = re.sub(rb'\x1b\][^\x07\x1b]*(\x07|\x1b\\)', b'', b)
    b = re.sub(rb'\x1b[\[?>=!][0-9;:?<>=!$ "\']*[A-Za-z@`~{}|^]', b'', b)
    return re.sub(rb'\x1b[()][0-9A-Za-z]|\x1b[=>78cDEHMNOZ]', b'', b).decode(errors='replace')
