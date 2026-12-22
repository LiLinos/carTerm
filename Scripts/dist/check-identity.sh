#!/bin/bash
# Fails unless the app is signed as every release is: another identity would make macOS
# forget the permissions users gave (technical-design.md §9.5), and another update key or no
# feed would end updates (§9.9). Usage: check-identity.sh <CarTerm.app>
set -euo pipefail
. "$(dirname "$0")/release-identity"
codesign --verify --deep --strict "$1"
got=$(codesign -d -r- "$1" 2>/dev/null | sed -n 's/^designated => //p')
want="identifier \"dev.carterm.CarTerm\" and certificate leaf = H\"$(echo "$CERT_SHA1" | tr A-F a-f)\""
[ "$got" = "$want" ] || { printf 'not the release identity\n  is:     %s\n  should: %s\n' "${got:-ad-hoc}" "$want" >&2; exit 1; }
info() { /usr/bin/plutil -extract "$1" raw -o - "$2/Contents/Info.plist"; }
[ "$(info SUPublicEDKey "$1")" = "$ED_PUBLIC_KEY" ] || { echo "SUPublicEDKey is not ED_PUBLIC_KEY of release-identity" >&2; exit 1; }
[ -n "$(info SUFeedURL "$1")" ] || { echo "no SUFeedURL: this app could never update" >&2; exit 1; }
