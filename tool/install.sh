#!/bin/sh
# Compiles `pdeck` into one fast executable. Usage: tool/install.sh [folder on your PATH]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
to=${1:-$HOME/.local/bin}
cd "$root"
dart compile exe bin/pdeck.dart -DPREVIEW_DECK_ROOT="$root" -o "$to/pdeck.new" >/dev/null
mv "$to/pdeck.new" "$to/pdeck"
echo "$to/pdeck"
