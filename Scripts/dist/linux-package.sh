#!/bin/bash
# carTerm for Linux and Windows as files of a release (technical-design.md §23.12, §23.13): for
# each processor a package of the service and its page; for Windows also what comes along, which is
# fetched only where it is missing; a list of them with its signature (for `carterm update`); and
# install.sh and install.ps1. The list is called after Linux, which was there first.
# Usage: linux-package.sh <version> <repo> <tag> <out>, with SPARKLE_ED_KEY in the environment;
# without, the list is not signed (for tests).
set -euo pipefail
version=$1 repo=$2 tag=$3 out=$4
here=$(cd "$(dirname "$0")" && pwd) root=$(cd "$(dirname "$0")/../.." && pwd)
stop() { echo "packages: $1" >&2; exit 1; }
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
# packed <folder> <file>: nothing of this Mac comes along, neither whose it is nor what its file system adds.
packed() {
  COPYFILE_DISABLE=1 /usr/bin/tar --no-xattrs --uid 0 --gid 0 --uname '' --gname '' -cf - -C "$1" bin page | gzip -9n > "$out/$2"
  its=$(shasum -a 256 < "$out/$2" | cut -c1-64)
}
for kind in x86_64 aarch64; do
  read -r _ name _ sum program < <(grep "^$kind " "$root/build/service/linux/list") || stop "no program for $kind: make service"
  [ "$(shasum -a 256 < "$root/build/service/linux/$name" | cut -c1-64)" = "$sum" ] || stop "$name is not the one of the list"
  gzip -dc "$root/build/service/linux/$name" > "$work/pack/bin/carterm-service"
  [ "$(shasum -a 256 < "$work/pack/bin/carterm-service" | cut -c1-64)" = "$program" ] || stop "$name does not hold the program of the list"
  chmod 755 "$work/pack/bin/carterm-service"
  file=carterm-linux-$kind.tar.gz
  packed "$work/pack" "$file"
  list+="$kind $file $its"$'\n' made=${made/"@$kind@"/$its}
done
made=${made/@VERSION@/$version} made=${made/@FROM@/https://github.com/$repo/releases/download/$tag}
! grep -q "'@" <<< "$made" || stop "install.sh has something left to fill in"
printf '%s\n' "$made" > "$out/install.sh"
sh -n "$out/install.sh"

windows=$root/build/service/windows parts=
[ -f "$windows/list" ] || stop "no programs for Windows: Service/build.sh windows"
while read -r name _ sum; do
  [ "$name" != build ] || continue
  [ "$(shasum -a 256 < "$windows/$name" | cut -c1-64)" = "$sum" ] || stop "$name is not the one of the list"
  case $name in parts-*) parts=${name%.tar.gz} parts_sum=$sum ;; esac
done < "$windows/list"
[ -n "$parts" ] || stop "nothing that comes along for Windows"
mkdir -p "$work/windows/bin"
cp "$windows"/carterm{,-service}.exe "$work/pack/bin/version" "$work/windows/bin/"
mv "$work/pack/page" "$work/windows/"
packed "$work/windows" carterm-windows-x86_64.tar.gz
cp "$windows/$parts.tar.gz" "$out/carterm-windows-$parts.tar.gz"
list+="windows-x86_64 carterm-windows-x86_64.tar.gz $its"$'\n'"$parts carterm-windows-$parts.tar.gz $parts_sum"$'\n'
printf %s "$list" > "$out/carterm-linux.txt"
# For Windows' PowerShell, which may take it for any kind of text: only ASCII.
/usr/bin/python3 -I - "$here/install.ps1" "FROM=https://github.com/$repo/releases/download/$tag" "VERSION=$version" "windows-x86_64=$its" "PARTS=$parts" "parts=$parts_sum" > "$out/install.ps1" <<'P'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
for a in sys.argv[2:]:
    k, v = a.split("=", 1)
    assert s.count(f"@{k}@") == 1, k
    s = s.replace(f"@{k}@", v)
print(re.sub(r"[^\x00-\x7f]", lambda m: "\\u%04x" % ord(m[0]), s), end="")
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
