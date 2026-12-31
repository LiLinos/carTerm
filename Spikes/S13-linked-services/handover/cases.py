#!/usr/bin/env python3
"""S13, item 3: a tab on an ordinary ssh machine handed from one service to another, three ways.
  cases.py <service program> <folder for the two homes> <ssh config> <machine> a|a-dead|b|b-dead|c
The machine needs x.sh and, for b, the service's Linux build, in /tmp/carterm-s13 (see the report)."""
import fcntl, os, pty, re, struct, subprocess, sys, termios, time, uuid, zlib
from hub import Hub, plain

PROGRAM, BASE, CONFIG, MACHINE, CASE = sys.argv[1:6]
X = '/tmp/carterm-s13'
SHELL = f"HOME={X}/home HISTFILE=/dev/null PS1='nas:\\w\\$ ' bash --norc --noprofile -i"
LOOP = b"i=0; while :; do i=$((i+1)); echo tick-$i; sleep 0.5; done\r"

def ssh(command): return ['/usr/bin/ssh', '-tt', '-F', CONFIG, '-o', 'SendEnv=LC_CARTERM_SESSION', MACHINE, command]
def env(id): return {'LC_CARTERM_SESSION': id, 'TERM': 'xterm-256color', 'PATH': '/usr/bin:/bin', 'LANG': 'en_US.UTF-8'}
def there(command):
    r = subprocess.run(['/usr/bin/ssh', '-F', CONFIG, MACHINE, command], capture_output=True, text=True, timeout=30)
    return r.stdout.strip()
def ticks(b): return [int(n) for n in re.findall(rb'tick-(\d+)\r?\n', b)]
def said(what, *more): print(f'  {what}:', *more, flush=True)
def goes_on(before, after):
    """The same program: it counts on from where it was, nothing twice from 1."""
    a, b = ticks(before), ticks(after)
    return bool(a and b) and max(b) > max(a) and b == sorted(b) and (1 not in b or 1 in a and min(b) == 1 and len(set(b)) == len(b) and max(b) > max(a))

