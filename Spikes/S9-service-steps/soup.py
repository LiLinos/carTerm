#!/usr/bin/env python3
"""soup.py <folder> <number>: random mixtures of what programs send, for core join."""
import os, random, sys
MODES, SAVED = "plain" not in sys.argv, "saved" in sys.argv
out, n = sys.argv[1], int(sys.argv[2]); os.makedirs(out, exist_ok=True)
for k in range(n):
    R = random.Random(k); cols, rows = R.randrange(20, 120), R.randrange(5, 40); b = ""; full = False
    words = ["word", "a longer piece of text", "中文内容", "“引号”", "é", "👩‍💻", "✻", "─" * 9, "x" * 40, "   "]
    for _ in range(R.randrange(100, 700)):
        r = R.random(); c, l = R.randrange(1, cols + 1), R.randrange(1, rows + 1)
        if r < .45: b += R.choice(words)
        elif r < .6: b += "\r\n"
        elif r < .7: b += "\x1b[%sm" % R.choice(["", "1", "2", "7", "31", "42", "38;5;130", "38;2;200;10;99", "48;5;236", "4", "4:3", "27", "22"])
        elif r < .78: b += R.choice(["\x1b[%d;%dH" % (l, c), "\x1b[%dA" % R.randrange(1, 5), "\x1b[%dC" % R.randrange(1, 9), "\r", "\b", "\t", "\x1b[%dG" % c])
        elif r < .86: b += R.choice(["\x1b[K", "\x1b[1K", "\x1b[J", "\x1b[2K", "\x1b[%dX" % R.randrange(1, 9), "\x1b[%dP" % R.randrange(1, 9), "\x1b[%d@" % R.randrange(1, 9), "\x1b[%dL" % R.randrange(1, 4), "\x1b[%dM" % R.randrange(1, 4), "\x1bM", "\x1b[S", "\x1b[T"])
        elif r < .9: t = R.randrange(1, rows); b += "\x1b[%d;%dr" % (t, R.randrange(t + 1, rows + 1)) if R.random() < .5 else "\x1b[r"
        elif r < .95: b += "\x1b[?%d%s" % (R.choice([1, 6, 7, 25, 1000, 1002, 1004, 1006, 2004]), R.choice("hl")) if MODES else ""
        elif r < .96 and MODES: b += R.choice(["\x1b[4h", "\x1b[4l", "\x1b[4l", "\x1b(0", "\x1b(B", "\x1b(B"])
        elif r < .975: full = not full; b += "\x1b[?1049%s" % "lh"[full]
        elif r < .985: b += R.choice(["\x1b7", "\x1b8"]) if SAVED else ""
        else: b += "\x1b]0;title %d\x07" % R.randrange(99)
    open(f"{out}/soup-{k:03}.rec", "wb").write(b"%d %d\n" % (cols, rows) + b.encode())
