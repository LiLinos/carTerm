#!/usr/bin/env python3
"""R7 probe: keystroke-like round trips through the ControlMaster while it is busy.

Opens a mux session running `cat`, writes one byte every 100 ms and times the echo.
Usage: echo-latency.py <host> <seconds> [label]
"""
import os, select, statistics, subprocess, sys, time

host, seconds = sys.argv[1], float(sys.argv[2])
label = sys.argv[3] if len(sys.argv) > 3 else ""
cm = os.path.expanduser("~/.carterm/cm/%C")
p = subprocess.Popen(
    ["/usr/bin/ssh", "-o", "ControlMaster=no", "-o", f"ControlPath={cm}", "-o", "BatchMode=yes",
     "-o", "ProxyCommand=/usr/bin/false", "-T", host, "stty -echo 2>/dev/null; exec cat"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
time.sleep(0.5)
samples = []
end = time.time() + seconds
while time.time() < end:
    t0 = time.perf_counter()
    p.stdin.write(b"x")
    r, _, _ = select.select([p.stdout], [], [], 5)
    if not r:
        samples.append(5000.0)
        continue
    p.stdout.read(1)
    samples.append((time.perf_counter() - t0) * 1000)
    time.sleep(0.1)
p.kill()
s = sorted(samples)
pct = lambda q: s[min(len(s) - 1, int(q * len(s)))]
print(f"LATENCY {label:10} n={len(s):4d}  p50={statistics.median(s):6.1f} ms  p95={pct(0.95):6.1f} ms  max={s[-1]:6.1f} ms")
