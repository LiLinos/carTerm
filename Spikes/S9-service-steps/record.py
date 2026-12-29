#!/usr/bin/env python3
"""record.py <folder>: what real programs write to a terminal, with keys pressed and the size as
given. Own HOME, own tmux server; nothing of the user's is read but this repository."""
import fcntl, os, pty, select, signal, struct, sys, termios, time
out = os.path.abspath(sys.argv[1]); os.makedirs(out + "/home", exist_ok=True); REPO = os.path.abspath(os.path.dirname(__file__) + "/../.."); W, H = 100, 30
ONLY = sys.argv[2:]
def record(name, cmd, keys=(), wait=1.0, cols=W, rows=H):
    if ONLY and name not in ONLY: return
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(REPO); e = {"HOME": out + "/home", "PATH": os.environ["PATH"], "TERM": "xterm-256color", "COLORTERM": "truecolor", "LANG": "zh_CN.UTF-8", "CLICOLOR_FORCE": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
        time.sleep(.2); os.execvpe("/bin/sh", ["sh", "-c", cmd], e)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0)); b = b""; keys = list(keys); quiet = time.time()
    end = time.time() + 20
    while time.time() < end:
        if select.select([fd], [], [], .05)[0]:
            try: d = os.read(fd, 65536)
            except OSError: break
            if not d: break
            b += d; quiet = time.time()
            if len(b) > 3_000_000: break
        elif time.time() - quiet > wait:
            if not keys: break
            os.write(fd, keys.pop(0).encode()); quiet = time.time() - wait + .25
    try: os.kill(pid, signal.SIGHUP)
    except ProcessLookupError: pass
    open(f"{out}/{name}.rec", "wb").write(b"%d %d\n" % (cols, rows) + b); print(f"{name}: {len(b)} bytes")
record("ls", "ls -laRG App docs Scripts | head -4000")
record("git-log", "git log -p --color=always -12 -- docs | head -6000")
record("chinese", "cat docs/technical-design.md | head -400", cols=61)
record("less", "less docs/technical-design.md", [" ", " ", "/后台\r", "n", "n", "G", "g", "j", "j", "q"])
record("vim", "echo before; vim -n -N -u NONE -i NONE -c 'syntax on | set number mouse=a' App/Resources/web/app.js", ["\x06", "\x06", "50Gdd", "ihello 中文\x1b", ":split\r", "\x17w", "G", "u", ":set list\r"])
record("vim-left", "ls -laG App; vim -n -N -u NONE -i NONE App/Resources/web/app.js; echo after; ls -laG docs", ["\x06", ":q!\r"])
record("top", "top -l 3 -s 1 -n 20", wait=2)
record("top-screen", "top -s 1 -n 20", ["", "", "q"], wait=.6)
record("zsh", "zsh -f", ["PROMPT='%F{blue}%~%f %# '\r", "ls -laG App\r", "for i in {1..300}; do echo $i $RANDOM; done\r", "echo a long command that will wrap around the end of the line because it is long, 而且还有中文在里面\r", "clear\r", "ls\r"])
record("tmux", f"tmux -L s9rec -f /dev/null new 'sh -c \"ls -laRG App | head -300; exec sh\"' \\; split -h \\; split -v \\; set status-right ''", ["ls -laG docs\r", "seq 1 500\r", "\x02o", "echo 中文 here\r", "\x02z", "seq 1 60\r", "\x02z", "\x02["], wait=.8)
os.system("tmux -L s9rec kill-server 2>/dev/null")
AGENT = r"""import sys,time
w=sys.stdout.write
w("\x1b[?2004h\x1b[?1004h\x1b[>1u\x1b[?25l")
body=["\x1b[1m● \x1b[22m第 %d 行：修改 src/module/file_%d.swift，把后台里的终端内核接上，a line of an answer long enough to wrap in a narrow window\x1b[0m"%(i,i%7) for i in range(120)]
n=0
for i,l in enumerate(body):
    if n: w("\x1b[%dA\r\x1b[J"%n)
    w(l+"\r\n"); box=["\x1b[2m%s\x1b[0m"%("─"*98),"\x1b[38;2;215;119;87m✻ Thinking… (%ds)\x1b[0m"%i,"> \x1b[7m \x1b[0m","\x1b[2m%s\x1b[0m"%("─"*98)]
    w("\r\n".join(box)+"\r\n"); n=4; sys.stdout.flush(); time.sleep(.004)
"""
open(out + "/agent.py", "w").write(AGENT); record("agent", f"stty raw -echo; exec python3 -I {out}/agent.py")
