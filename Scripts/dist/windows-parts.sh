#!/bin/bash
# What carTerm takes along for Windows and is not its own (technical-design.md §23.13), unchanged:
# OpenSSH as MSYS2 has it, with the libraries it needs and a shell for ProxyCommand; and
# Microsoft's pseudo-console. Packed as bin/parts-<n>, which stands beside the service there.
# Usage: windows-parts.sh <out>: writes <out>/parts-<n>.tar.gz.
#
# n is PARTS in Service/src/windows/ssh.rs. It has to go up with every change below: whoever has a
# folder of that name keeps it, and what runs goes on with the one it has.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd) out=$(mkdir -p "$1" && cd "$1" && pwd)
stop() { echo "parts for Windows: $1" >&2; exit 1; }
n=$(sed -n 's/^pub const PARTS: u32 = \([0-9]*\);$/\1/p' "$root/Service/src/windows/ssh.rs")
[ -n "$n" ] || stop "which number?"
[ ! -f "$out/parts-$n.tar.gz" ] || exit 0
work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-parts.XXXXXX")
trap 'rm -rf "$work"' EXIT
to=$work/pack/bin/parts-$n
mkdir -p "$to/usr/bin" "$to/licenses" "$work/from"

# get <SHA-256> <URL> <file>
get() {
  curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 -o "$3" "$2" || stop "$2 cannot be downloaded"
  [ "$(shasum -a 256 < "$3" | cut -c1-64)" = "$1" ] || stop "$2 is not what was expected"
}

# <SHA-256> <package> <what its source is called> <licence> <files>
packages=$(cat <<'E'
007e71f4a7121a05d26ff14d6ca6183068e508279358b281406ae561a830f533 openssh-10.7p1-1 openssh BSD usr/bin/ssh.exe usr/bin/ssh-keygen.exe usr/lib/ssh/sftp-server.exe
bbe497cebaf85a584536540ceeec61fb54d10658ce1e532c746cfc464479b735 msys2-runtime-3.6.12-2 msys2-runtime LGPL-3.0-or-later usr/bin/msys-2.0.dll
19bb0d0a57ddb237b29602f879a02da8aa05236dc4efc83b357e77e5a26d66b4 dash-0.5.13.6-1 dash BSD-3-Clause usr/bin/dash.exe
e232866ef266293ad0ec35e8281a783a91edba95427395454b21405d5615b361 libopenssl-4.1.1-2 openssl Apache-2.0 usr/bin/msys-crypto-4.dll
b383b710339e59e9ca516ae8095c6139c8b1c7b731b6987b3e6826509ca00614 heimdal-libs-7.9.0-1 heimdal BSD-3-Clause usr/bin/msys-asn1-8.dll usr/bin/msys-com_err-1.dll usr/bin/msys-gssapi-3.dll usr/bin/msys-hcrypto-4.dll usr/bin/msys-heimbase-1.dll usr/bin/msys-heimntlm-0.dll usr/bin/msys-hx509-5.dll usr/bin/msys-krb5-26.dll usr/bin/msys-roken-18.dll usr/bin/msys-wind-0.dll
fdb7306be11260d191a15d97280aaa79456c2d96b653a4a72c07128ffd458317 libsqlite-3.55.0-2 sqlite public-domain usr/bin/msys-sqlite3-0.dll
e63db0aa2b708359e25f61f506e2d2c92c315febf5f88cc9f386e4ec0bdf4fa5 libxcrypt-4.5.2-1 libxcrypt LGPL-2.1-or-later usr/bin/msys-crypt-2.dll
fcb23da0f7e83f6cb9ee97da986966cec26b5849d84571082975877889af7bb8 libedit-20260512_3.1-1 libedit BSD-3-Clause usr/bin/msys-edit-0.dll
4723cefc57a19d0e37b6258ee84658dd0ef3b3a3d90e2e0edd5ab06af41e2dd0 ncurses-6.6-3 ncurses MIT usr/bin/msys-ncursesw6.dll
bafd3abf8b773ec28b6571d465a53a4e7afed4824cc1eec52f3bfbd6fa556ab9 zlib-1.4-1 zlib Zlib usr/bin/msys-z.dll
50e1bbbb1b4186ba1ed8c08cdbb5c0a8c2343e4b5747bace24273e26fb148471 gcc-libs-16.2.0-1 gcc GPL-3.0-or-later_WITH_GCC-exception-3.1 usr/bin/msys-gcc_s-seh-1.dll
E
)
terminal=v1.25.3551.0 conpty=1.25.261221001
{
  echo "These programs come along with carTerm and are not part of it. They are as others have built"
  echo "them, unchanged. Their licences are in the folder beside this file."
  echo
  echo "From MSYS2, https://repo.msys2.org/msys/x86_64/<name>-x86_64.pkg.tar.zst, each with its source:"
  echo
} > "$to/SOURCES.txt"
while read -r sum name source licence files; do
  get "$sum" "https://repo.msys2.org/msys/x86_64/$name-x86_64.pkg.tar.zst" "$work/from/$name"
  mkdir "$work/$name"
  zstd -dqc < "$work/from/$name" | tar -xf - -C "$work/$name"
  for f in $files; do cp "$work/$name/$f" "$to/usr/bin/" || stop "$name has no $f"; done
  short=${name%-*-*}
  mkdir "$to/licenses/$short"
  cp "$work/$name"/usr/share/licenses/*/* "$to/licenses/$short/" 2> /dev/null || rmdir "$to/licenses/$short"
  printf '  %-24s %s\n  %24s https://repo.msys2.org/msys/sources/%s.src.tar.zst\n' "$name" "${licence//_/ }" "" "$source${name#"$short"}" >> "$to/SOURCES.txt"
done <<< "$packages"
mv "$to/usr/bin/dash.exe" "$to/usr/bin/sh.exe"
# Those that the packages leave out.
mkdir "$to/licenses/heimdal-libs" "$to/licenses/libxcrypt" "$to/licenses/msys2-runtime" "$to/licenses/conpty"
get 0c4b07bf5b98f7a1d01f8e60722d6c6747ef052c2aa6d2043daf690d4e1b0a7f https://raw.githubusercontent.com/heimdal/heimdal/heimdal-7.9.0/LICENSE "$to/licenses/heimdal-libs/LICENSE"
get 9144e66d8140feb84f0e4e344906ac425378896320032e0248567ef195cf0135 https://raw.githubusercontent.com/besser82/libxcrypt/v4.5.2/LICENSING "$to/licenses/libxcrypt/LICENSING"
cp "$to/licenses/gcc-libs/COPYING.LIB" "$to/licenses/libxcrypt/"
cp "$work"/msys2-runtime-*/usr/share/doc/Cygwin/{COPYING,CYGWIN_LICENSE} "$to/licenses/msys2-runtime/"

