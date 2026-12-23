#!/bin/sh
# README screenshots in demo mode (technical-design.md §9.7): invented hosts and files only.
# Starts a throwaway container `web-01` from the local ubuntu:24.04 image (never pulls), lets
# the Debug app stage each scene, captures it, then removes the container, the demo folder and
# restores the app's defaults.
#
# Run it in a terminal that has the Screen Recording permission (iTerm, or an installed
# carTerm the author has granted it to):
#   Scripts/dev/screenshots.sh [out-dir]        default out-dir: build/screenshots
# SHOTS_DRY=1 stages every scene without capturing (checks the pipeline anywhere).
# SHOTS_ONLY=quick-look,tmux stages and takes only those scenes (a retake of some pictures).
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
out=${1:-$root/build/screenshots}
dry=${SHOTS_DRY:-0}
image=ubuntu:24.04
name=web-01

docker=$(command -v docker || true)
for d in /usr/local/bin/docker /opt/homebrew/bin/docker "$HOME/.orbstack/bin/docker"; do
  [ -n "$docker" ] || { [ -x "$d" ] && docker=$d; }
done
[ -n "$docker" ] || { echo "需要 docker（OrbStack 或 Docker Desktop）" >&2; exit 1; }

work=$(cd "$(mktemp -d /tmp/carterm-shots.XXXXXX)" && pwd -P)   # as programs report it: ~ then replaces it
created=0
pid=
cleanup() {
  # Stopped half way: the app would go on with its scenes, in front, and write its state.
  [ -z "$pid" ] || kill -9 "$pid" 2>/dev/null || true
  [ "$created" = 1 ] && "$docker" rm -f "$name" >/dev/null 2>&1 || true
  if [ -f "$work/defaults-before.plist" ]; then
    /usr/bin/python3 - "$work/defaults-before.plist" <<'PY' || true
import plistlib, subprocess, sys
before = plistlib.load(open(sys.argv[1], 'rb'))
now = plistlib.loads(subprocess.run(['defaults', 'export', 'dev.carterm.CarTerm', '-'], capture_output=True).stdout)
# Written by the author's own carTerm while this ran: theirs, not to be put back.
live = {'recentDirectories.v1'}
for k in sorted((set(before) | set(now)) - live):
    v = before.get(k)
    if v == now.get(k):
        continue
    w = ['defaults', 'write', 'dev.carterm.CarTerm', k]
    if isinstance(v, str):
        subprocess.run(w + ['-string', v])
    elif isinstance(v, bytes):
        subprocess.run(w + ['-data', v.hex()])
    elif isinstance(v, bool):
        subprocess.run(w + ['-bool', 'true' if v else 'false'])
    elif isinstance(v, int):
        subprocess.run(w + ['-int', str(v)])
    elif isinstance(v, float):
        subprocess.run(w + ['-float', repr(v)])
    elif v is None:
        print('note: the run added', k, '(left as is)')
    else:
        # Arrays and dictionaries: as a property list.
        x = plistlib.dumps(v).decode()
        subprocess.run(w + [x[x.index('<plist'):].split('>', 1)[1].rsplit('</plist>', 1)[0].strip()])
PY
  fi
  rm -rf "$work"
}
trap cleanup EXIT INT TERM

if [ "$dry" != 1 ] && ! screencapture -x -R0,0,8,8 "$work/probe.png" 2>/dev/null; then
  echo "这个终端没有屏幕录制权限：请在有这项权限的终端（如 iTerm）里运行。" >&2
  exit 1
fi
"$docker" image inspect "$image" >/dev/null 2>&1 || { echo "本机没有 $image 镜像（脚本不会去拉取）" >&2; exit 1; }
if "$docker" container inspect "$name" >/dev/null 2>&1; then
  echo "已经有名为 $name 的容器，不覆盖它。" >&2
  exit 1
fi

