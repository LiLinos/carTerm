#!/bin/bash
# Service/build.sh [test]: carterm-service (technical-design.md §23.8) into build/service/. Its
# terminal core, libghostty-vt, is built from Ghostty's source at one commit, once.
# Needs Rust and Zig 0.17: brew install rust zig
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=vt-1.1.0 COMMIT=58deb5fb92503433c9da25047f9e7932b0ef1a2c MODE=ReleaseSafe
LIB=$PWD/build/service/$TAG-$MODE OUT=build/service/carterm-service
if [ ! -f "$LIB/libghostty-vt.a" ]; then
  echo "building libghostty-vt $TAG (once)"
  SRC=$(mktemp -d) && trap 'rm -rf "$SRC"' EXIT
  git clone -q --depth 1 --branch $TAG https://github.com/ghostty-org/ghostty "$SRC/ghostty" 2> /dev/null
  [ "$(git -C "$SRC/ghostty" rev-parse HEAD)" = $COMMIT ] || { echo "Ghostty's $TAG is not the commit expected" >&2; exit 1; }
  (cd "$SRC/ghostty" && zig build -Demit-lib-vt=true -Doptimize=$MODE -Dtarget=aarch64-macos.15.0 --prefix "$SRC/out" > "$SRC/log" 2>&1) || { tail -20 "$SRC/log" >&2; exit 1; }
  mkdir -p "$LIB" && cp "$SRC/out/lib/libghostty-vt.a" "$LIB/"
fi
# Which service is which: by what it is made of (§23.6).
PTY=Packages/CarTermKit/Sources/CarTermPTY
BUILD=$( (echo $COMMIT $MODE; cat Service/Cargo.* Service/build.rs Service/src/* $PTY/carterm_pty.c $PTY/carterm_line.c) | shasum -a 256 | cut -c1-12)
export VT_LIB=$LIB SERVICE_BUILD=$BUILD MACOSX_DEPLOYMENT_TARGET=15.0
# No folders of whoever builds it in the program.
export RUSTFLAGS="--remap-path-prefix=$HOME="
if [ "${1:-}" = test ]; then exec cargo test --locked --manifest-path Service/Cargo.toml --target-dir build/service/target; fi
cargo build --quiet --locked --release --manifest-path Service/Cargo.toml --target-dir build/service/target
cmp -s build/service/target/release/carterm-service $OUT || cp build/service/target/release/carterm-service $OUT