h1, h2 = Hub(PROGRAM, f'{BASE}/h1'), Hub(PROGRAM, f'{BASE}/h2')
id = str(uuid.uuid4()); dead = CASE.endswith('-dead')
print(f"case {CASE}: tab {id[:8]}, services {h1.stay.hello.get('id', '')[:8]} and {h2.stay.hello.get('id', '')[:8]} (build {h1.stay.hello['build']})")
try:
    if CASE[0] == 'a':
        # The tab runs in tmux on the machine.
        one = h1.open(id, ssh(f'cd {X}/work && exec tmux -L s13 -f /dev/null new-session -A -s job-a "{SHELL}"'), env(id), host=MACHINE)
        one.output(until=rb'nas:', limit=20); os.write(one.fds[0], LOOP)
        first = one.output(until=rb'tick-6\r', limit=20)
        where = there(f'{X}/x.sh where {id}'); said('where it hangs, as the first service notes it', where)
        kind, socket_, session = where.split()
        if dead:
            h1.kill(); one.close(); said('the first service', 'gone without a word'); time.sleep(1.5)
        t = time.time()
        two = h2.open(id, ssh(f'exec tmux -S {socket_} attach-session -d -t {session}'), env(id), host=MACHINE)
        then = two.output(until=rb'tick-\d+\r\n(.|\n)*tick-\d+\r\n', limit=20); ms = (time.time() - t) * 1000
        then += two.output(seconds=3)
        said('the second service shows it after', f'{ms:.0f} ms')
        if not dead:
            rest = one.output(seconds=2); said('the first service is told', one.told, repr(plain(rest).strip()[-40:]))
        said('ticks before', f'{ticks(first)[0]}…{ticks(first)[-1]}', 'after', f'{ticks(then)[0]}…{ticks(then)[-1]}', '| the program went on:', goes_on(first, then))
        said('clients of the session now', there(f"tmux -L s13 list-clients -F '#{{client_tty}} #{{client_width}}x#{{client_height}}' | wc -l"))
        h2.end(id); there('tmux -L s13 kill-server')
    elif CASE == 'others':
        # The session has another client too (the user's own terminal elsewhere): it is not to be thrown out.
        one = h1.open(id, ssh(f'cd {X}/work && exec tmux -L s13 -f /dev/null new-session -A -s job-a "{SHELL}"'), env(id), host=MACHINE)
        one.output(until=rb'nas:', limit=20); os.write(one.fds[0], LOOP); first = one.output(until=rb'tick-4\r', limit=20)
        other = str(uuid.uuid4()); theirs = h1.open(other, ssh('exec tmux -L s13 attach-session -t job-a'), env(other), cols=140, rows=40, host=MACHINE)
        theirs.output(until=rb'tick-\d+', limit=20)
        kind, socket_, session = there(f'{X}/x.sh where {id}').split()
        clients = lambda: there("tmux -L s13 list-clients -F '#{client_width}x#{client_height}' | sort | tr '\\n' ' '")
        said('clients before', clients())
        for how, flag in (('attach-session -d (throws all others out)', '-d '), ('attach-session, then the old service ends its own', '')):
            two = h2.open(id, ssh(f'exec tmux -S {socket_} attach-session {flag}-t {session}'), env(id), cols=90, rows=25, host=MACHINE)
            then = two.output(until=rb'tick-\d+\r\n(.|\n)*tick-\d+\r\n', limit=20)
            if not flag: h1.end(id)
            time.sleep(1); theirs.output(seconds=0.5)
            said(how, 'clients after:', clients(), '| the other client was told:', [t.get('t') for t in theirs.told] or 'nothing', '| window', there("tmux -L s13 display-message -p -t job-a '#{window_width}x#{window_height}'"))
            if flag:
                # Back to where it was for the second way.
                h2.end(id); time.sleep(0.5)
                one = h1.open(id, ssh('exec tmux -L s13 attach-session -t job-a'), env(id), host=MACHINE); one.output(until=rb'tick-\d+', limit=20)
                theirs = h1.open(other, ssh('exec tmux -L s13 attach-session -t job-a'), env(other), cols=140, rows=40, host=MACHINE); theirs.output(until=rb'tick-\d+', limit=20)
        h1.end(other); h2.end(id); there('tmux -L s13 kill-server')
    elif CASE[0] == 'b':
        # The machine has the switch on: its own small service holds the terminal.
        its = f'cd {X}/work; HOME={X}/home SHELL=/bin/bash exec {X}/home/.carterm/bin/carterm-service shell {id}'
        one = h1.open(id, ssh(its), env(id), host=MACHINE)
        first = one.output(until=rb'carterm-again=new\x07(.|\n)*\$ ', limit=25); os.write(one.fds[0], LOOP)
        first += one.output(until=rb'tick-6\r', limit=20)
        if dead:
            h1.kill(); one.close(); said('the first service', 'gone without a word'); time.sleep(1.5)
        t = time.time()
        two = h2.open(id, ssh(its + ' again'), env(id), host=MACHINE)
        then = two.output(until=rb'carterm-again=\d+\x07(.|\n)*tick-\d+\r\n', limit=25); ms = (time.time() - t) * 1000
        then += two.output(seconds=3)
        m = re.search(rb'\x1b\]6973;carterm-again=(\d+)\x07', then); n = int(m[1]); packed = then[m.end():m.end() + n]; live = then[m.end() + n:]
        picture = zlib.decompressobj(-15).decompress(packed)
        said('the second service shows it after', f'{ms:.0f} ms; the picture came packed in {n} bytes, {len(picture)} unpacked')
        if not dead:
            one.output(seconds=2); said('the first service is told', one.told)
        said('ticks before', f'{ticks(first)[0]}…{ticks(first)[-1]}', 'in the picture', f'{ticks(picture)[0]}…{ticks(picture)[-1]}', 'after', f'{ticks(live)[0]}…{ticks(live)[-1]}', '| the program went on:', goes_on(first, picture + live))
        h2.end(id); time.sleep(0.5)
        said('ended on the machine', there(f'HOME={X}/home {X}/home/.carterm/bin/carterm-service end {id}; HOME={X}/home {X}/home/.carterm/bin/carterm-service list; HOME={X}/home {X}/home/.carterm/bin/carterm-service quit; echo quit'))
    elif CASE[0] == 'c':
        # Straight on ssh: the program ends with the connection, the new service logs in anew.
        one = h1.open(id, ssh(f'cd {X}/work && {SHELL}'), env(id), host=MACHINE)
        one.output(until=rb'nas:', limit=20)
        lines = int(sys.argv[6]) if len(sys.argv) > 6 else 3000
        os.write(one.fds[0], f"seq 1 {lines}; cd deep/er; printf '\\033[31mred 红色\\033[0m\\n'; (while :; do date +%s >> {X}/work/alive-c; sleep 1; done) & echo ready-$((40+2))\r".encode())
        one.output(until=rb'ready-42\r', limit=60); time.sleep(0.3); one.output(seconds=0.5)
        where = there(f'{X}/x.sh where {id}'); said('where it hangs, as the first service notes it', where)
        folder = where.split(' ', 1)[1]
        t = time.time(); asked, a, picture = h1.picture(id); ms_picture = (time.time() - t) * 1000; asked.close()
        said('the first service gives its picture', f'{len(picture)} bytes ({len(zlib.compress(picture, 6))} packed) in {ms_picture:.0f} ms, history and screen of {lines} lines')
        open(f'{BASE}/picture-c.bin', 'wb').write(picture)
        t = time.time(); child, master = pty.fork()
        if child == 0:
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0)); os.environ.update(env(id))
            os.execv('/usr/bin/ssh', ssh(f'cd {folder} && {SHELL}'))
        line = '\r\n\x1b[90m── 由另一个后台接手，已重新登录；原来的程序随连接结束 ──\x1b[0m\r\n'.encode()
        said('the second service takes it', h2.take(id, master, picture + line)); os.close(master)
        said('the first service ends its own', h1.end(id))
        two = h2.line(); two.ask('attach', id=id, want='picture'); a = two.json(); shown = b''
        while len(shown) < a['length']: shown += two.frame(20)[1]
        os.write(two.fds[0], b'pwd; echo size-$(stty size | tr " " x)\r'); live = two.output(until=rb'size-\d+x\d+\r', limit=20); ms = (time.time() - t) * 1000
        text = plain(shown)
        said('at the second service', f'{len(shown)} bytes; has line {lines}: {str(lines) in text}; first line kept: {chr(10) + "1" + chr(10) in text.replace(chr(13), "") or text.lstrip().startswith("1")}; the coloured line: {"red 红色" in text}; the grey line: {"由另一个后台接手" in text}')
        said('new login', f'{ms:.0f} ms after the hand-over began; it answers:', repr(plain(live).strip().splitlines()[-2:]))
        before = there(f'wc -l < {X}/work/alive-c'); time.sleep(2.5); after = there(f'wc -l < {X}/work/alive-c')
        said('the old program', f'ended with its connection: {before == after} ({before} lines, then {after})')
        h2.end(id)
finally:
    for h in (h1, h2):
        if h.p.poll() is None: h.quit()
