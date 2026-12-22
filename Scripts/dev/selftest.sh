#!/bin/bash
# Scripts/dev/selftest.sh <name> [extra launch arguments…]
# Runs the Debug app's `-selfTest <name>` in demo mode (technical-design.md §9.7): its own
# settings, the window floating without the app being activated. Captures the scenes the test
# asks for (real screen pixels) into SELFTEST_OUT (default build/selftest), prints the test's
# log and the number of Auto Layout complaints, then puts back every default and the libghostty
# config the run changed. `make build` first. Not while the author's own carTerm must stay
# untouched in the foreground: the test window floats above it.
S=${SELFTEST_OUT:-$(cd "$(dirname "$0")/../.." && pwd)/build/selftest}
mkdir -p "$S"
NAME=$1; shift
D=/tmp/carterm-test-$(id -u); mkdir -p $D $S/demohome; rm -f $D/tmux-scene $D/tmux-ack-*
cd "$(dirname "$0")/../.."
# A prompt without the author's user and machine names (captures are looked at, some kept).
printf "PROMPT='%%F{green}demo@macbook%%f %%F{blue}%%~%%f %%# '\n" > $S/demohome/.zshrc
defaults export dev.carterm.CarTerm - > $S/defaults-before.plist   # the same way as afterwards: dates to the second
CONF="$HOME/Library/Application Support/carTerm/ghostty.conf"; cp "$CONF" $S/ghostty.conf.before 2>/dev/null
T0=$(date '+%Y-%m-%d %H:%M:%S')
# SELFTEST_APP: another Debug-configuration build, e.g. one with Swift optimisation on.
${SELFTEST_APP:-build/DerivedData/Build/Products/Debug/CarTerm.app}/Contents/MacOS/CarTerm -selfTest $NAME -demo YES -demoHome $S/demohome -selfTestNoActivate YES -selfTestControlDir $D "$@" >/dev/null 2>&1 &
APP=$!
( sleep ${SELFTEST_TIMEOUT:-240}; kill $APP 2>/dev/null ) >/dev/null 2>&1 & W=$!
while kill -0 $APP 2>/dev/null; do
  if [ -f $D/tmux-scene ]; then
    read name rect < $D/tmux-scene; rm -f $D/tmux-scene
    # "window:<number>": that window alone, wherever it is; nothing else can be in the picture.
    case "$rect" in window:*)
      screencapture -x -o -l "${rect#window:}" $S/$NAME-$name.png 2>/dev/null; touch $D/tmux-ack-$name; continue ;;
    esac
    # Only when the test window is what is in front there: at its four corners' insides and
    # its middle. Otherwise the picture would show the author's own screen.
    ok=1; IFS=, read rx ry rw rh <<EOF2
$rect
EOF2
    for pt in "$((rx+rw/2)) $((ry+rh/2))" "$((rx+40)) $((ry+40))" "$((rx+rw-40)) $((ry+40))" "$((rx+40)) $((ry+rh-40))" "$((rx+rw-40)) $((ry+rh-40))"; do
      [ "$(osascript -l JavaScript Scripts/dev/top-window-pid.js $pt 2>/dev/null)" = "$APP" ] || ok=0
    done
    if [ $ok = 1 ]; then screencapture -x -R "$rect" $S/$NAME-$name.png 2>/dev/null
    else echo "scene $name NOT captured: the test window is not in front there (the author's screen would be in the picture)" >> $S/$NAME-skipped.txt; fi
    touch $D/tmux-ack-$name
  fi
  sleep 0.2
done
wait $APP 2>/dev/null; echo "app exit=$?"; kill $W 2>/dev/null
[ -f $S/$NAME-skipped.txt ] && cat $S/$NAME-skipped.txt && rm -f $S/$NAME-skipped.txt
sleep 1
/usr/bin/log show --start "$T0" --info --style compact --predicate "processID == $APP AND (eventMessage CONTAINS \"SELFTEST $NAME\" OR eventMessage CONTAINS \"SELFTEST notification\")" 2>/dev/null | grep -v "^Timestamp" | sed -E "s/^[^]]*\] \[[^]]*\] //; s/^SELFTEST $NAME: //"
echo "constraint complaints: $(/usr/bin/log show --start "$T0" --style compact --predicate "processID == $APP AND eventMessage CONTAINS \"Unable to simultaneously satisfy\"" 2>/dev/null | grep -c 'Unable to simultaneously')"
[ -f $S/ghostty.conf.before ] && cp $S/ghostty.conf.before "$CONF"; rm -f "$HOME/Library/Application Support/carTerm/ghostty-profile.conf"
/usr/bin/python3 - <<PY
import plistlib,subprocess as sp
a=plistlib.load(open('$S/defaults-before.plist','rb')); now=plistlib.loads(sp.run(['defaults','export','dev.carterm.CarTerm','-'],capture_output=True).stdout)
for k in sorted(k for k in set(a)|set(now) if a.get(k)!=now.get(k) and k!='recentDirectories.v1'):
    v=a.get(k); w=['defaults','write','dev.carterm.CarTerm',k]
    if isinstance(v,str): sp.run(w+['-string',v])
    elif isinstance(v,bool): sp.run(w+['-bool','true' if v else 'false'])
    elif isinstance(v,int): sp.run(w+['-int',str(v)])
    elif isinstance(v,float): sp.run(w+['-float',repr(v)])
    elif isinstance(v,bytes): sp.run(w+['-data',v.hex()])
    elif v is None: print('added by the run (left):',k); continue
    else: print('NOT restored:',k,type(v).__name__); continue
    print('restored',k)
PY
