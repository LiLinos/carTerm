# stall.py <seconds> <file>: prints a screenful ten times a second; how long a write ever had to wait.
import sys, time
end = time.time() + float(sys.argv[1]); worst = 0; n = 0; late = 0
while time.time() < end:
    t = time.time(); sys.stdout.write("\x1b[H" + "\r\n".join("%6d %s" % (n + i, "lorem ipsum dolor sit amet " * 4) for i in range(40))); sys.stdout.flush()
    w = time.time() - t; worst = max(worst, w); n += 1; time.sleep(0.1); late = max(late, time.time() - t - w - 0.1)
open(sys.argv[2], "w").write("%d screens, longest write %.1f ms, longest oversleep %.1f ms" % (n, worst * 1000, late * 1000))
