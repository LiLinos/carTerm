#!/bin/sh
# README screenshots in demo mode (technical-design.md §9.7): invented hosts and files only.
# Starts a throwaway container `web-01` from the local ubuntu:24.04 image (never pulls), lets
# the Debug app stage each scene, captures it, then removes the container, the demo folder and
# restores the app's defaults.
#
# Run it in a terminal other than carTerm (carTerm has no Screen Recording permission):
#   Scripts/dev/screenshots.sh [out-dir]        default out-dir: build/screenshots
# SHOTS_DRY=1 stages every scene without capturing (checks the pipeline anywhere).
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

work=$(mktemp -d /tmp/carterm-shots.XXXXXX)
created=0
cleanup() {
  [ "$created" = 1 ] && "$docker" rm -f "$name" >/dev/null 2>&1 || true
  if [ -f "$work/defaults-before.plist" ]; then
    /usr/bin/python3 - "$work/defaults-before.plist" <<'PY' || true
import plistlib, subprocess, sys
before = plistlib.load(open(sys.argv[1], 'rb'))
now = plistlib.loads(subprocess.run(['defaults', 'export', 'dev.carterm.CarTerm', '-'], capture_output=True).stdout)
for k in set(before) | set(now):
    v = before.get(k)
    if v == now.get(k):
        continue
    if isinstance(v, str):
        subprocess.run(['defaults', 'write', 'dev.carterm.CarTerm', k, v])
    elif isinstance(v, bytes):
        subprocess.run(['defaults', 'write', 'dev.carterm.CarTerm', k, '-data', v.hex()])
    elif isinstance(v, bool):
        subprocess.run(['defaults', 'write', 'dev.carterm.CarTerm', k, '-bool', 'true' if v else 'false'])
    elif v is None:
        print('note: the run added', k, '(left as is)')
PY
  fi
  rm -rf "$work"
}
trap cleanup EXIT INT TERM

if [ "$dry" != 1 ] && ! screencapture -x -R0,0,8,8 "$work/probe.png" 2>/dev/null; then
  echo "这个终端没有屏幕录制权限：请在 carTerm 之外的终端（如 iTerm）里运行。" >&2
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
cd ~/projects/shop-web 2>/dev/null
EOF
printf '# shop-web\n\nStorefront for the demo shop.\n' > "$home/projects/shop-web/README.md"
printf '{\n  "name": "shop-web",\n  "version": "1.8.2"\n}\n' > "$home/projects/shop-web/package.json"
printf 'export function App() {\n  return <h1>Shop</h1>\n}\n' > "$home/projects/shop-web/src/App.tsx"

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
2026-11-27 09:12:07 WARN  [db] slow query (1.2s): SELECT * FROM orders WHERE status = 'pending'
2026-11-27 09:12:10 ERROR [payment] timeout after 5000ms calling https://pay.example.com/charge
2026-11-27 09:12:11 INFO  [worker] retrying job #4821 (attempt 2/5)
2026-11-27 09:12:14 INFO  [api] GET /api/orders/4821 200 18ms 10.0.1.31
2026-11-27 09:12:15 INFO  [payment] charge succeeded for order #4821
2026-11-27 09:12:20 WARN  [cache] redis latency 85ms above threshold
X
for i in 1 2 3 4 5 6; do echo "10.0.1.3$i - - [27/Nov/2026:09:1$i:00 +0000] \"GET /api/products HTTP/1.1\" 200 512"; done > logs/access.log
printf '# Changelog\n\n## 1.8.2\n- Faster checkout\n- Retry failed payments\n' > docs/CHANGELOG.md
cat > deploy.sh <<'X'
#!/bin/sh
step() { printf '\033[1;34m==>\033[0m %s\n' "$1"; sleep 0.4; }
step "Pulling shop-api:1.8.2"
echo "1.8.2: Pulling from registry.example.com/shop-api"
echo "Digest: sha256:4f1c9a7e2b55d0c3a1e8f6b2d9c4e7a1b3f5d8c2"
step "Running migrations"
echo "Applying 0042_add_order_index ... OK"
echo "Applying 0043_payment_retry ... OK"
step "Restarting shop-api.service"
echo "shop-api.service: active (running) since $(date '+%Y-%m-%d %H:%M:%S')"
printf '\033[1;32mDeploy finished in 4.2s\033[0m\n'
X
chmod +x deploy.sh
tar -czf backups/config-2026-11-26.tar.gz config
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
"$docker" cp "$root/App/Resources/Assets.xcassets/AppIcon.appiconset/icon_256.png" "$name:/srv/shop/app/static/logo.png" >/dev/null

# The app, and its defaults to put back afterwards.
app=${APP:-}
if [ -z "$app" ]; then
  make -C "$root" build >/dev/null
  app=$root/build/DerivedData/Build/Products/Debug/CarTerm.app
fi
defaults export dev.carterm.CarTerm "$work/defaults-before.plist"

shots=$work/shots
mkdir -p "$shots" "$out"
# SHOTS_LANG=en: the English interface (§9.8). SHOTS_NO_ACTIVATE=1: leave the frontmost app
# alone (windows only float; for layout checks, not for README pictures).
extra=""
[ -n "${SHOTS_LANG:-}" ] && extra="-AppleLanguages ($SHOTS_LANG)"
[ "${SHOTS_NO_ACTIVATE:-0}" = 1 ] && extra="$extra -selfTestNoActivate YES"
# shellcheck disable=SC2086  # $extra is several words on purpose
"$app/Contents/MacOS/CarTerm" -demo YES -demoHome "$home" -selfTest screenshots -selfTestOut "$shots" \
  -selfTestIgnoreActive YES -selfTestControlDir "$work/cm" $extra >/dev/null 2>&1 &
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
      f=$(printf '%s/%02d-%s.png' "$out" "$n" "$name_")
      if [ "$dry" = 1 ]; then
        echo "scene $n $name_ ($mode $rect)"
      elif [ "$mode" = window ]; then
        screencapture -x -o -l"$wid" "$f" && echo "captured $f"
      else
        screencapture -x -R"$rect" "$f" && echo "captured $f"
      fi
      taken=$n
      : > "$shots/ack-$n"
    fi
  fi
  sleep 0.2
done
[ -f "$shots/done" ] || { echo "the app stopped after $taken scenes" >&2; exit 1; }
# README copies, 1600 px wide: look at each, then copy the good ones to docs/images/.
if [ "$dry" != 1 ]; then
  mkdir -p "$out/readme"
  for f in "$out"/*.png; do sips -Z 1600 "$f" --out "$out/readme/$(basename "$f")" >/dev/null; done
fi
echo "all $taken scenes done → $out (README copies in $out/readme)"
