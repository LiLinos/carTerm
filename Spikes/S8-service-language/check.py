#!/usr/bin/env python3
"""Tests a service from outside, by PROTOCOL.md alone: check.py <service> [<test>…]"""
import json, os, random, re, select, signal, socket, struct, subprocess, sys, tempfile, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
KEEP = 256 * 1024

class Gone(Exception): pass

class Client:
    def __init__(self, path, wait=5):
        self.s = socket.socket(socket.AF_UNIX); self.s.settimeout(wait); self.s.connect(path); self.buf = b""; self.data = {}; self.msgs = []
        assert self.want("hello")["version"] == 1
    def json(self, **m): self.raw(json.dumps(m, ensure_ascii=False).encode(), 0)
    def raw(self, b, kind): self.s.sendall(struct.pack(">IB", len(b) + 1, kind) + b)
    def type(self, term, b): self.raw(struct.pack(">I", term) + (b.encode() if isinstance(b, str) else b), 1)
    def frame(self, wait=5):
        """The next one: (0, message) or (1, term, bytes)."""
        end = time.time() + wait
        while True:
            if len(self.buf) >= 4:
                n = struct.unpack(">I", self.buf[:4])[0]
                if len(self.buf) >= 4 + n:
                    f, self.buf = self.buf[4:4 + n], self.buf[4 + n:]
                    if f[0] == 0:
                        m = json.loads(f[1:]); self.msgs.append(m)
                        # What was on its way from an earlier look ends here.
                        if m["t"] == "attached": self.data[m["term"]] = b""
                        return (0, m)
                    t = struct.unpack(">I", f[1:5])[0]; self.data[t] = self.data.get(t, b"") + f[5:]; return (1, t, f[5:])
            left = end - time.time()
            if left <= 0: raise TimeoutError()
            self.s.settimeout(left)
            try: b = self.s.recv(1 << 18)
            except TimeoutError: raise
            except OSError: raise Gone()
            if not b: raise Gone()
            self.buf += b
    def want(self, t, wait=5, **having):
        """The next message of this kind; output on the way is kept in data."""
        end = time.time() + wait
        while True:
            try: f = self.frame(max(0.001, end - time.time()))
            except TimeoutError: raise AssertionError(f"no {t} {having} in {wait} s; last {self.msgs[-3:]}")
            if f[0] == 0 and f[1]["t"] == t and all(f[1].get(k) == v for k, v in having.items()): return f[1]
    def until(self, term, what, wait=5):
        what = what.encode() if isinstance(what, str) else what; end = time.time() + wait
        while what not in self.data.get(term, b""):
            try: self.frame(max(0.001, end - time.time()))
            except TimeoutError: raise AssertionError(f"never {what!r}; got {self.data.get(term, b'')[-200:]!r}")
        return self.data[term]
    def quiet(self, wait=0.2):
        got = []
        try:
            while True: got.append(self.frame(wait))
        except TimeoutError: return got
    def open(self, argv, cols=80, rows=24, **m):
        n = random.randrange(1 << 30); self.json(t="open", n=n, cols=cols, rows=rows, argv=argv if isinstance(argv, list) else ["/bin/sh", "-c", argv], **m); return self.want("opened", n=n)["term"]
    def attach(self, term, cols=80, rows=24): self.json(t="attach", term=term, cols=cols, rows=rows); return self.want("attached", term=term)
    def list(self): self.json(t="list"); return self.want("list")["terms"]
    def close(self): self.s.close()

class Service:
    def __init__(self, exe, env=None, path=None):
        self.dir = tempfile.mkdtemp(prefix="s8-", dir="/tmp"); self.path = path or self.dir + "/s"
        self.p = subprocess.Popen([exe, self.path], env=env, stderr=open(self.dir + "/err", "wb")); self.pid = self.p.pid
        for _ in range(400):
            try: s = socket.socket(socket.AF_UNIX); s.connect(self.path); s.close(); return
            except OSError: time.sleep(.01)
        raise AssertionError("does not listen")
    def client(self): return Client(self.path)
    def fds(self): return len(subprocess.run(["lsof", "-a", "-p", str(self.pid), "-d", "0-9999"], capture_output=True, text=True).stdout.splitlines()) - 1
    def children(self): return [l.split() for l in subprocess.run(["ps", "-axo", "ppid=,pid=,stat="], capture_output=True, text=True).stdout.splitlines() if l.split()[0] == str(self.pid)]
    def footprint(self):
        o = subprocess.run(["footprint", "-p", str(self.pid), "-f", "bytes"], capture_output=True, text=True).stdout
        return int(re.search(r"Footprint: (\d+) B", o)[1])
    def stop(self):
        if self.p.poll() is None: self.p.terminate()
        try: return self.p.wait(3)
        except subprocess.TimeoutExpired: self.p.kill(); self.p.wait(); return "killed"

