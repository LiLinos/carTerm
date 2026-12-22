#!/bin/bash
# Fails unless the app is signed as every release is: another identity would make macOS
# forget the permissions users gave (technical-design.md §9.5). Usage: check-identity.sh <CarTerm.app>
set -euo pipefail
. "$(dirname "$0")/release-identity"
codesign --verify --deep --strict "$1"
got=$(codesign -d -r- "$1" 2>/dev/null | sed -n 's/^designated => //p')
want="identifier \"dev.carterm.CarTerm\" and certificate leaf = H\"$(echo "$CERT_SHA1" | tr A-F a-f)\""
[ "$got" = "$want" ] || { printf 'not the release identity\n  is:     %s\n  should: %s\n' "${got:-ad-hoc}" "$want" >&2; exit 1; }