# The one that Windows Terminal has, signed by Microsoft.
get 96fed34fb8bc8b48eca8b092ca5a11ea39235938ad92827490a108877dcff237 "https://github.com/microsoft/terminal/releases/download/$terminal/Microsoft.Windows.Console.ConPTY.$conpty.nupkg" "$work/from/conpty.zip"
unzip -qj "$work/from/conpty.zip" runtimes/win-x64/native/conpty.dll build/native/runtimes/x64/OpenConsole.exe -d "$to"
get 5d177f23ecfeb0ea8e050b6a5a16355e1ae9a0b286436ca8f83ed08b3795be6b "https://raw.githubusercontent.com/microsoft/terminal/$terminal/LICENSE" "$to/licenses/conpty/LICENSE"
{
  echo
  echo "From Microsoft:"
  echo
  printf '  %-24s %s\n  %24s https://github.com/microsoft/terminal/tree/%s\n' "ConPTY $conpty" MIT "" "$terminal"
} >> "$to/SOURCES.txt"

# Each has all that it loads: what is not here has to be Windows' own.
if objdump=$(command -v llvm-objdump || ls /opt/homebrew/opt/llvm/bin/llvm-objdump /usr/bin/llvm-objdump* 2> /dev/null | head -1) && [ -n "$objdump" ]; then
  for f in "$to"/usr/bin/*; do
    "$objdump" -p "$f" | sed -n 's/.*DLL Name: \(msys-.*\)/\1/p' | while read -r d; do [ -f "$to/usr/bin/$d" ] || stop "${f##*/} wants $d"; done
  done
fi
chmod -R u=rwX,go=rX "$work/pack"
# The same each time, and nothing of whoever makes it.
find "$work/pack/bin" -exec touch -t 202701010000 {} +
if tar --version | grep -q GNU; then owner=(--owner=0 --group=0 --numeric-owner); else owner=(--no-xattrs --uid 0 --gid 0 --uname '' --gname ''); fi
(cd "$work/pack" && find bin | LC_ALL=C sort | COPYFILE_DISABLE=1 TZ=UTC tar "${owner[@]}" --format ustar --no-recursion -cf - -T -) | gzip -9n > "$out/parts-$n.tar.gz.new"
mv "$out/parts-$n.tar.gz.new" "$out/parts-$n.tar.gz"
