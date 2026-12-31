#!/usr/bin/env python3
"""S13, item 3: the picture that a service on a Mac gave, taken by a service on Linux (run there).
  cross.py <service program> <home for the service> <picture file>"""
import fcntl, os, pty, struct, sys, termios, time, uuid
from hub import Hub, plain

program, home, file = sys.argv[1:4]
picture = open(file, 'rb').read(); id = str(uuid.uuid4()); h = Hub(program, home)
try:
    child, master = pty.fork()
    if child == 0:
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))
        os.execve('/bin/bash', ['bash', '--norc', '--noprofile', '-i'], {'PS1': 'here$ ', 'HISTFILE': '/dev/null', 'TERM': 'xterm-256color', 'PATH': '/usr/bin:/bin', 'HOME': home})
    t = time.time(); took = h.take(id, master, picture); os.close(master); ms = (time.time() - t) * 1000
    l = h.line(); l.ask('attach', id=id, want='picture'); a = l.json(); shown = b''
    while len(shown) < a['length']: shown += l.frame(20)[1]
    os.write(l.fds[0], b'echo still-$((6*7))\r'); live = l.output(until=rb'still-42\r', limit=10)
    was, now = [x.rstrip() for x in plain(picture).replace('\r', '').split('\n')], [x.rstrip() for x in plain(shown).replace('\r', '').split('\n')]
    was, now = [x for x in was if x], [x for x in now if x]
    same = sum(1 for a, b in zip(was, now) if a == b)
    print(f"{h.stay.hello['system']} build {h.stay.hello['build']}: took {len(picture)} bytes in {ms:.0f} ms: {took}")
    print(f'lines of text before {len(was)}, after {len(now)}, the same in the same place {same}; the last ones: {now[-3:]}; the program answers: {"still-42" in plain(live)}')
    h.end(id)
finally:
    h.quit()
