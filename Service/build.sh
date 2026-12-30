#!/bin/bash
# Service/build.sh [test|linux|windows]: carterm-service (technical-design.md §23.8) into
# build/service/; `linux`: the ones for servers (§23.7), packed, into build/service/linux/, with a
# list of them (`ServerFiles`): <kind> <file> <bytes> <SHA-256 packed> <SHA-256>; `windows`: that
# for Windows (§23.13) and what comes along, into build/service/windows/, with a list: <file>
# <bytes> <SHA-256>. The terminal core of all of them, libghostty-vt, is built from Ghostty's
# source at one commit, once.
# Needs Rust and Zig 0.17: brew install rust zig. For the others also Rust's parts for them:
# brew install rustup && rustup toolchain install stable --profile minimal --target \
#   x86_64-unknown-linux-musl,aarch64-unknown-linux-musl,x86_64-pc-windows-gnullvm
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=vt-1.1.0 COMMIT=58deb5fb92503433c9da25047f9e7932b0ef1a2c MODE=ReleaseSafe
# core <Zig's name of the target> <folder>
core() {
  [ ! -f "$2/libghostty-vt.a" ] || return 0
  echo "building libghostty-vt $TAG for $1 (once)"
  if [ -z "${SRC:-}" ]; then
    SRC=$(mktemp -d) && trap 'rm -rf "$SRC"' EXIT
    git clone -q --depth 1 --branch $TAG https://github.com/ghostty-org/ghostty "$SRC/ghostty" 2> /dev/null
    [ "$(git -C "$SRC/ghostty" rev-parse HEAD)" = $COMMIT ] || { echo "Ghostty's $TAG is not the commit expected" >&2; exit 1; }
  fi
  (cd "$SRC/ghostty" && zig build -Demit-lib-vt=true -Doptimize=$MODE -Dtarget="$1" --prefix "$SRC/$1" > "$SRC/log" 2>&1) || { tail -20 "$SRC/log" >&2; exit 1; }
  # For Windows it is called otherwise.
  local its="$SRC/$1/lib/libghostty-vt.a"; [ -f "$its" ] || its="$SRC/$1/lib/ghostty-vt-static.lib"
  mkdir -p "$2" && cp "$its" "$2/libghostty-vt.a"
}
# Which service is which: by what it is made of (§23.6).
PTY=Packages/CarTermKit/Sources/CarTermPTY
# The files in the same order everywhere: GitHub compiles for Linux what a Mac packs. What is
# only for Windows is in a folder.
SERVICE_BUILD=$( (export LC_ALL=C; echo $COMMIT $MODE; cat Service/Cargo.* Service/build.rs Service/src/*.* $PTY/carterm_pty.c $PTY/carterm_line.c) | shasum -a 256 | cut -c1-12)
export SERVICE_BUILD
# No folders of whoever builds it in the program.
FLAGS="--remap-path-prefix=$HOME="
LIB=$PWD/build/service/$TAG-$MODE

W=$PWD/build/service/zig
# Zig as the C compiler and, for Windows, as the linker: it wants its own names of targets, and
# brings along itself what the compiler asks of the system there. (Rust tells by the name of a
# linker how to talk to it.)
tools() {
  R=$(rustup run stable rustc --print sysroot) HOST=$(rustup run stable rustc -vV | sed -n 's/^host: //p')
  mkdir -p "$W"
  printf '%s\n' '#!/bin/bash' 'a=(); for x in "$@"; do case "$x" in --target=*) ;; *) a+=("$x");; esac; done' 'exec zig cc -target "$ZIG_TARGET" "${a[@]}"' > "$W/cc"
  printf '%s\n' '#!/bin/bash' 'exec zig ar "$@"' > "$W/ar"
  cat > "$W/zcc" << 'E'
#!/bin/bash
a=(); for x in "$@"; do case "$x" in
  --target=*|-nolibc|--unwindlib=*|-static-libgcc|-lmsvcrt|-lmingw32|-lmingwex|-Wl,-O1|-m64) ;;
  -lsynchronization) a+=(-lapi-ms-win-core-synch-l1-2-0) ;;
  *) a+=("$x") ;;
esac; done
exec zig cc -target "$ZIG_TARGET" -lunwind "${a[@]}"
E
  chmod +x "$W/cc" "$W/ar" "$W/zcc"
}

if [ "${1:-}" = windows ]; then
  TO=build/service/windows T=x86_64-pc-windows-gnullvm
  CARTERM_VERSION=$(sed -n 's/.*MARKETING_VERSION: *"*\([0-9.]*\).*/\1/p' project.yml | head -1)
  # What is only for Windows makes another one of it as well, and so does the version, which the
  # programs have in them there.
  SERVICE_BUILD=$( (export LC_ALL=C; echo "$SERVICE_BUILD $CARTERM_VERSION"; cat Service/src/windows/*.* Scripts/dist/windows-parts.sh) | shasum -a 256 | cut -c1-12)
  ! grep -qx "build $SERVICE_BUILD" $TO/list 2> /dev/null || exit 0
  tools
  core x86_64-windows-gnu "$LIB-x86_64-windows"
  # shellcheck disable=SC2097,SC2098
  env PATH="$R/bin:$PATH" CARTERM_VERSION="$CARTERM_VERSION" ZIG_TARGET=x86_64-windows-gnu VT_LIB="$LIB-x86_64-windows" TARGET_CC="$W/cc" TARGET_AR="$W/ar" \
    CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER="$W/zcc" RUSTFLAGS="$FLAGS" \
    cargo build --quiet --locked --release --features launcher --target $T --manifest-path Service/Cargo.toml --target-dir build/service/target
  Scripts/dist/windows-parts.sh $TO
  cp build/service/target/$T/release/carterm{,-service}.exe $TO/
  # Older parts are of no use.
  PARTS=parts-$(sed -n 's/^pub const PARTS: u32 = \([0-9]*\);$/\1/p' Service/src/windows/ssh.rs).tar.gz
  { echo "build $SERVICE_BUILD"; for F in carterm.exe carterm-service.exe "$PARTS"; do echo "$F $(wc -c < "$TO/$F" | tr -d ' ') $(shasum -a 256 < "$TO/$F" | cut -c1-64)"; done; } > $TO/list
  exit
fi

if [ "${1:-}" = linux ]; then
  TO=build/service/linux
  [ -n "${2:-}" ] || ! grep -qx "build $SERVICE_BUILD" $TO/list 2> /dev/null || exit 0
  tools
  mkdir -p "$TO"
  [ -n "${2:-}" ] || rm -f $TO/*
  LIST=
  for A in x86_64 aarch64; do
    T=$A-unknown-linux-musl
    core $A-linux-musl "$LIB-$A-linux"
    # shellcheck disable=SC2097,SC2098
    env PATH="$R/bin:$PATH" ZIG_TARGET=$A-linux-musl VT_LIB="$LIB-$A-linux" TARGET_CC="$W/cc" TARGET_AR="$W/ar" \
      RUSTFLAGS="-Clinker=$R/lib/rustlib/$HOST/bin/rust-lld -Clinker-flavor=ld.lld -Crelocation-model=static $FLAGS" \
      cargo "${2:-build}" ${3:-} --quiet --locked --release --target $T --manifest-path Service/Cargo.toml --target-dir build/service/target
    [ -z "${2:-}" ] || continue
    F=carterm-service-linux-$A.gz P=build/service/target/$T/release/carterm-service
    gzip -9nc $P > "$TO/$F"
    LIST+="$A $F $(wc -c < "$TO/$F" | tr -d ' ') $(shasum -a 256 < "$TO/$F" | cut -c1-64) $(shasum -a 256 < $P | cut -c1-64)"$'\n'
  done
  [ -n "${2:-}" ] || printf 'build %s\n%s' "$SERVICE_BUILD" "$LIST" > "$TO/list"
  exit
fi

core aarch64-macos.15.0 "$LIB"
export VT_LIB=$LIB MACOSX_DEPLOYMENT_TARGET=15.0 RUSTFLAGS=$FLAGS
if [ "${1:-}" = test ]; then exec cargo test --locked --manifest-path Service/Cargo.toml --target-dir build/service/target "${@:2}"; fi
cargo build --quiet --locked --release --manifest-path Service/Cargo.toml --target-dir build/service/target
OUT=build/service/carterm-service
# A new file: macOS does not run one that was written over while it ran.
cmp -s build/service/target/release/carterm-service $OUT || { cp build/service/target/release/carterm-service $OUT.new && mv $OUT.new $OUT; }
