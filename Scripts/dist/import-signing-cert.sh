#!/bin/bash
# Puts the release certificate into a keychain of its own (technical-design.md §9.5).
# Usage: SIGNING_P12=<base64> SIGNING_P12_PASSWORD=… import-signing-cert.sh <new keychain file>
# Then: make dist SIGN_ID=<CERT_SHA1> SIGN_KEYCHAIN=<file>. The login keychain stays as it is.
# On a GitHub runner the new one also joins the search list: codesign on macOS 26 finds no
# identity in a keychain that is not on it (macOS 27 does); deleting the keychain takes it off.
set -euo pipefail
umask 077
. "$(dirname "$0")/release-identity"
keychain=$1
[ -n "${SIGNING_P12:-}" ] && [ -n "${SIGNING_P12_PASSWORD:-}" ] || {
  echo "SIGNING_P12 / SIGNING_P12_PASSWORD missing: see Scripts/dist/make-signing-keys.sh" >&2; exit 1; }
[ ! -e "$keychain" ] || { echo "$keychain exists" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/carterm-cert.XXXXXX")
trap 'rm -rf "$work"' EXIT
printf %s "$SIGNING_P12" | base64 -D > "$work/cert.p12"
sha1=$(/usr/bin/openssl pkcs12 -in "$work/cert.p12" -passin env:SIGNING_P12_PASSWORD -nokeys 2>/dev/null \
  | /usr/bin/openssl x509 -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//; s/://g') || true
[ -n "$sha1" ] || { echo "cannot open SIGNING_P12: wrong password or damaged" >&2; exit 1; }
[ "$sha1" = "$CERT_SHA1" ] || { echo "SIGNING_P12 holds certificate $sha1, release-identity says $CERT_SHA1" >&2; exit 1; }

password=$(/usr/bin/openssl rand -hex 24)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain" # no lock after a time: the build comes first
security unlock-keychain -p "$password" "$keychain"
security import "$work/cert.p12" -k "$keychain" -P "$SIGNING_P12_PASSWORD" -T /usr/bin/codesign > /dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" > /dev/null 2>&1
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  security list-keychains -d user | sed 's/^ *"//; s/"$//' > "$work/list"
  set --; while IFS= read -r k; do set -- "$@" "$k"; done < "$work/list"
  security list-keychains -d user -s "$keychain" "$@"
fi
# Sign something now: a certificate that does not work must not cost a whole build.
cp /bin/echo "$work/probe"
codesign --force --keychain "$keychain" --sign "$CERT_SHA1" "$work/probe" 2> "$work/log" || { cat "$work/log" >&2; exit 1; }
echo "$keychain"
