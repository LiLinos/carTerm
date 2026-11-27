#!/usr/bin/env python3
"""S4 helper, run inside a tmux pane on the server. Results are printed as one JSON line
between S4BEGIN and S4END so the control-mode client can pick them out of %output."""
import json, os, select, sys, termios, time, tty

def raw():
    old = termios.tcgetattr(0)
    tty.setraw(0)
    return old

def collect(seconds):
    data, end = b"", time.time() + seconds
    while True:
        left = end - time.time()
        if left <= 0: break
        r, _, _ = select.select([0], [], [], left)
        if r: data += os.read(0, 4096)
    return data

def report(obj):
    sys.stdout.write("S4BEGIN" + json.dumps(obj) + "S4END\r\n"); sys.stdout.flush()

mode = sys.argv[1]
if mode == "emit":
    # What a program writes; the question is whether %output carries it untouched.
    out = ("\x1b]7;file://host/tmp/dir\x1b\\" "\x1b]133;A\x07" "\x1b]133;D;0\x07" "\x1b[?2026h" "sync" "\x1b[?2026l"
           "\x1b]9;4;1;40\x07" "\x1b[38;2;10;20;30mrgb\x1b[0m" "\x1b]52;c;aGk=\x07" "\x1b]8;;http://x.test\x1b\\link\x1b]8;;\x1b\\"
           "\x1bPtmux;\x1b\x1b]1337;X=1\x07\x1b\\" "\x1b[>1u" "\x1b[<u" "\x1b[>4;2m" "\x1b[>4;0m" "中文\n")
    sys.stdout.write(out); sys.stdout.flush()
elif mode == "queries":
    qs = {"DA1": "\x1b[c", "DA2": "\x1b[>c", "DA3": "\x1b[=c", "DSR5": "\x1b[5n", "CPR": "\x1b[6n", "XTVERSION": "\x1b[>q",
          "DECRQM2026": "\x1b[?2026$p", "DECRQM2004": "\x1b[?2004$p", "KITTYKBD": "\x1b[?u", "OSC10": "\x1b]10;?\x1b\\",
          "OSC11": "\x1b]11;?\x1b\\", "OSC4": "\x1b]4;1;?\x1b\\", "XTGETTCAP_RGB": "\x1bP+q524742\x1b\\",
          "DECRQSS_SGR": "\x1bP$qm\x1b\\", "XTWINOPS18": "\x1b[18t", "XTWINOPS14": "\x1b[14t", "OSC52Q": "\x1b]52;c;?\x07",
          "XTMODKEYS": "\x1b[?4m", "DECRQM1004": "\x1b[?1004$p"}
    old = raw(); res = {}
    try:
        for k, q in qs.items():
            os.write(1, q.encode()); res[k] = repr(collect(0.35))
    finally:
        termios.tcsetattr(0, termios.TCSADRAIN, old)
    report(res)
elif mode == "keys":
    # keys <seconds> [hex of bytes to write first, e.g. a mode switch]
    old = raw()
    try:
        if len(sys.argv) > 3: os.write(1, bytes.fromhex(sys.argv[3]))
        os.write(1, b"S4READY\r\n")
        data = collect(float(sys.argv[2]))
        if len(sys.argv) > 4: os.write(1, bytes.fromhex(sys.argv[4]))
    finally:
        termios.tcsetattr(0, termios.TCSADRAIN, old)
    report({"got": repr(data)})
elif mode == "flood":
    n = int(sys.argv[2]); line = ("x" * 78 + "\n")
    t = time.time()
    for i in range(n): sys.stdout.write("%07d %s" % (i, line))
    sys.stdout.flush()
    report({"lines": n, "writer_seconds": round(time.time() - t, 3)})
elif mode == "alt":
    sys.stdout.write("\x1b[?1049h\x1b[2J\x1b[5;10Halt screen text\x1b[?1000h\x1b[?1006h\x1b[?2004h\x1b[?1h\x1b=\x1b[?25l\x1b[3;8r\x1b[4h")
    sys.stdout.write("S4READY"); sys.stdout.flush()
    time.sleep(float(sys.argv[2]))
    sys.stdout.write("\x1b[4l\x1b[r\x1b[?25h\x1b[?1l\x1b>\x1b[?2004l\x1b[?1006l\x1b[?1000l\x1b[?1049l"); sys.stdout.flush()
