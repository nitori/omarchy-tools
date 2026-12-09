#!/usr/bin/env bash

# Links the jbtools plugin into the Omarchy shell, after running its tests.
# Safe to run again: it relinks.

set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
plugin_id="nitori.jbtools"
plugins_dir="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins"

python3 -I -m unittest discover -s "$repo/tests" -q

# A plugin installed with `omarchy plugin add` is a real folder: linking over it
# would put the link inside it. Leave it alone and say how to switch.
if [[ -e "$plugins_dir/$plugin_id" && ! -L "$plugins_dir/$plugin_id" ]]; then
  echo "$plugin_id is installed from git at "$plugins_dir/$plugin_id"." >&2
  echo "To run this checkout instead: omarchy plugin remove $plugin_id --yes, then run this again." >&2
  exit 1
fi
mkdir -p "$plugins_dir"
ln -sfn "$repo/plugin" "$plugins_dir/$plugin_id"
omarchy plugin validate "$repo/plugin"

echo "Linked $plugins_dir/$plugin_id -> $repo/plugin"
