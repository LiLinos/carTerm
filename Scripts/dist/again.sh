# Sourced. again <command…>: for what goes over a network that drops connections now and then
# (technical-design.md §9.5). Up to 10 times within about a minute; what it printed comes out
# once, its errors only when it has failed for good. gh cannot be believed the first time: it
# says "release not found" when one of its two requests did not get through.
again() {
  local try dir; dir=$(mktemp -d "${TMPDIR:-/tmp}/carterm-again.XXXXXX")
  for try in 1 2 3 4 5 6 7 8 9 10; do
    if "$@" > "$dir/out" 2> "$dir/err"; then cat "$dir/out"; rm -rf "$dir"; return 0; fi
    [ $try = 10 ] || { [ $try != 3 ] || echo "网络不稳，还在重试…" >&2; sleep $((try < 8 ? try : 8)); }
  done
  cat "$dir/err" >&2; rm -rf "$dir"; return 1
}
