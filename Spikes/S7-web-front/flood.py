# flood.py <seconds>: a build log as fast as the terminal takes it.
import sys, time
end = time.time() + float(sys.argv[1]); n = 0
while time.time() < end:
    sys.stdout.write("".join("[%7d] \x1b[32mCompiling\x1b[0m module/%d/source_file_%d.cpp -O2 -Wall -I include/%d\n" % (n + i, i, n + i, i) for i in range(200))); n += 200