def eq(a, b, what=""):
    if a != b: raise AssertionError(f"{what}: {str(a)[:300]} is not {str(b)[:300]}")

def numbers(b, first=None):
    """Lines `seq` wrote, each one more than the last: the first (whole one) and the last."""
    l = [int(x) for x in b.replace(b"\r", b"").split(b"\n")[1 if first is None else 0:-1] if x]
    for x, y in zip(l, l[1:]): assert y == x + 1, f"{y} after {x}"
    if first is not None: eq(l[0], first, "first line")
    return l[0], l[-1]

# ---- the tests

def t_echo(v):
    c = v.client(); t = c.open(["/bin/cat"]); a = c.attach(t); eq((a["cols"], a["rows"], a["mine"], a["from"]), (80, 24, False, 0)); c.type(t, "héllo 中文\n"); c.until(t, "héllo 中文\r\nhéllo 中文\r\n")
    eq(c.list(), [{"term": t, "cols": 80, "rows": 24, "clients": 1}])

def t_two_see_the_same(v):
    a, b = v.client(), v.client(); t = a.open("read x; seq 1 20000; read x"); a.attach(t); b.attach(t); a.type(t, "\n")
    for c in (a, b): c.until(t, "\r\n20000\r\n"); numbers(c.data[t][c.data[t].index(b"1\r\n"):], 1)
    eq(a.data[t], b.data[t], "the same bytes")

def t_late_and_again(v):
    c = v.client(); t = c.open("seq 1 200000; read x; echo more; read x"); time.sleep(1.2); a = c.attach(t); d = c.until(t, "\r\n200000\r\n")
    total = len(b"".join(b"%d\r\n" % i for i in range(1, 200001))); eq(a["from"] + len(d), total, "from + what came"); assert KEEP * .75 <= len(d) <= KEEP, len(d); numbers(d)
    c.close(); time.sleep(.2); c = v.client(); a = c.attach(t); eq(a["from"], total - len(d)); c.type(t, "\n"); c.until(t, "more\r\n"); assert not c.msgs[-1].get("t") == "skipped"

def t_goes_on_alone(v):
    c = v.client(); t = c.open("for i in 1 2 3 4 5 6; do echo tick $i; sleep .1; done; read x"); c.attach(t); c.until(t, "tick 1"); c.close(); time.sleep(.8)
    c = v.client(); eq([x["clients"] for x in c.list()], [0]); c.attach(t); eq(c.until(t, "tick 6\r\n").count(b"tick"), 6)

def t_size_follows_who_types(v):
    a, b = v.client(), v.client(); t = a.open("trap 'stty size' WINCH; stty size; while :; do read x && echo got $x; done", cols=100, rows=30)
    a.attach(t, 100, 30); a.until(t, "30 100\r\n"); b.attach(t, 50, 20); eq([m for m in b.quiet() + a.quiet() if m[0] == 0], [], "only looking")
    b.json(t="want", term=t, cols=60, rows=22); eq([m for m in b.quiet() + a.quiet() if m[0] == 0], [], "does not type")
    b.type(t, "x\n"); eq(b.want("size", term=t), dict(t="size", term=t, cols=60, rows=22, mine=True)); eq(a.want("size", term=t), dict(t="size", term=t, cols=60, rows=22, mine=False)); a.until(t, "22 60\r\n"); a.until(t, "got x\r\n")
    b.json(t="want", term=t, cols=61, rows=22); eq(a.want("size")["cols"], 61); a.until(t, "22 61\r\n"); a.json(t="want", term=t, cols=90, rows=33); eq([m for m in a.quiet() if m[0] == 0], [])
    a.type(t, "y\n"); eq(b.want("size", mine=False)["cols"], 90); a.until(t, "33 90\r\n"); a.type(t, "z\n"); a.until(t, "got z"); eq([m for m in a.quiet() if m[0] == 0], [], "nothing new")
    eq(a.msgs[-1]["mine"], True); a.close(); eq([m for m in b.quiet() if m[0] == 0], [], "who typed has gone: the size stays"); eq(b.list(), [dict(term=t, cols=90, rows=33, clients=1)])
    c = v.client(); eq(c.attach(t, 10, 10)["mine"], False)

