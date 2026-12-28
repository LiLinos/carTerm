# spin.py <seconds>: redraws a dozen lines 12 times a second, as Claude Code does while it works.
import sys, time
end = time.time() + float(sys.argv[1]); n = 0; dots = "·✢✳✶✻✽"
print("\n" * 11, end="")
while time.time() < end:
    n += 1
    body = ["\x1b[38;2;215;119;87m%s\x1b[0m \x1b[1mWorking…\x1b[0m \x1b[2m(%ds · ↓ %d tokens · esc to interrupt)\x1b[0m" % (dots[n % 6], n // 12, n * 37)]
    body += ["  \x1b[2m⎿  %s line %d of what it reads\x1b[0m" % ("src/module/file.swift", n + i) for i in range(6)]
    body += ["\x1b[2m" + "─" * 100 + "\x1b[0m", "> ", "\x1b[2m" + "─" * 100 + "\x1b[0m", "  ? for shortcuts"]
    sys.stdout.write("\x1b[?2026h\x1b[11A" + "".join("\r\x1b[2K" + l + "\n" for l in body) + "\x1b[?2026l"); sys.stdout.flush(); time.sleep(1 / 12)
