#!/usr/bin/env python3
"""Size, memory, speed: measure.py <service>…"""
import os, statistics, subprocess, sys, threading, time
sys.dont_write_bytecode = True; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check import Service

FLOOD = "stty -echo; read x; while :; do seq 1 20000; done"
WORK = "i=0; while :; do i=$((i+1)); printf '\\033[H'; for l in 1 2 3 4 5 6 7 8 9 10 11; do echo \"line $l of step $i, some text that is as long as a line of an agent at work\"; done; sleep .08; done"

def echo(c, t, n=2000, pause=.002):
    """A key's way to the program and back, in µs. The program is `cat` on a raw terminal."""
    out = []
    for i in range(n):
        c.data = {}; t0 = time.perf_counter(); c.type(t, b"k")
        while not c.data.get(t): c.frame(5)
        out.append((time.perf_counter() - t0) * 1e6); time.sleep(pause)
    out.sort(); return "p50 %4.0f  p99 %5.0f  max %6.0f µs" % (out[n // 2], out[n * 99 // 100], out[-1])

def raw(v):
    c = v.client(); t = c.open("stty raw -echo; echo up; exec cat"); c.attach(t); c.until(t, "up"); time.sleep(.2); c.quiet(.1); return c, t

def reader(v, terms, stop):
    c = v.client(); [c.attach(t) for t in terms]
    def go():
        while not stop.is_set():
            try: c.frame(.2); c.data = {}; c.msgs = []
            except Exception: pass
        c.close()
    th = threading.Thread(target=go); th.start(); return th

# A second process looks at the flood, so that this one's Python does not count in.
LOOK = "import sys; sys.dont_write_bytecode = True; sys.path.insert(0, %r); from check import Client\nc = Client(%r); t = int(sys.argv[1]); c.attach(t); c.type(t, '\\n')\nwhile True:\n    c.s.settimeout(None); c.s.recv(1 << 20)"
def looker(v, t): return subprocess.Popen([sys.executable, "-c", LOOK % (sys.path[0], v.path), str(t)], stderr=subprocess.DEVNULL)

def cpu(v): return sum(float(x) * k for x, k in zip(reversed(subprocess.run(["ps", "-o", "time=", "-p", str(v.pid)], capture_output=True, text=True).stdout.strip().replace(":", " ").split()), (1, 60, 3600)))

def one(exe):
    mb = lambda: "%.1f MB" % (v.footprint() / 2**20)
    print(f"== {exe}\nsize {os.path.getsize(exe) / 2**20:.1f} MB"); s = []
    for _ in range(10): t0 = time.perf_counter(); v = Service(exe); s.append(time.perf_counter() - t0); v.stop()
    print("starts in %.0f ms" % (statistics.median(s) * 1000)); v = Service(exe); time.sleep(.5); print("alone", mb())
    c, t = raw(v); print("one terminal", mb(), "| key", echo(c, t)); c0 = cpu(v); time.sleep(20); print("CPU at rest %.2f s in 20 s" % (cpu(v) - c0))
    many = [c.open("exec cat") for _ in range(50)]; time.sleep(.5); print("51 terminals", mb(), "| key", echo(c, t))
    work = [c.open(WORK) for _ in range(8)]; stop = threading.Event(); th = reader(v, work, stop); time.sleep(1); c0 = cpu(v); print("8 at work, looked at | key", echo(c, t), "| CPU", end=" "); c1 = cpu(v); time.sleep(5); print("%.1f %%" % ((cpu(v) - c1) / 5 * 100)); stop.set(); th.join()
    [c.json(t="close", term=w) for w in work]; fl = c.open(FLOOD); time.sleep(.3); p = looker(v, fl); time.sleep(1); c1 = cpu(v); print("a flood in another, looked at | key", echo(c, t, 1500), "| CPU %.0f %%" % ((cpu(v) - c1) / 5 * 100), "|", mb())
    fl2 = [c.open(FLOOD) for _ in range(3)]; time.sleep(.3); ps = [p] + [looker(v, f) for f in fl2]; time.sleep(1); print("four floods | key", echo(c, t, 1500), "|", mb()); [x.kill() for x in ps]; [c.json(t="close", term=x) for x in fl2 + [fl] + many]; time.sleep(3); c.msgs = []; print("after it all", mb()); v.stop()
    v = Service(exe); c = v.client(); t = c.open("read x; seq -f %.0f 1 2000000 | tr '\\n' ' ' | fold -w 200; echo; echo end; read x"); c.attach(t); c.type(t, "\n"); t0 = time.time(); n = 0; tail = b""
    while b"\nend\r" not in tail: f = c.frame(20); n += len(f[2]) if f[0] else 0; tail = (tail + f[2])[-40:] if f[0] else tail; c.data = {}
    print("%.0f MB in %.2f s" % (n / 2**20, time.time() - t0)); v.stop()

if __name__ == "__main__":
    for e in sys.argv[1:]: one(os.path.abspath(e))