def t_same_size_other_hands(v):
    a, b = v.client(), v.client(); t = a.open(["/bin/cat"]); a.attach(t); b.attach(t); a.type(t, "1"); eq(a.want("size")["mine"], True); eq(b.want("size")["mine"], False); b.type(t, "2"); eq(b.want("size")["mine"], True); eq(a.want("size")["mine"], False)

def t_exit(v):
    c = v.client()
    for how, status in (("exit 0", 0), ("seq 1 30000; exit 7", 7), ("kill -9 $$", 137), ("kill -TERM $$", 143)):
        t = c.open("read x; " + how); c.attach(t); c.type(t, "\n"); eq(c.want("exit", term=t)["status"], status); assert status != 7 or c.data[t].endswith(b"\r\n30000\r\n"), "all output comes before exit"
    eq(c.list(), []); t = c.open("exit 3"); time.sleep(.3); eq(c.list(), [], "nobody saw it end"); t = c.open(["/no/such/program"]); time.sleep(.2); eq(c.list(), [])

def t_close(v):
    c = v.client(); t = c.open("sleep 77.31 & sleep 77.32"); c.attach(t); time.sleep(.3); c.json(t="close", term=t); eq(c.want("exit", term=t)["status"], 129); time.sleep(.2)
    eq(subprocess.run(["pgrep", "-f", "sleep 77.3"], capture_output=True).stdout, b""); eq(c.list(), [])

def t_nonsense(v):
    c = v.client(); t = c.open(["/bin/cat"])
    bad = ['{"t":"attach","term":%d}' % t, '{"t":"attach","term":99,"cols":80,"rows":24}', '{"t":"attach","term":"1","cols":80,"rows":24}', '{"t":"attach","term":-1,"cols":80,"rows":24}', '{"t":"attach","term":%d,"cols":0,"rows":24}' % t,
           '{"t":"attach","term":%d,"cols":80,"rows":99999999999999999999}' % t, '{"t":"attach","term":%d,"cols":80.5,"rows":24}' % t, '{"t":"attach","term":4294967297,"cols":80,"rows":24}', '{"t":"open","n":1,"cols":80,"rows":24,"argv":[]}', '{"t":"open","n":1,"cols":80,"rows":24,"argv":"x"}',
           '{"t":"open","n":1,"cols":80,"rows":24,"argv":["a\\u0000b"]}', '{"t":"what"}', '{}', '[]', '{', '', 'null', '\xff', '{"t":"want","term":%d,"cols":80,"rows":24}' % t, '{"t":"detach","term":77}', '{"t":"close","term":77}', '[' * 100000]
    for b in bad: c.raw(b.encode("latin1"), 0); m = c.frame()[1]; assert m["t"] == "error" or b.startswith('{"t":"open"') and m["t"] == "failed", (b[:80], m); assert m["why"]
    c.type(t, "x"); eq(c.frame()[1]["t"], "error", "types without looking"); c.type(99, "x"); eq(c.frame()[1]["t"], "error"); c.attach(t); c.type(t, "ok"); c.until(t, "ok"); eq(c.list()[0]["clients"], 1)
    for b in (struct.pack(">I", 0), struct.pack(">IB", 3, 9) + b"ab", struct.pack(">I", (1 << 20) + 1), struct.pack(">I", 0xffffffff), struct.pack(">IB", 3, 1) + b"ab"):
        d = v.client(); d.s.sendall(b)
        try: m = d.frame(2); raise AssertionError((b, m))
        except Gone: pass
    c.type(t, "!"); c.until(t, "ok!")

def t_in_pieces(v):
    c = v.client(); t = c.open(["/bin/cat"]); c.attach(t); j = json.dumps(dict(t="list")).encode(); b = struct.pack(">IB", len(j) + 1, 0) + j + struct.pack(">IBI", 7, 1, t) + b"ab" + struct.pack(">IB", len(j) + 1, 0) + j
    for x in b: c.s.sendall(bytes([x])); time.sleep(.001)
    c.want("list"); c.want("list"); c.until(t, "ab"); c.s.sendall(b * 50); [c.want("list") for _ in range(100)]; c.until(t, "ab" * 51); big = b"x" * ((1 << 20) - 5); t = c.open("stty raw -echo; echo up; head -c %d | wc -c; read x" % len(big)); c.attach(t); c.until(t, "up"); c.type(t, big); c.until(t, str(len(big)), 20)

