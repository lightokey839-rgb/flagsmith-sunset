#!/usr/bin/env bash
# Runs once when the Codespace is created.
set -euo pipefail

# Official Flagsmith CLI v2 (https://docs.flagsmith.com/integrating-with-flagsmith/CLI)
curl -fsSL https://get.flagsmith.com | sh

# jq for quick checks
sudo apt-get update -qq && sudo apt-get install -y -qq jq >/dev/null

# Map the Codespaces secret to the name the CLI expects, in every shell
for rc in ~/.bashrc ~/.profile; do
  grep -q flagsmith-env.sh "$rc" 2>/dev/null || echo '. /workspaces/flagsmith-sunset/.devcontainer/flagsmith-env.sh' >> "$rc"
done

echo "flagsmith CLI: $(flagsmith --version 2>/dev/null || echo 'not on PATH yet; open a new terminal')"
