#!/bin/bash

# Builds the jbtools helper and links the plugin into the Omarchy shell.
# Safe to run again after pulling or editing: it rebuilds and relinks.

set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
plugin_id="nitori.jbtools"
plugins_dir="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins"

cargo build --release --manifest-path "$repo/Cargo.toml"

# The panel runs bin/jbtools beside its QML. Copied, not linked: the shell
# refuses plugin folders with symlinks inside.
install -Dm755 "$repo/target/release/jbtools" "$repo/plugin/bin/jbtools"

mkdir -p "$plugins_dir"
ln -sfn "$repo/plugin" "$plugins_dir/$plugin_id"

omarchy plugin validate "$repo/plugin"

echo
echo "Linked $plugins_dir/$plugin_id -> $repo/plugin"
echo "Put it on the bar with: omarchy bar put $plugin_id --section right"
