#!/bin/bash
# Scripts/dev/install.sh <CarTerm.app> <folder>
# Puts the build in place of the installed app. One that runs is ended first and opened again
# afterwards; the programs in its tabs go on meanwhile (technical-design.md §20).
set -eu
app=$1 dir=$2
cd "$(dirname "$0")/../.."
new=$dir/.carterm-new
rm -rf "$new"; mkdir "$new"
trap 'rm -rf "$new"' EXIT
cp -R "$app" "$new/CarTerm.app"
was=$(Scripts/dev/end-app.sh "$dir/CarTerm.app")
rm -rf "$dir/CarTerm.app"
mv "$new/CarTerm.app" "$dir/CarTerm.app"
echo "installed to $dir/CarTerm.app"
[ -z "$was" ] || open "$dir/CarTerm.app"
