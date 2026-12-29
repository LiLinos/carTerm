#!/usr/bin/env python3
"""Hours of use in minutes: soak.py <minutes> <service>. Terminals and clients come and go all the
time while eight programs work and one writes some MB a second; one client never reads."""
import os, random, subprocess, sys, threading, time
sys.dont_write_bytecode = True; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check import Service
from measure import WORK, cpu, echo, raw, reader

minutes, exe = float(sys.argv[1]), os.path.abspath(sys.argv[2]); v = Service(exe); R = random.Random(1); c, t = raw(v)
steady = [c.open(WORK) for _ in range(8)] + [c.open("while :; do seq 1 20000; sleep .05; done")]; stop = threading.Event(); th = reader(v, steady, stop); deaf = None; n = k = 0; end = time.time() + minutes * 60; tick = 0; name = os.path.basename(exe)
threads = lambda: len(subprocess.run(["ps", "-M", "-p", str(v.pid)], capture_output=True, text=True).stdout.splitlines()) - 1
while time.time() < end:
    if time.time() >= tick:
        tick = time.time() + 60
        if deaf: deaf.close()
        deaf = v.client(); [deaf.attach(x) for x in steady]; print(f"{name} {minutes - (end - time.time()) / 60:4.0f} min {v.footprint() / 2**20:6.1f} MB {v.fds():3} descriptors {threads():3} threads {cpu(v):7.1f} s CPU, {n} terminals, {k} clients, key {echo(c, t, 200)}", flush=True)
    d = v.client(); k += 1; u = d.open(R.choice(["exit 0", "seq 1 5000", "sleep 100", "read x; seq 1 300", "stty raw -echo; sleep 100"])); n += 1; d.json(t="attach", term=u, cols=R.randrange(20, 200), rows=R.randrange(5, 60)); d.type(u, "x\n" * R.randrange(1, 3000)); w = R.choice(steady); d.json(t="attach", term=w, cols=90, rows=R.randrange(20, 50)); d.json(t="want", term=w, cols=91, rows=30); d.type(w, "x")
    if R.random() < .7: d.list()
    d.json(t="close", term=u); d.json(t="list"); d.quiet(.01) if R.random() < .3 else None; d.close(); time.sleep(.02)
deaf.close(); time.sleep(2); l = c.list(); print(name, "left:", len(l) - 10, "terminals too many,", [x["clients"] for x in l], v.fds(), "descriptors", threads(), "threads", len(v.children()) - 10, "children too many"); stop.set(); th.join(); print(name, "ends with", v.stop(), "stderr:", repr(open(v.dir + "/err").read()[:300]))