# The demo Mac home: a project and a plain prompt.
home=$work/home
mkdir -p "$home/projects/shop-web/src" "$home/Downloads"
cat > "$home/.zshrc" <<'EOF'
PROMPT='%F{green}demo@macbook%f %F{blue}%~%f %# '
export CLICOLOR=1
export GIT_PAGER=cat
# A cursor that does not blink (DECSCUSR 2): it is in every picture, not in every other one.
printf '\033[2 q'
cd ~/projects/shop-web 2>/dev/null
EOF
printf '# shop-web\n\nStorefront for the demo shop.\n' > "$home/projects/shop-web/README.md"
printf '{\n  "name": "shop-web",\n  "version": "1.8.2"\n}\n' > "$home/projects/shop-web/package.json"
printf 'export function App() {\n  return <h1>Shop</h1>\n}\n' > "$home/projects/shop-web/src/App.tsx"
# A little history for the opening picture (a plain terminal at work). The commits are made
# with the demo folder as HOME and an invented identity: nothing of the author's git
# configuration, name or signing gets in.
demo_git() {
  when=$1; shift
  HOME="$home" GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$home/projects/shop-web" \
    -c user.name=demo -c user.email=demo@example.com -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}
demo_commit() { demo_git "$1" add -A && demo_git "$1" commit -q -m "$2"; }
demo_git 2026-11-20T09:00:00 init -q
demo_commit 2026-11-20T09:05:00 "Storefront skeleton"
printf 'export function Cart({ items }: { items: string[] }) {\n  return <ul>{items.map((i) => <li key={i}>{i}</li>)}</ul>\n}\n' > "$home/projects/shop-web/src/Cart.tsx"
demo_commit 2026-11-22T14:20:00 "Add the cart"
printf 'export function Checkout({ total }: { total: number }) {\n  return <button>Pay {total}</button>\n}\n' > "$home/projects/shop-web/src/Checkout.tsx"
demo_commit 2026-11-25T10:40:00 "Checkout in one step"
printf '{\n  "name": "shop-web",\n  "version": "1.8.3"\n}\n' > "$home/projects/shop-web/package.json"
printf 'export function App() {\n  return (\n    <main>\n      <h1>Shop</h1>\n    </main>\n  )\n}\n' > "$home/projects/shop-web/src/App.tsx"
demo_commit 2026-11-26T16:15:00 "Bump to 1.8.3"
printf '\n## Development\n\nRun the tests before every deploy.\n' >> "$home/projects/shop-web/README.md"
demo_commit 2026-11-27T08:30:00 "Document the test step"

# The demo server: a container with a small invented project.
"$docker" run -d --pull never --name "$name" --hostname "$name" "$image" sleep infinity >/dev/null
created=1
"$docker" exec -i "$name" sh -s <<'EOF'
set -e
umask 022
mkdir -p /srv/shop/app/api /srv/shop/app/static /srv/shop/config /srv/shop/logs /srv/shop/backups /srv/shop/docs
cd /srv/shop
cat > README.md <<'X'
# shop

A small online shop: API, worker and static files.

- `app/` – the Python service
- `config/` – settings and nginx
- `deploy.sh` – pull, migrate, restart
X
cat > app/main.py <<'X'
from api.routes import router
from models import Order

def create_app():
    app = App(title="shop")
    app.include(router, prefix="/api")
    return app
X
cat > app/models.py <<'X'
class Order:
    id: int
    status: str = "pending"
    total_cents: int = 0
X
printf 'from .routes import router\n' > app/api/__init__.py
cat > app/api/routes.py <<'X'
router = Router()

@router.get("/products")
def products():
    return Product.all()
X
printf 'body { font-family: system-ui; }\n' > app/static/style.css
cat > config/settings.yaml <<'X'
database:
  host: 10.0.2.5
  name: shop
cache:
  redis: 10.0.2.9:6379
payment:
  timeout_ms: 5000
X
printf 'server {\n    listen 80;\n    location /api/ { proxy_pass http://127.0.0.1:8000; }\n}\n' > config/nginx.conf
printf 'fastapi==0.115.0\nuvicorn==0.30.6\nredis==5.0.8\n' > requirements.txt
cat > logs/app.log <<'X'
2026-11-27 09:12:01 INFO  [api] GET /api/products 200 12ms 10.0.1.31
2026-11-27 09:12:03 INFO  [api] POST /api/cart 201 31ms 10.0.1.44
2026-11-27 09:12:07 WARN  [db] slow query (1.2s): SELECT * FROM orders
2026-11-27 09:12:10 ERROR [payment] timeout: https://pay.example.com/charge
2026-11-27 09:12:11 INFO  [worker] retrying job #4821 (attempt 2/5)
2026-11-27 09:12:14 INFO  [api] GET /api/orders/4821 200 18ms 10.0.1.31
2026-11-27 09:12:15 INFO  [payment] charge succeeded for order #4821
2026-11-27 09:12:20 WARN  [cache] redis latency 85ms above threshold
X
cat > logs/worker.log <<'X'
09:12:11 INFO  retrying job #4821 (2/5)
09:12:15 INFO  job #4821 done in 3.9s
09:12:31 WARN  queue depth 120
09:12:40 INFO  job #4822 done in 0.8s
09:13:02 ERROR job #4823 failed: timeout
09:13:03 INFO  retrying job #4823 (1/5)
09:13:08 INFO  job #4823 done in 4.1s
X
for i in 1 2 3 4 5 6; do echo "10.0.1.3$i - - [27/Nov/2026:09:1$i:00 +0000] \"GET /api/products HTTP/1.1\" 200 512"; done > logs/access.log
printf '# Changelog\n\n## 1.8.2\n- Faster checkout\n- Retry failed payments\n' > docs/CHANGELOG.md
cat > deploy.sh <<'X'
#!/bin/sh
step() { printf '\033[1;34m==>\033[0m %s\n' "$1"; sleep 0.4; }
step "Pulling shop-api:1.8.2"
echo "1.8.2: Pulling from registry.example.com"
echo "Digest: sha256:4f1c9a7e2b55d0c3"
step "Running migrations"
echo "Applying 0042_add_order_index ... OK"
echo "Applying 0043_payment_retry ... OK"
step "Restarting shop-api.service"
echo "shop-api.service: active (running)"
printf '\033[1;32mDeploy finished in 4.2s\033[0m\n'
X
chmod +x deploy.sh
# The same steady cursor for the shells here (tmux panes included).
printf '%s\n' "printf '\\033[2 q'" >> /root/.bashrc
tar -czf backups/config-2026-11-26.tar.gz config
# One invented time for every file: `ls -l` then says nothing about when the pictures were
# taken (the container's clock is UTC; next to the timestamp column it gave away the offset).
find /srv/shop -exec touch -h -d '2026-11-27 09:10:00' {} +
cat > /root/.bash_history <<'X'
cd /srv/shop
./deploy.sh
tail -f logs/app.log
grep -n ERROR logs/app.log
systemctl status shop-api
df -h
du -sh /srv/shop/*
X
EOF
# The picture previewed in the Quick Look scene: carTerm's own icon, drawn from its Icon
# Composer document.
"$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool" "$root/App/Resources/AppIcon.icon" \
  --export-image --output-file "$work/logo.png" --platform macOS --rendition Default --width 256 --height 256 --scale 1 >/dev/null
"$docker" cp "$work/logo.png" "$name:/srv/shop/app/static/logo.png" >/dev/null

# tmux for the tmux scene (§15), installed inside the throwaway container only (the image
# has none); a session with two windows, the first split in three. Without a network the
# scene is skipped. SHOTS_TMUX=0 skips it too.
tmux_ok=0
only=${SHOTS_ONLY:-}
case ",$only," in ",,"|*,tmux,*) ;; *) SHOTS_TMUX=0 ;; esac
if [ "${SHOTS_TMUX:-1}" = 1 ] && "$docker" exec "$name" sh -c \
    'apt-get update -qq >/dev/null 2>&1 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends tmux >/dev/null 2>&1'; then
  "$docker" exec "$name" sh -c 'cd /srv/shop && tmux new-session -d -s shop -n deploy -x 120 -y 36 \
    && tmux split-window -h -t shop:deploy && tmux split-window -v -t shop:deploy \
    && tmux new-window -d -t shop -n logs && tmux select-pane -t shop:deploy.0' && tmux_ok=1
fi
[ "$tmux_ok" = 1 ] || [ -n "$only" ] || echo "note: no tmux in the container: the tmux scene is skipped" >&2

# The app, and its defaults to put back afterwards.
app=${APP:-}
if [ -z "$app" ]; then
  make -C "$root" build >/dev/null
  app=$root/build/DerivedData/Build/Products/Debug/CarTerm.app
fi
defaults export dev.carterm.CarTerm "$work/defaults-before.plist"

xcrun swiftc -O "$root/Scripts/dev/window-shape.swift" -o "$work/window-shape"

shots=$work/shots
mkdir -p "$shots" "$out"
# SHOTS_LANG=en: the English interface (§9.8). The window floats and is drawn as the active
# one, but the app is never activated: the keyboard stays where the author is typing.
extra=""
[ -n "${SHOTS_LANG:-}" ] && extra="-AppleLanguages ($SHOTS_LANG)"
extra="$extra -selfTestNoActivate YES -demoLooksActive YES"
[ "$tmux_ok" = 1 ] && extra="$extra -selfTestShotsTmux YES"
[ -n "$only" ] && extra="$extra -selfTestOnly $only"
# shellcheck disable=SC2086  # $extra is several words on purpose
# The side panels at fixed widths (launch arguments override the saved ones without changing
# them): whatever the author's own panels are at, every picture has the same layout.
"$app/Contents/MacOS/CarTerm" -demo YES -demoHome "$home" -selfTest screenshots -selfTestOut "$shots" \
  -selfTestIgnoreActive YES -selfTestControlDir "$work/cm" -filesPanelWidth 278 -sessionsPanelWidth 258 \
  $extra >/dev/null 2>&1 &
pid=$!

taken=0
while kill -0 "$pid" 2>/dev/null; do
  if [ -f "$shots/scene.env" ]; then
    n=0; mode=; wid=; rect=; name_=
    # n, name, mode, wid, rect
    while IFS='=' read -r k v; do
      case $k in n) n=$v ;; name) name_=$v ;; mode) mode=$v ;; wid) wid=$v ;; rect) rect=$v ;; esac
    done < "$shots/scene.env"
    if [ "$n" -gt "$taken" ]; then
      f=$out/$name_.png
      if [ "$dry" = 1 ]; then
        echo "scene $n $name_ ($mode $rect)"
      elif [ "$mode" = window ]; then
        screencapture -x -o -l"$wid" "$f" && echo "captured $f"
        cp "$f" "$work/shape-$name_.png"
      else
        screencapture -x -R"$rect" "$f" && echo "captured $f"
        # Only what is inside the window's round corners. With a menu open the window by itself
        # can come out larger, menu included: then the shape of another scene of this size.
        screencapture -x -o -l"$wid" "$work/shape.png" || true
        done_=0
        for shape in "$work/shape.png" "$work"/shape-*.png; do
          if [ -f "$shape" ] && "$work/window-shape" "$f" "$shape" >/dev/null; then done_=1; break; fi
        done
        [ "$done_" = 1 ] || echo "note: $name_ keeps its square corners" >&2
      fi
      taken=$n
      : > "$shots/ack-$n"
    fi
  fi
  sleep 0.2
done
[ -f "$shots/done" ] || { echo "the app stopped after $taken scenes" >&2; exit 1; }
# README copies, at most 1600 px wide (smaller windows, such as Settings, keep their size):
# look at each, then copy the good ones to docs/images/.
if [ "$dry" != 1 ]; then
  mkdir -p "$out/readme"
  for f in "$out"/*.png; do
    w=$(sips -g pixelWidth "$f" | awk '/pixelWidth/ {print $2}')
    if [ "$w" -gt 1600 ]; then sips --resampleWidth 1600 "$f" --out "$out/readme/$(basename "$f")" >/dev/null
    else cp "$f" "$out/readme/$(basename "$f")"; fi
  done
fi
echo "all $taken scenes done → $out (README copies in $out/readme)"
