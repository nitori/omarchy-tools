#!/usr/bin/env bash
# Link the plugin into Omarchy and check it.
set -euo pipefail
repo="$(cd "$(dirname "$0")" && pwd)"
target="$HOME/.config/omarchy/plugins/nitori.discord"

python3 -I -m unittest discover -s "$repo/tests" -q

# A plugin installed with `omarchy plugin add` is a real folder: linking over it
# would put the link inside it. Leave it alone and say how to switch.
if [[ -e $target && ! -L $target ]]; then
  echo "nitori.discord is installed from git at $target." >&2
  echo "To run this checkout instead: omarchy plugin remove nitori.discord --yes, then run this again." >&2
  exit 1
fi
mkdir -p "$(dirname "$target")"
ln -sfn "$repo/plugin" "$target"
omarchy plugin validate "$repo/plugin"
echo "Linked $target"
