#!/usr/bin/env python3
"""S4: a minimal tmux control-mode client, to measure what carTerm needs to know before
building tmux integration (technical design §15).

    probe.py <ssh-host> [test ...]        tests: basics passthrough queries keys size flow shared state

Runs `tmux -L carterm-test -C` on the host over plain pipes (no pty), on its own tmux server,
with shells that keep no history. Leaves nothing behind: kill-server and rm of its temp dir.
"""
import json, os, queue, re, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
REMOTE_DIR = "/tmp/carterm-s4"
# Which tmux: S4_TMUX=~/.local/opt/tmux-3.8/bin/tmux tests another version.
TMUX = os.environ.get("S4_TMUX", "tmux")
SHELL = "env HISTFILE=/dev/null bash --noprofile --norc"
OCTAL = re.compile(rb"\\([0-7]{3})")


class Control:
    def __init__(self, host, log_path):
        self.host = host
        self.t0 = time.time()
        self.log = open(log_path, "w", encoding="utf-8", errors="replace")
        self.blocks = queue.Queue()
        self.notes = []                 # (time, line) for everything that is not output or a block
        self.panes = {}                 # "%0" -> bytearray of decoded output
        self.extended = 0               # %extended-output lines seen
        self.reading = threading.Event(); self.reading.set()
        self.bytes_in = 0
        self.p = subprocess.Popen(
            ["ssh", "-o", "BatchMode=yes", host,
             f"{TMUX} -L carterm-test -C new-session -s spike -x 100 -y 30 '{SHELL}'"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        threading.Thread(target=self._read, daemon=True).start()
        self.first = self.blocks.get(timeout=15)

    def _read(self):
        fd, buf, block = self.p.stdout.fileno(), b"", None
        while True:
            self.reading.wait()
            chunk = os.read(fd, 1 << 16)
            if not chunk:
                self.notes.append((time.time() - self.t0, "<EOF>")); return
            self.bytes_in += len(chunk)
            buf += chunk
            lines = buf.split(b"\n"); buf = lines.pop()
            for line in lines:
                now = time.time() - self.t0
                if block is not None and not line.startswith((b"%end ", b"%error ")):
                    block.append(line.decode("utf-8", "replace")); continue
                if line.startswith(b"%output "):
                    _, pane, data = line.split(b" ", 2)
                    self.panes.setdefault(pane.decode(), bytearray()).extend(OCTAL.sub(lambda m: bytes([int(m.group(1), 8)]), data))
                    continue
                if line.startswith(b"%extended-output "):
                    head, data = line.split(b" : ", 1)
                    pane = head.split(b" ")[1].decode()
                    self.extended += 1
                    self.panes.setdefault(pane, bytearray()).extend(OCTAL.sub(lambda m: bytes([int(m.group(1), 8)]), data))
                    continue
                text = line.decode("utf-8", "replace")
                self.log.write(f"{now:9.3f} {text[:300]}\n")
                if text.startswith("%begin "):
                    block = []
                elif text.startswith(("%end ", "%error ")):
                    self.blocks.put((text.startswith("%end "), block or [])); block = None
                else:
                    self.notes.append((now, text))

    def cmd(self, text, timeout=20):
        self.log.write(f"{time.time() - self.t0:9.3f} > {text[:300]}\n")
        self.p.stdin.write(text.encode() + b"\n"); self.p.stdin.flush()
        return self.blocks.get(timeout=timeout)

    def ok(self, text, timeout=20):
        good, lines = self.cmd(text, timeout)
        return ("" if good else "ERROR: ") + " | ".join(lines)

    def type(self, pane, line):
        assert "'" not in line
        self.cmd(f"send-keys -t {pane} -l '{line}'"); self.cmd(f"send-keys -t {pane} Enter")

    def wait(self, pane, needle, timeout=15, start=0):
        end = time.time() + timeout
        while time.time() < end:
            i = self.panes.get(pane, b"").find(needle, start)
            if i >= 0: return i
            time.sleep(0.01)
        return -1

    def result(self, pane, start=0, timeout=30):
        """The JSON a helper printed between S4BEGIN{ and S4END (not the echoed command line)."""
        i = self.wait(pane, b"S4BEGIN{", timeout, start)
        j = self.wait(pane, b"S4END", timeout, max(i, 0)) if i >= 0 else -1
        if j < 0: return None
        return json.loads(bytes(self.panes[pane][i + 7:j]))

    def mark(self, pane): return len(self.panes.get(pane, b""))

    def notes_since(self, t): return [n for (at, n) in self.notes if at >= t]

    def now(self): return time.time() - self.t0


def say(*a):
    print(*a); sys.stdout.flush()


def layout_checksum(layout):
    """tmux layout_checksum(): 16-bit rotate right, then add each character."""
    c = 0
    for ch in layout.encode():
        c = ((c >> 1) + ((c & 1) << 15) + ch) & 0xffff
    return "%04x" % c


def t_basics(c):
    say("== basics")
    say("first block:", c.first)
    say("notifications at start:", [n for _, n in c.notes])
    say("version/client:", c.ok('display-message -p "#{version} | #{client_name} | #{client_flags} | #{client_termname} | #{client_control_mode}"'))
    say("windows:", c.ok('list-windows -F "#{window_id} #{window_width}x#{window_height} #{window_layout} [#{window_flags}]"'))
    say("panes:", c.ok('list-panes -a -F "#{pane_id} #{pane_tty} #{pane_current_command} #{pane_current_path} #{pane_width}x#{pane_height}"'))
    say("options:", c.ok('display-message -p "default-terminal=#{default-terminal} window-size=#{window-size} aggressive-resize=#{aggressive-resize} history-limit=#{history-limit} mouse=#{mouse} focus-events=#{focus-events} extended-keys=#{extended-keys} escape-time=#{escape-time}"'))
    m = c.mark("%0"); c.type("%0", "echo TERM=$TERM; stty size")
    c.wait("%0", b"\n", 5, c.wait("%0", b"TERM=", 5, m + 30)); time.sleep(0.3)
    say("pane says:", bytes(c.panes["%0"][m:]).decode("utf-8", "replace").replace("\r\n", " / "))


def t_passthrough(c):
    say("== passthrough: does %output carry the program's bytes untouched?")
    m = c.mark("%0"); c.type("%0", f"python3 {REMOTE_DIR}/t.py emit")
    c.wait("%0", "中文".encode(), 10, m); time.sleep(0.3)
    got = bytes(c.panes["%0"][m:])
    say("raw:", repr(got[got.find(b"emit") + 4:]))
    for name, seq in [("OSC 7", b"\x1b]7;file://host/tmp/dir\x1b\\"), ("OSC 133 A", b"\x1b]133;A\x07"), ("OSC 133 D", b"\x1b]133;D;0\x07"),
                      ("sync on 2026h", b"\x1b[?2026h"), ("sync off 2026l", b"\x1b[?2026l"), ("OSC 9;4 progress", b"\x1b]9;4;1;40\x07"),
                      ("24-bit SGR", b"\x1b[38;2;10;20;30m"), ("OSC 52", b"\x1b]52;c;aGk=\x07"), ("OSC 8 link", b"\x1b]8;;http://x.test\x1b\\"),
                      ("DCS tmux passthrough", b"\x1bPtmux;\x1b\x1b]1337;X=1\x07\x1b\\"), ("kitty kbd push", b"\x1b[>1u"), ("kitty kbd pop", b"\x1b[<u"),
                      ("modifyOtherKeys 2", b"\x1b[>4;2m"), ("UTF-8", "中文".encode())]:
        say(f"  {name:22} {'intact' if seq in got else 'MISSING'}")


def t_queries(c):
    say("== queries: what tmux itself answers to a program in a pane (this client answers nothing)")
    m = c.mark("%0"); c.type("%0", f"python3 {REMOTE_DIR}/t.py queries")
    r = c.result("%0", m, 30)
    for k, v in (r or {}).items(): say(f"  {k:14} {v}")
    time.sleep(0.3)
    # The queries reach this client too: a real terminal fed with %output would answer them again.
    got = bytes(c.panes["%0"][m:])
    say("  queries visible in %output:", all(q in got for q in [b"\x1b[c", b"\x1b[6n", b"\x1b]11;?"]))


def t_keys(c):
    say("== keys")
    def run(args, sends, label):
        m = c.mark("%0"); c.type("%0", f"python3 {REMOTE_DIR}/t.py keys {args}")
        if c.wait("%0", b"S4READY\r", 10, m) < 0: say("  helper did not start"); return
        errs = [e for e in (c.ok(s) for s in sends) if e]
        r = c.result("%0", m, 15)
        say(f"  {label}: {r['got'] if r else None}" + (f"   errors: {errs}" if errs else ""))
    P = "send-keys -t %0"
    run("2.5", [f"{P} -H e4 b8 ad e6 96 87"], "-H UTF-8 中文")
    run("2.5", [f"{P} -H 1b 5b 31 33 3b 32 75"], "-H kitty Shift+Enter (CSI 13;2u)")
    run("2.5", [f"{P} -H 1b 5b 48", f"{P} -H 7c", f"{P} Home", f"{P} -H 7c", f"{P} End", f"{P} -H 7c", f"{P} Up", f"{P} -H 7c", f"{P} F5", f"{P} -H 7c", f"{P} S-Up", f"{P} -H 7c", f"{P} C-Left", f"{P} -H 7c", f"{P} BSpace", f"{P} -H 7c", f"{P} Escape"],
        "hex xterm Home | named Home | End | Up | F5 | S-Up | C-Left | BSpace | Escape")
    run("2.5 1b5b3f31681b3d 1b5b3f316c1b3e", [f"{P} Up", f"{P} -H 7c", f"{P} Home", f"{P} -H 7c", f"{P} -H 1b 4f 41"],
        "application cursor keys on: named Up | named Home | hex ESC O A")
    run("2.5", [f"{P} 0x41 0x1b 0x5b 0x42"], "legacy 0x form")
    run("2.5", [f"{P} -l 'lit;eral $x ~ #{{pane_id}} \\\\ end'"], "-l literal")
    run("2.5 1b5b3f3230303468 1b5b3f323030346c", [f"{P} -H 1b 5b 32 30 30 7e 61 0d 62 1b 5b 32 30 31 7e"], "bracketed paste bytes via -H")
    run("2.5", [f"{P} -H 1b 5b 49", f"{P} -H 7c", f"{P} -H 1b 5b 3c 30 3b 35 3b 35 4d"], "focus-in bytes | SGR mouse press bytes")
    for n in (4000, 16000, 60000, 250000):
        m = c.mark("%0"); c.type("%0", f"python3 {REMOTE_DIR}/t.py keys 4")
        c.wait("%0", b"S4READY\r", 10, m)
        t = time.time(); e = c.ok(f"{P} -l '{'a' * n}'", 30); dt = time.time() - t
        r = c.result("%0", m, 20)
        say(f"  one send-keys -l of {n} bytes: received {len(eval(r['got'])) if r else None} in {dt * 1000:.0f} ms {e[:80]}")
    for n in (2000, 20000):
        m = c.mark("%0"); c.type("%0", f"python3 {REMOTE_DIR}/t.py keys 4")
        c.wait("%0", b"S4READY\r", 10, m)
        t = time.time(); e = c.ok(f"{P} -H " + " ".join(["e4", "b8", "ad"] * (n // 3)), 30); dt = time.time() - t
        r = c.result("%0", m, 20)
        say(f"  one send-keys -H of {n // 3 * 3} bytes: received {len(eval(r['got'])) if r else None} in {dt * 1000:.0f} ms {e[:80]}")
    # Round trip of one key through the shell's echo.
    lat = []
    for i in range(30):
        m = c.mark("%0"); t = time.time()
        c.p.stdin.write(b"send-keys -t %0 -H 78\n"); c.p.stdin.flush()
        if c.wait("%0", b"x", 5, m) >= 0: lat.append((time.time() - t) * 1000)
        c.blocks.get(timeout=5); time.sleep(0.05)
    lat.sort()
    say(f"  key echo round trip over {len(lat)} keys: median {lat[len(lat) // 2]:.1f} ms, min {lat[0]:.1f}, max {lat[-1]:.1f}")
    c.cmd(f"{P} C-u")


def t_size(c):
    say("== size")
    W = 'list-windows -F "#{window_id} #{window_width}x#{window_height} #{window_layout}"'
    t = c.now(); say("refresh-client -C 120x40:", c.ok("refresh-client -C 120x40") or "ok"); time.sleep(0.3)
    say("  windows:", c.ok(W)); say("  notes:", c.notes_since(t))
    t = c.now(); say("new-window:", c.ok(f"new-window -d -P -F '#{{window_id}} #{{pane_id}}' '{SHELL}'")); time.sleep(0.3)
    say("  notes:", c.notes_since(t))
    say("refresh-client -C @1:90x25 (per-window, tmux 3.4?):", c.ok("refresh-client -C @1:90x25") or "ok"); time.sleep(0.2)
    say("  windows:", c.ok(W))
    t = c.now(); say("resize-window -t @1 -x 90 -y 25:", c.ok("resize-window -t @1 -x 90 -y 25") or "ok"); time.sleep(0.3)
    say("  windows:", c.ok(W)); say("  notes:", c.notes_since(t))
    say("  window-size of @1 / @0:", c.ok("show-options -w -t @1 window-size"), "/", c.ok("show-options -w -t @0 window-size"), "/ global", c.ok("show-options -g window-size"))
    say("refresh-client -C 110x35 afterwards:", c.ok("refresh-client -C 110x35") or "ok"); time.sleep(0.3)
    say("  windows:", c.ok(W))
    say("resize-window -t @0 -x 70 -y 20 (current window too):", c.ok("resize-window -t @0 -x 70 -y 20") or "ok"); time.sleep(0.3)
    say("  windows:", c.ok(W))
    m = c.mark("%0"); c.type("%0", "stty size"); time.sleep(0.5)
    say("  pane %0 stty size:", bytes(c.panes["%0"][m:]).decode("utf-8", "replace").replace("\r\n", " / "))
    t = c.now(); say("split-window -h in @0:", c.ok(f"split-window -h -t %0 -P -F '#{{pane_id}}' '{SHELL}'")); time.sleep(0.3)
    say("  notes:", c.notes_since(t)); say("  windows:", c.ok(W))
    t = c.now(); say("resize-pane -t %0 -x 20:", c.ok("resize-pane -t %0 -x 20") or "ok"); time.sleep(0.3)
    say("  notes:", c.notes_since(t))
    want = "70x20,0,0{40x20,0,0,0,29x20,41,0,2}"
    say("select-layout with a layout string:", c.ok(f"select-layout -t @0 '{layout_checksum(want)},{want}'") or "ok"); time.sleep(0.3)
    say("  windows:", c.ok(W))
    t = c.now(); say("split-window -v:", c.ok(f"split-window -v -t %0 -P -F '#{{pane_id}}' '{SHELL}'")); time.sleep(0.3)
    say("  windows:", c.ok(W))
    say("  panes:", c.ok('list-panes -t @0 -F "#{pane_id} #{pane_left},#{pane_top} #{pane_width}x#{pane_height} active=#{pane_active}"'))
    t = c.now(); c.ok("select-pane -t %0"); c.ok("select-window -t @1"); c.ok("select-window -t @0"); time.sleep(0.3)
    say("  select-pane / select-window notes:", c.notes_since(t))
    t = c.now(); c.ok("rename-window -t @1 renamed"); c.ok("kill-pane -t %2"); time.sleep(0.3)
    say("  rename / kill-pane notes:", c.notes_since(t))
    for p in c.ok('list-panes -t @0 -F "#{pane_id}"').split(" | "):
        if p != "%0": c.ok(f"kill-pane -t {p}")
    t = c.now(); c.ok("kill-window -t @1"); time.sleep(0.3)
    say("  kill-window notes:", c.notes_since(t))
    c.ok("resize-window -t @0 -x 100 -y 30")


def t_flow(c, host):
    say("== flow")
    n = 200000
    t = time.time()
    out = subprocess.run(["ssh", "-o", "BatchMode=yes", host, f"python3 {REMOTE_DIR}/t.py flood {n}"], capture_output=True).stdout
    direct = time.time() - t
    say(f"direct ssh pipe: {len(out) / 1e6:.1f} MB in {direct:.2f} s")
    m, b0, t = c.mark("%0"), c.bytes_in, time.time()
    c.type("%0", f"python3 {REMOTE_DIR}/t.py flood {n}")
    r = c.result("%0", m + 60, 180)
    dt = time.time() - t
    say(f"control mode: {(c.mark('%0') - m) / 1e6:.1f} MB of pane output ({(c.bytes_in - b0) / 1e6:.1f} MB on the wire) in {dt:.2f} s; helper says {r}")
    say("history after flood:", c.ok('display-message -p -t %0 "#{history_size} of #{history_limit} lines"'))
    for lines in (2000, 50000):
        t = time.time(); good, got = c.cmd(f"capture-pane -p -e -q -J -t %0 -S -{lines}", 60)
        say(f"capture-pane of {len(got)} lines: {sum(len(x) for x in got) / 1e6:.2f} MB in {(time.time() - t) * 1000:.0f} ms")
    c.ok("clear-history -t %0")

    say("slow client without pause-after: stop reading for 8 s during a flood")
    m, t0 = c.mark("%0"), c.now()
    c.type("%0", f"python3 {REMOTE_DIR}/t.py flood 400000")
    time.sleep(0.5); c.reading.clear(); time.sleep(8); c.reading.set()
    r = c.result("%0", m + 60, 180)
    say(f"  finished: {r}, alive={c.p.poll() is None}, notes: {[x for x in c.notes_since(t0) if not x.startswith('%layout')][:6]}")
    if c.p.poll() is not None: return

    say("pause-after=1:", c.ok("refresh-client -f pause-after=1") or "ok")
    say("  client flags:", c.ok('display-message -p "#{client_flags}"'))
    m, t0, e0 = c.mark("%0"), c.now(), c.extended
    c.type("%0", f"python3 {REMOTE_DIR}/t.py flood 400000")
    time.sleep(0.5); c.reading.clear(); time.sleep(8); c.reading.set()
    time.sleep(3)
    notes = c.notes_since(t0)
    say(f"  after an 8 s stall: notes {notes[:6]}, %extended-output lines so far {c.extended - e0}, pane bytes {(c.mark('%0') - m) / 1e6:.1f} MB")
    if any(x.startswith("%pause") for x in notes):
        got_before = c.mark("%0")
        say("  pane_paused / capture while paused:", c.ok('display-message -p -t %0 "paused=#{pane_paused}"'), "| screen rows:", len(c.cmd("capture-pane -p -t %0")[1]))
        say("  continue:", c.ok("refresh-client -A '%0:continue'") or "ok")
        r = c.result("%0", m + 60, 120)
        say(f"  after continue: helper says {r}; bytes that arrived after continue {(c.mark('%0') - got_before) / 1e6:.2f} MB; notes {c.notes_since(t0)[:8]}")
        say(f"  bytes of the flood that reached this client in total: {(c.mark('%0') - m) / 1e6:.1f} of 34.4 MB (the gap is what pause skipped)")
    else:
        r = c.result("%0", m + 60, 120); say("  no %pause seen; helper says", r)
    say("  pause-after off:", c.ok("refresh-client -f pause-after=0") or "ok", "| flags:", c.ok('display-message -p "#{client_flags}"'))
    c.ok("clear-history -t %0")


def t_shared(c, host):
    say("== shared: a second, ordinary client is attached to the same session while this one stalls")
    other = subprocess.Popen(["ssh", "-tt", "-o", "BatchMode=yes", host, f"{TMUX} -L carterm-test attach -t spike"],
                             stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    say("  clients:", c.ok('list-clients -F "#{client_name} #{client_termname} #{client_width}x#{client_height} [#{client_flags}]"'))
    say("  window size now:", c.ok('list-windows -F "#{window_id} #{window_width}x#{window_height}"'))
    say("  pause-after=1:", c.ok("refresh-client -f pause-after=1") or "ok")
    m, t0 = c.mark("%0"), c.now()
    c.type("%0", f"python3 {REMOTE_DIR}/t.py flood 400000")
    time.sleep(0.5); c.reading.clear(); time.sleep(8); c.reading.set(); time.sleep(4)
    notes = c.notes_since(t0)
    say(f"  after an 8 s stall: notes {[x for x in notes if not x.startswith('%window-renamed')][:6]}, pane bytes {(c.mark('%0') - m) / 1e6:.1f} of 34.4 MB")
    if any(x.startswith("%pause") for x in notes):
        before = c.mark("%0")
        say("  while paused: pane_paused via list-panes:", c.ok('list-panes -t %0 -F "#{pane_id} cursor=#{cursor_x},#{cursor_y} history=#{history_size}"'))
        say("  continue:", c.ok("refresh-client -A '%0:continue'") or "ok"); time.sleep(1.5)
        say(f"  after continue: notes {[x for x in c.notes_since(t0) if not x.startswith('%window-renamed')][:6]}; new bytes {(c.mark('%0') - before) / 1e6:.2f} MB")
        tail = bytes(c.panes['%0'][-120:])
        say("  the stream resumes with:", repr(bytes(c.panes['%0'][before:before + 60])), "... ends with:", repr(tail[-50:]))
    c.ok("refresh-client -f pause-after=0")
    other.stdin.close(); other.terminate(); other.wait(timeout=5)
    time.sleep(0.5)
    say("  clients after the other left:", c.ok('list-clients -F "#{client_name}"'))
    c.ok("clear-history -t %0")


def sequences(data):
    """The escape sequences in a byte stream, text between them dropped: counts by kind."""
    seen = {}
    for m in re.finditer(rb"\x1b(?:\[([<-?]?)([0-9;:]*)([ -/]*[@-~])|\]([0-9]+)[;\x07\x1b]|P([ -~]{0,12})|([@-Z\\^_=>78]))", data):
        if m.group(3):
            pre, args, fin = m.group(1).decode(), m.group(2).decode(), m.group(3).decode()
            key = f"CSI {pre}{args}{fin}" if pre or fin in "hlupqctn" or fin.startswith((" ", "$")) else f"CSI …{fin}"
        elif m.group(4): key = f"OSC {m.group(4).decode()}"
        elif m.group(5) is not None: key = f"DCS {m.group(5).decode()!r}"
        else: key = f"ESC {m.group(6).decode()}"
        seen[key] = seen.get(key, 0) + 1
    return seen


def t_claude(c, path, keep):
    """Start Claude Code in the pane, record which terminal modes and queries it sends, try
    Shift+Enter two ways, and leave with Ctrl+C twice. No prompt is ever submitted. Screens go
    to `keep` (outside the repository: they show account details)."""
    say("== claude code inside the pane")
    m = c.mark("%0"); c.type("%0", f"cd; {path}"); time.sleep(10)
    start = bytes(c.panes["%0"][m:])
    seen = sequences(start)
    say(f"  first 10 s: {len(start)} bytes")
    say("  modes and queries:", {k: v for k, v in sorted(seen.items()) if not k.startswith("CSI …")})
    say("  other CSI finals:", sorted(k[5:] for k in seen if k.startswith("CSI …")))
    def screen(name):
        good, lines = c.cmd("capture-pane -p -J -t %0")
        open(os.path.join(keep, name), "w").write("\n".join(lines))
        return lines
    lines = screen("claude-start.txt")
    say("  screen rows with text:", sum(1 for x in lines if x.strip()), "| trust question:", any("trust" in x.lower() for x in lines))
    P = "send-keys -t %0"
    for label, between in [("kitty CSI 13;2u", "1b 5b 31 33 3b 32 75"), ("ESC CR", "1b 0d"), ("modifyOtherKeys CSI 27;2;13~", "1b 5b 32 37 3b 32 3b 31 33 7e"), ("backslash CR", "5c 0d")]:
        m = c.mark("%0")
        c.ok(f"{P} -H 71 71 61"); time.sleep(0.3); c.ok(f"{P} -H {between}"); time.sleep(0.3); c.ok(f"{P} -H 71 71 62"); time.sleep(1.0)
        lines = screen(f"claude-{label.split()[0]}.txt")
        a = [i for i, x in enumerate(lines) if "qqa" in x]; b = [i for i, x in enumerate(lines) if "qqb" in x]
        verdict = "new line" if a and b and b[-1] > a[-1] else ("same line: " + repr(lines[a[-1]].strip()[:40]) if a else "not found")
        say(f"  Shift+Enter as {label}: {verdict}")
        c.ok(f"{P} -H 03"); time.sleep(0.8)          # Ctrl+C clears the input box
    c.ok(f"{P} -H 03"); time.sleep(0.4); c.ok(f"{P} -H 03"); time.sleep(2.5)
    say("  after leaving, foreground:", c.ok('display-message -p -t %0 "#{pane_current_command}"'))
    end = sequences(bytes(c.panes["%0"][m:]))
    say("  sequences on exit:", {k: v for k, v in sorted(end.items()) if not k.startswith("CSI …")})


def t_state(c):
    say("== state: what a client attaching later can learn about a pane")
    c.type("%0", 'clear; seq 1 60; printf "col\\tumn \\033[1;31mred\\033[0m 中文\\n"'); time.sleep(0.8)
    m = c.mark("%0"); c.type("%0", f"python3 {REMOTE_DIR}/t.py alt 5")
    c.wait("%0", b"S4READY", 10, m + 30); time.sleep(0.2)
    names = ["cursor_x", "cursor_y", "alternate_on", "alternate_saved_x", "alternate_saved_y", "cursor_flag", "insert_flag", "keypad_cursor_flag",
             "keypad_flag", "wrap_flag", "origin_flag", "mouse_standard_flag", "mouse_button_flag", "mouse_any_flag", "mouse_all_flag",
             "mouse_utf8_flag", "mouse_sgr_flag", "scroll_region_upper", "scroll_region_lower", "pane_tabs", "history_size", "pane_in_mode",
             "pane_width", "pane_height", "pane_current_command", "pane_title", "pane_path", "cursor_character", "pane_bracket_paste"]
    r = c.ok("list-panes -t %0 -F '" + " ".join(f"{n}=#{{{n}}}" for n in names) + "'")
    say("  while in the alternate screen with mouse, bracketed paste, DECCKM, hidden cursor, region 3-8, insert mode:")
    say("  ", r)
    say("  capture (alternate screen, visible):", [x for x in c.cmd("capture-pane -p -e -q -J -t %0")[1] if x.strip()])
    good, saved = c.cmd("capture-pane -p -e -q -J -a -t %0 -S -5")
    say(f"  capture -a (the saved normal screen) ok={good}: last lines {saved[-4:] if good else saved}")
    say("  capture -P -C (pending bytes):", c.cmd("capture-pane -p -P -C -t %0")[1])
    time.sleep(5.5)
    say("  back on the normal screen:", c.ok("list-panes -t %0 -F 'alternate_on=#{alternate_on} cursor=#{cursor_x},#{cursor_y} history=#{history_size}'"))
    good, hist = c.cmd("capture-pane -p -e -q -J -t %0 -S - -E -")
    say(f"  full history capture: {len(hist)} lines; the styled line: {[x for x in hist if 'red' in x][:1]}")
    good, hist = c.cmd("capture-pane -p -e -q -J -N -t %0 -S -3")
    say(f"  with -N (keep trailing spaces) ok={good}")
    say("  subscriptions (refresh-client -B, tmux 3.2):", c.ok("refresh-client -B 's4:%*:#{pane_current_path} #{pane_current_command}'") or "ok")
    t = c.now(); c.type("%0", "cd /tmp && sleep 1.5"); time.sleep(3.5)
    say("  notes after cd and sleep:", [x for x in c.notes_since(t)])
    c.ok("refresh-client -B s4"); c.type("%0", "cd")


def main():
    host = sys.argv[1]
    tests = sys.argv[2:] or ["basics", "passthrough", "queries", "keys", "size", "flow", "shared", "state"]
    os.makedirs(os.path.join(HERE, "results"), exist_ok=True)
    subprocess.run(["ssh", "-o", "BatchMode=yes", host, f"mkdir -p {REMOTE_DIR} && cat > {REMOTE_DIR}/t.py"],
                   stdin=open(os.path.join(HERE, "server", "t.py"), "rb"), check=True)
    c = Control(host, os.path.join(HERE, "results", "protocol.log"))
    try:
        c.ok(f"set-option -g default-command '{SHELL}'")
        time.sleep(0.5)
        for t in tests:
            {"basics": t_basics, "passthrough": t_passthrough, "queries": t_queries, "keys": t_keys, "size": t_size,
             "flow": lambda c: t_flow(c, host), "state": t_state, "shared": lambda c: t_shared(c, host),
             "claude": lambda c: t_claude(c, os.environ.get("S4_CLAUDE", "claude"), os.environ.get("S4_KEEP", "/tmp"))}[t](c)
    finally:
        try:
            c.p.stdin.write(b"kill-server\n"); c.p.stdin.flush(); c.p.wait(timeout=5)
        except Exception as e:
            say("kill-server:", e)
        say("ssh exit:", c.p.poll(), "stderr:", c.p.stderr.read().decode()[-300:] if c.p.poll() is not None else "")
        say("last notes:", [n for _, n in c.notes[-3:]])
        r = subprocess.run(["ssh", "-o", "BatchMode=yes", host,
                            f"{TMUX} -L carterm-test kill-server 2>/dev/null; rm -rf {REMOTE_DIR}; rm -f /tmp/tmux-$(id -u)/carterm-test; "
                            f"ls -d {REMOTE_DIR} /tmp/tmux-$(id -u)/carterm-test 2>&1 | sed 's/^/  /'; ps -eo pid,args | grep '[t]mux -L carterm-test -C' | sed 's/^/  left: /'"],
                           capture_output=True, text=True)
        say("cleanup check:\n" + r.stdout.rstrip())


if __name__ == "__main__":
    main()
