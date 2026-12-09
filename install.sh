#!/usr/bin/env bash

# Installs every tool here, or the ones named: ./install.sh discord
# Each tool's own install.sh does the work.

set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
tools=("$@")
if (( ${#tools[@]} == 0 )); then
  for script in "$root"/*/install.sh; do tools+=("$(basename "$(dirname "$script")")"); done
fi

for tool in "${tools[@]}"; do
  if [[ ! -x $root/$tool/install.sh ]]; then
    echo "No such tool: $tool" >&2
    exit 1
  fi
  echo "== $tool"
  "$root/$tool/install.sh"
done

echo
echo "Restart the shell to load changes: omarchy restart shell"
