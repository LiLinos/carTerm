#!/bin/bash
# carTerm for Linux as files of a release (technical-design.md §23.12): for each processor a
# package of the service and its page, a list of them with its signature (for `carterm update`),
# and install.sh; for Windows, install.ps1, which runs that in WSL.
# Usage: linux-package.sh <version> <repo> <tag> <out>, with SPARKLE_ED_KEY in the environment;
# without, the list is not signed (for tests).
set -euo pipefail
version=$1 repo=$2 tag=$3 out=$4
here=$(cd "$(dirname "$0")" && pwd) root=$(cd "$(dirname "$0")/../.." && pwd)
stop() { echo "Linux package: $1" >&2; exit 1; }
[[ $version =~ ^[0-9]+(\.[0-9]+)+$ ]] || stop "what version is “$version”?"
work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-linux.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$out" "$work/pack/bin" "$work/pack/page"

# The page, named by what it is made of, as the app names it (`ServerPrograms.pageFiles`).
cp -R "$root/App/Resources/web" "$work/pack/page/"
mkdir "$work/pack/page/fonts" && cp "$root"/App/Resources/fonts/JetBrainsMono-* "$work/pack/page/fonts/"
find "$work" -name .DS_Store -delete
/usr/bin/python3 -I - "$work/pack/page" > "$work/version" <<'P'
import hashlib, os, sys
page, h = sys.argv[1], hashlib.sha256()
def under(top): return [os.path.relpath(os.path.join(d, f), page) for d, _, fs in os.walk(os.path.join(page, top)) for f in fs]
for f in sorted(under("web")) + sorted(under("fonts")):
    h.update((f + "\n").encode()); h.update(open(os.path.join(page, f), "rb").read())
print(h.hexdigest()[:16])
P
cp "$work/version" "$work/pack/page/version"
echo "$version" > "$work/pack/bin/version"
ln -s carterm-service "$work/pack/bin/carterm"
list="version $version"$'\n' made=$(cat "$here/install.sh")
for kind in x86_64 aarch64; do
  read -r _ name _ sum program < <(grep "^$kind " "$root/build/service/linux/list") || stop "no program for $kind: make service"
  [ "$(shasum -a 256 < "$root/build/service/linux/$name" | cut -c1-64)" = "$sum" ] || stop "$name is not the one of the list"
  gzip -dc "$root/build/service/linux/$name" > "$work/pack/bin/carterm-service"
  [ "$(shasum -a 256 < "$work/pack/bin/carterm-service" | cut -c1-64)" = "$program" ] || stop "$name does not hold the program of the list"
  chmod 755 "$work/pack/bin/carterm-service"
  file=carterm-linux-$kind.tar.gz
  # Nothing of this Mac comes along: neither whose it is nor what its file system adds.
  COPYFILE_DISABLE=1 /usr/bin/tar --no-xattrs --uid 0 --gid 0 --uname '' --gname '' -cf - -C "$work/pack" bin page | gzip -9n > "$out/$file"
  its=$(shasum -a 256 < "$out/$file" | cut -c1-64)
  list+="$kind $file $its"$'\n' made=${made/"@$kind@"/$its}
done
made=${made/@VERSION@/$version} made=${made/@FROM@/https://github.com/$repo/releases/download/$tag}
! grep -q "'@" <<< "$made" || stop "install.sh has something left to fill in"
printf '%s\n' "$made" > "$out/install.sh"
printf %s "$list" > "$out/carterm-linux.txt"
sh -n "$out/install.sh"
# For Windows' PowerShell, which may take it for any kind of text: only ASCII.
/usr/bin/python3 -I - "$here/install.ps1" "https://github.com/$repo/releases/download/$tag" > "$out/install.ps1" <<'P'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
assert s.count("@FROM@") == 1
print(re.sub(r"[^\x00-\x7f]", lambda m: "\\u%04x" % ord(m[0]), s.replace("@FROM@", sys.argv[2])), end="")
P
[ -n "${SPARKLE_ED_KEY:-}" ] || exit 0
# With the key of carTerm's updates, as OpenSSH writes a signature (PROTOCOL.sshsig).
. "$here/release-identity"
cat > "$work/sshsig.py" <<'P'
import base64, hashlib, sys
what, path = sys.argv[1:3]
s = lambda b: len(b).to_bytes(4, "big") + b
name = b"carterm"
if what == "blob":
    sys.stdout.buffer.write(b"SSHSIG" + s(name) + s(b"") + s(b"sha512") + s(hashlib.sha512(open(path, "rb").read()).digest()))
else:
    kind, key, sig = b"ssh-ed25519", base64.b64decode(sys.argv[3]), base64.b64decode(sys.argv[4])
    b = base64.b64encode(b"SSHSIG" + (1).to_bytes(4, "big") + s(s(kind) + s(key)) + s(name) + s(b"") + s(b"sha512") + s(s(kind) + s(sig))).decode()
    print("-----BEGIN SSH SIGNATURE-----", *[b[i:i + 70] for i in range(0, len(b), 70)], "-----END SSH SIGNATURE-----", sep="\n")
P
bin=${SPARKLE_BIN:-$root/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin}
/usr/bin/python3 -I "$work/sshsig.py" blob "$out/carterm-linux.txt" > "$work/blob"
sig=$(printf %s "$SPARKLE_ED_KEY" | "$bin/sign_update" -p --ed-key-file - "$work/blob")
/usr/bin/python3 -I "$work/sshsig.py" wrap "$out/carterm-linux.txt" "$ED_PUBLIC_KEY" "$sig" > "$out/carterm-linux.txt.sig"
# As the program checks it, by the key that it knows.
grep -o 'carterm ssh-ed25519 [A-Za-z0-9+/=]*' "$root/Service/src/setup.rs" > "$work/signers"
ssh-keygen -Y verify -I carterm -n carterm -f "$work/signers" -s "$out/carterm-linux.txt.sig" < "$out/carterm-linux.txt" > /dev/null || stop "not signed by the key that carterm knows"
