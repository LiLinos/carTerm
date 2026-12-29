#!/usr/bin/env python3
"""Streams for the tmux parser: those of TmuxTests.swift, then random ones cut in random places."""
import random, sys
E = [["%begin 1795762614 307 0\n%end 1795762614 307 0\n%window-add @0\n%sessions-changed\n%session-changed $0 spike\n"],
     ["%begin 1 313 1\n@0 100x30\n@1 90x25\n%end 1 313 1\n%begin 2 314 1\ncan't find pane: %99\n%error 2 314 1\n"],
     ["%begin 5 400 1\n%output %0 hello\n%end 5 399 1\n%layout-change @0 x\n%end 5 400 1\n%pause %3\n"],
     ["%output %12 a\\033[1mb\\134c\\015\\012", b"\xe4\xb8", b"\xad\n%out", "put %0 \\\n"],
     ["%extended-output %7 1234 : x : y\\012\n"],
     ["%layout-change @0 aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2} aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2} *\n%window-renamed @1 my window\n%window-pane-changed @0 %2\n%session-window-changed $0 @1\n%unlinked-window-close @1\n%subscription-changed s4 $0 @0 1 %0 : /tmp sleep\n%session-renamed work\n%exit detached\n%exit\n"],
     ["%layout-change @0 8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1} b25e,80x24,0,0,1 *Z\n"], ["%pause %1\r\n"]]
R = random.Random(8)
words = ["work", "工作 区", "", "a  b", "it's", "%end", "é", "🙂 x", "\t", ": ", " : ", "中"]
def w(): return R.choice(words)
def num(): return str(R.choice([0, 1, 7, 12, 4096]))
def data():
    o = b""
    for _ in range(R.randrange(12)):
        o += R.choice([b"\\033[1m", b"\\134", b"\\", b"\\12", b"\\777", b"\\400", b"abc", b" : ", "中文".encode(), b"\xe4\xb8", b"\xff", b"\\015\\012", b"%", b"\\08"])
    return o
def line():
    k = R.randrange(22); n = num
    s = [lambda: "%output %" + n() + " ", lambda: "%extended-output %" + n() + " " + n() + " : ", lambda: "%extended-output %" + n() + " " + n() + " ", lambda: "%output %x ", lambda: "%output %" + n(),
         lambda: f"%layout-change @{n()} b25e,80x24,0,0,1", lambda: f"%layout-change @{n()} a b {w()}", lambda: "%layout-change x a", lambda: "%window-add @1",
         lambda: f"%window-renamed @{n()} {w()}", lambda: f"%window-renamed @{n()}", lambda: f"%window-pane-changed @{n()} %{n()}", lambda: f"%window-pane-changed @{n()} {n()}",
         lambda: f"%session-window-changed $0 @{n()}", lambda: f"%session-changed ${n()} {w()}", lambda: f"%session-renamed {w()}", lambda: f"%pause %{n()}{R.choice(['', ' x', 'x'])}",
         lambda: f"%subscription-changed {w()} $0 @0 1 %{n()} : {w()}", lambda: f"%subscription-changed {w()} $0 @0 - - : {w()}", lambda: f"%exit{R.choice(['', ' ', ' ' + w()])}",
         lambda: "%" + w(), lambda: w()][k]().encode()
    if k < 5: s += data()
    elif R.random() < .15: s += R.choice([b"\xff", b"\xe4\xb8", b"\xf0\x9f", b"\xc0\xaf", b"\xed\xa0\x80"]) + b"z"
    return s
def stream():
    o = []
    for _ in range(R.randrange(1, 14)):
        if R.random() < .25:
            n = num(); o.append(f"%begin 17 {n}{R.choice([' 1', ' 0', '', ' x', ' 3'])}".encode())
            o += [R.choice([line(), b"%end 17 99", b"%end", b"%end  " + n.encode(), "中".encode()]) for _ in range(R.randrange(4))]
            if R.random() < .93: o.append(f"{R.choice(['%end', '%error'])} 17 {n} 1".encode())
        else: o.append(line())
    return b"".join(l + R.choice([b"\n"] * 6 + [b"\r\n"]) for l in o)
for c in E:
    for x in c: print((x.encode() if isinstance(x, str) else x).hex())
    print()
for _ in range(600):
    s = stream()
    while s:
        n = R.choice([1, 2, 3, 7, 30, 200, 4000]); print(s[:n].hex()); s = s[n:]
    print()