def t_slow_client(v):
    a, b = v.client(), v.client(); n = 3000000; t = a.open(f"read x; seq -f %.0f 1 {n}; read x; seq 1 10; read x"); a.attach(t); b.attach(t); before = v.footprint(); b.type(t, "\n"); b.want("size"); t0 = time.time()
    got = []; tail = b""; end = b"\r\n%d\r\n" % n; b.data = {}
    while not tail.endswith(end): f = b.frame(10); assert f[0] == 1, f; got.append(f[2]); tail = (tail + f[2])[-20:]; b.data = {}
    took = time.time() - t0; got = b"".join(got); numbers(got[got.index(b"1\r\n"):], 1); grew = v.footprint() - before; assert grew < 24 << 20, f"{grew >> 20} MB more"
    # The one who did not read: what it had, then the end, with a gap that is told.
    at = 0; pos = None; parts = [b""]; a.want("attached") if not any(m["t"] == "attached" for m in a.msgs) else None
    while not parts[-1].endswith(end):
        f = a.frame(10)
        if f[0] == 0:
            if f[1]["t"] == "skipped": assert f[1]["from"] > at, f; at = f[1]["from"]; parts.append(b"")
        else: parts[-1] += f[2]; at += len(f[2]); a.data = {}
    assert len(parts) >= 2, "nothing was left out?"; eq(at, len(got) , "where it ends"); [numbers(p) for p in parts[1:]]; b.type(t, "\n"); a.until(t, "9\r\n10\r\n"); print(f"      {len(got) >> 20} MB in {took:.2f} s, {len(parts) - 1} gaps, {grew >> 10} KB more", end="")

def t_program_that_does_not_read(v):
    c = v.client(); t = c.open("stty raw -echo; echo up; sleep 60"); u = c.open(["/bin/cat"]); c.attach(t); c.until(t, "up"); c.attach(u); before = v.footprint()
    for _ in range(40): c.type(t, b"p" * 100000)
    t0 = time.time(); c.type(u, "alive"); c.until(u, "alive", 3); assert time.time() - t0 < 1; eq(len(c.list()), 2); assert any(m["t"] == "error" for m in c.msgs), "no error for more than 1 MB"; assert v.footprint() - before < 8 << 20
    c.json(t="close", term=t); eq(c.want("exit")["status"], 129)

def t_nothing_left_behind(v):
    c = v.client(); t = c.open("exit 0"); time.sleep(.2); base = v.fds()
    for i in range(150):
        t = c.open("exit 0" if i % 3 else "sleep 50"); i % 2 and c.attach(t) if i % 3 == 0 else None
        if i % 3 == 0: c.json(t="close", term=t)
        if i % 5 == 0: d = v.client(); d.json(t="attach", term=t, cols=80, rows=24); d.close()
    for _ in range(50):
        if not c.list() and not v.children(): break
        time.sleep(.1)
    eq(c.list(), []); eq(v.children(), []); assert v.fds() <= base, (v.fds(), base)

def t_programs_get_no_descriptors(v):
    c = v.client(); d = v.client(); a = c.open(["/bin/cat"]); c.attach(a); d.attach(a); t = c.open("ls /dev/fd; echo .; read x"); c.attach(t); o = c.until(t, ".\r\n").split(); eq(o, [b"0", b"1", b"2", b"3", b"4", b"."], "open in the program (two are its own)")

def t_clients_that_vanish(v):
    c = v.client(); t = c.open("while :; do seq 1 2000; sleep .01; done"); c.attach(t)
    for i in range(300):
        s = socket.socket(socket.AF_UNIX); s.connect(v.path); j = json.dumps(dict(t="attach", term=t, cols=80, rows=24)).encode(); b = struct.pack(">IB", len(j) + 1, 0) + j + b"\0\0\1"
        s.sendall(b[:random.randrange(len(b) + 1)]); i % 3 or time.sleep(.004); s.close()
    u = c.open(["/bin/cat"]); c.attach(u); c.type(u, "still here"); c.until(u, "still here", 5); time.sleep(.2); eq([x["clients"] for x in c.list()], [1, 1])

def t_any_language(v):
    exe = v.p.args[0]; d = tempfile.mkdtemp(prefix="s8-中文 é", dir="/tmp")
    for lc in ("C", "zh_CN.GBK", "en_US.UTF-8", None):
        w = Service(exe, env={"PATH": "/usr/bin:/bin", **({"LC_ALL": lc} if lc else {})})
        try:
            c = w.client(); t = c.open(["/bin/sh", "-c", 'pwd -P; echo "$0 $V"; printf "\\377\\344"; echo "$TERM"; read x', "参数 🙂 é"], cwd=d, env={"V": "值"}); c.attach(t); o = c.until(t, "xterm-256color\r\n"); assert o.startswith(("/private" + d).encode() + "\r\n参数 🙂 é 值\r\n".encode() + b"\xff\xe4"), (lc, o)
            t = c.open(["/bin/echo", "hi"], cwd="/no/such"); c.raw("{\"t\":\"没有\"}".encode(), 0); c.want("error"); t = c.open("true", cwd="/没有")
        finally: w.stop()
    os.rmdir(d)

