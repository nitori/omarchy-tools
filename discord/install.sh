#!/usr/bin/env bash
# Link the plugin into Omarchy and check it.
set -euo pipefail
repo="$(cd "$(dirname "$0")" && pwd)"
target="$HOME/.config/omarchy/plugins/nitori.discord"

python3 -I -m unittest discover -s "$repo/tests" -q
mkdir -p "$(dirname "$target")"
ln -sfn "$repo/plugin" "$target"
omarchy plugin validate "$repo/plugin"
echo "Linked $target"
