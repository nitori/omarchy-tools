#!/usr/bin/env bash

# Links the jbtools plugin into the Omarchy shell, after running its tests.
# Safe to run again: it relinks.

set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
plugin_id="nitori.jbtools"
plugins_dir="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins"

python3 -I -m unittest discover -s "$repo/tests" -q
mkdir -p "$plugins_dir"
ln -sfn "$repo/plugin" "$plugins_dir/$plugin_id"
omarchy plugin validate "$repo/plugin"

echo "Linked $plugins_dir/$plugin_id -> $repo/plugin"