def t_ends_well(v):
    exe = v.p.args[0]
    for sig in (signal.SIGTERM, signal.SIGINT):
        w = Service(exe); c = w.client(); eq(os.stat(w.path).st_mode & 0o777, 0o600); c.open("sleep 88.21"); t = c.open("trap '' HUP; sleep 88.22"); c.attach(t); time.sleep(.2)
        r = subprocess.run([exe, w.path], capture_output=True, timeout=5); eq(r.returncode, 1, "a second one"); assert r.stderr; c.list(); t0 = time.time(); w.p.send_signal(sig); eq(w.p.wait(3), 0); assert time.time() - t0 < 2; assert not os.path.exists(w.path); time.sleep(.1); eq(subprocess.run(["pgrep", "-f", "sleep 88.21"], capture_output=True).stdout, b""); subprocess.run(["pkill", "-f", "sleep 88.22"])
    w = Service(exe); w.p.kill(); w.p.wait(); assert os.path.exists(w.path); x = Service(exe, path=w.path); x.client().list(); eq(x.stop(), 0)

def t_all_at_once(v):
    """Eight clients come, look, type, resize and go at random: what each one sees fits together."""
    import threading
    k = v.client(); terms = [k.open("stty -echo; i=0; while read x; do i=$((i+1)); echo line $i; done") for _ in range(4)]; wrong = []; stop = time.time() + 6
    def one(seed):
        R = random.Random(seed)
        try:
            while time.time() < stop:
                c = v.client(); on = set(); at = {}
                for _ in range(R.randrange(1, 40)):
                    t = R.choice(terms); what = R.randrange(6)
                    if t not in on: at[t] = c.attach(t, R.randrange(20, 200), R.randrange(5, 60))["from"]; on.add(t)
                    elif what == 0: c.json(t="detach", term=t); on.discard(t)
                    elif what == 1: c.json(t="want", term=t, cols=R.randrange(20, 200), rows=R.randrange(5, 60))
                    else: c.type(t, "a\n")
                l = c.list(); assert [x["term"] for x in l] == sorted(terms), l
                for t in on:
                    n = [int(x) for x in re.findall(rb"line (\d+)\r\n", c.data[t])]; assert all(y == x + 1 for x, y in zip(n, n[1:])), n[:50]
                    if n: head = b"".join(b"line %d\r\n" % i for i in range(1, n[0])); assert at[t] <= len(head), (at[t], n[0])
                c.close()
        except Exception as e: wrong.append(f"{type(e).__name__} {e}"[:300])
    th = [threading.Thread(target=one, args=(i,)) for i in range(8)]; [x.start() for x in th]; [x.join() for x in th]; eq(wrong, []); time.sleep(.3); eq([x["clients"] for x in k.list()], [0] * 4)

def t_tmux(v):
    o = subprocess.run([v.p.args[0], "--tmux"], stdin=open(HERE + "/vectors/input.txt", "rb"), capture_output=True, timeout=60).stdout.decode().split("\n"); e = open(HERE + "/vectors/expected.txt").read().split("\n"); wrong = [(i + 1, a, b) for i, (a, b) in enumerate(zip(o, e)) if a != b]
    assert not wrong and len(o) == len(e), f"{len(wrong)} of {len(e)} lines differ ({len(o)}); first {wrong[:2]}"

if __name__ == "__main__":
    exe = os.path.abspath(sys.argv[1]); names = sys.argv[2:] or [n[2:] for n in list(globals()) if n.startswith("t_")]; bad = []
    for n in names:
        v = None; t0 = time.time()
        try:
            v = Service(exe); globals()["t_" + n](v); assert v.p.poll() is None, "it has ended"; s = v.stop(); assert s == 0, f"ends with {s}"; e = open(v.dir + "/err").read(); assert not e, "stderr: " + e[:300]; print(f"\r  ok   {n} ({time.time() - t0:.1f} s)", flush=True)
        except Exception as e:
            bad.append(n); print(f"\r  BAD  {n}: {type(e).__name__} {str(e)[:500]}", flush=True)
            if v: v.stop()
    print(f"{len(names) - len(bad)} of {len(names)} pass"); sys.exit(bool(bad))
