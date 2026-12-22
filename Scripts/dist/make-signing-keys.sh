#!/bin/bash
# Makes the two keys carTerm's releases are signed with (technical-design.md §9.5). Run once,
# by the author, in a terminal of their own:
#
#   Scripts/dist/make-signing-keys.sh [folder, default ~/carTerm-signing]
#
# In the folder (secret, back it up):  carTerm-signing.p12   self-signed certificate and its key
#                                      sparkle-ed25519.key   signs update archives
# In the repository (public, commit):  Scripts/dist/release-identity
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
dir=${1:-$HOME/carTerm-signing}
identity=$here/release-identity
repo=LiLinos/carTerm

[ ! -e "$identity" ] || { echo "已经有正式的签名身份了：${identity}" >&2
  echo "换掉它，用户更新后要重新授权，旧版也收不到更新。确实要换时先删除这个文件。" >&2; exit 1; }
[ ! -e "$dir" ] || { echo "$dir 已存在，不覆盖。请换一个文件夹。" >&2; exit 1; }
mkdir -p "$dir"
dir=$(cd "$dir" && pwd)
case "$dir/" in "$(cd "$here/../.." && pwd)"/*) rmdir "$dir"; echo "密钥不能放在仓库里。" >&2; exit 1 ;; esac

work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-keys.XXXXXX")
finished=
trap 'rm -rf "$work"; [ -n "$finished" ] || rm -rf "$dir"' EXIT

read -rsp "给 .p12 设一个密码（至少 12 位，之后要存进密码管理器）：" P12_PASSWORD; echo
[ "${#P12_PASSWORD}" -ge 12 ] || { echo "密码太短。" >&2; exit 1; }
read -rsp "再输入一次：" again; echo
[ "$P12_PASSWORD" = "$again" ] || { echo "两次输入不一致。" >&2; exit 1; }
export P12_PASSWORD

# The name is public: it is in every copy of the app.
cat > "$work/cert.cnf" <<'C'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = carTerm
[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 7300 -config "$work/cert.cnf" \
  -keyout "$work/cert.key" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name carTerm -inkey "$work/cert.key" -in "$work/cert.pem" \
  -out "$dir/carTerm-signing.p12" -passout env:P12_PASSWORD
sha1=$(/usr/bin/openssl x509 -in "$work/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')

# Sparkle's format: base64 of the 32-byte seed, and of the public key.
cat > "$work/ed.swift" <<'S'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(key.publicKey.rawRepresentation.base64EncodedString())
S
public=$(xcrun swift "$work/ed.swift" "$dir/sparkle-ed25519.key")
chmod 600 "$dir"/*

cat > "$identity" <<I
# Who signs carTerm's releases: public halves only (technical-design.md §9.5).
CERT_SHA1=$sha1
ED_PUBLIC_KEY=$public
I
chmod 644 "$identity"
finished=1

cat <<T

已生成。
  $dir/carTerm-signing.p12    证书和私钥（有密码）
  $dir/sparkle-ed25519.key    更新包的签名密钥（没有密码，别外传）
  $identity    公开信息，要提交到仓库

1. 备份：把上面两个密钥文件和 .p12 的密码存进密码管理器，再离线留一份。
2. 交给 GitHub（第二条会让你输入 .p12 的密码）：

   base64 -i "$dir/carTerm-signing.p12" | gh secret set SIGNING_P12 -R $repo
   gh secret set SIGNING_P12_PASSWORD -R $repo
   gh secret set SPARKLE_ED_KEY -R $repo < "$dir/sparkle-ed25519.key"

3. 确认备份能用之后，可以删除 ${dir}。
T
