#!/bin/bash
# Compiles the spike and makes the test keys. Usage: prepare.sh <dir with Sparkle's distribution>
set -euo pipefail
cd "$(dirname "$0")"; sparkle=$1; out=$PWD/out; rm -rf "$out"; mkdir -p "$out"; chmod 700 "$out"
# arm64 only and without the XPC services, as the real app would ship it.
ditto --arch arm64 "$sparkle/Sparkle.framework" "$out/Sparkle.framework"
rm -rf "$out/Sparkle.framework/XPCServices" "$out/Sparkle.framework/Versions/B/XPCServices"
ln -s "$sparkle/bin" "$out/bin"
xcrun swiftc -swift-version 5 -O -F "$out" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks main.swift -o "$out/UpdateSpike"
xcrun swift keygen.swift "$out/ed.key" > "$out/ed.pub"
# Self-signed code signing certificate in its own keychain.
cat > "$out/cert.cnf" <<C
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=carTerm spike signing
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$out/cert.cnf" -keyout "$out/cert.key" -out "$out/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$out/cert.key" -in "$out/cert.pem" -out "$out/cert.p12" -passout pass:spike
security create-keychain -p spike "$out/spike.keychain-db"
security unlock-keychain -p spike "$out/spike.keychain-db"
security import "$out/cert.p12" -k "$out/spike.keychain-db" -P spike -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k spike "$out/spike.keychain-db" >/dev/null 2>&1
/usr/bin/openssl x509 -in "$out/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' > "$out/cert.sha1"
