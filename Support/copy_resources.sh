#!/usr/bin/env bash
# Copies immutable runtime resources into an app bundle's Contents/Resources:
#
#   Resources/alas_bridge/          whole bridge package (incl. routers/, mcp_server.py)
#   Resources/patches/              manifest.json, *.patch, assets_overlay/
#   Resources/python-env/           pyproject.toml + uv.lock ONLY (never .venv)
#   Resources/mcp/mcp_server.py     copy of bridge/alas_bridge/mcp_server.py
#
# Usage: Support/copy_resources.sh <App.app/Contents> <repo-root>
set -euo pipefail

CONTENTS="${1:?usage: copy_resources.sh <App.app/Contents> <repo-root>}"
ROOT="${2:?usage: copy_resources.sh <App.app/Contents> <repo-root>}"

RES="$CONTENTS/Resources"
mkdir -p "$RES/alas_bridge" "$RES/patches" "$RES/mcp"

# alas_bridge: drop caches, keep the full package tree.
rsync -a --delete \
  --exclude '__pycache__' \
  --exclude '*.pyc' \
  --exclude '.DS_Store' \
  --exclude '.pytest_cache' \
  "$ROOT/bridge/alas_bridge/" "$RES/alas_bridge/"

# patches: manifest + .patch files + assets_overlay/.
rsync -a --delete --exclude '.DS_Store' "$ROOT/patches/" "$RES/patches/"

# python-env: lockfile + project metadata only; never ship the venv.
rm -rf "$RES/python-env"
mkdir -p "$RES/python-env"
cp -f "$ROOT/python-env/pyproject.toml" "$RES/python-env/pyproject.toml"
cp -f "$ROOT/python-env/uv.lock" "$RES/python-env/uv.lock"

# mcp: standalone copy of the bridge's MCP server entry script.
cp -f "$ROOT/bridge/alas_bridge/mcp_server.py" "$RES/mcp/mcp_server.py"

test -f "$RES/alas_bridge/__main__.py"
test -f "$RES/patches/manifest.json"
test -f "$RES/python-env/pyproject.toml"
test -f "$RES/python-env/uv.lock"
test -f "$RES/mcp/mcp_server.py"
echo "copy_resources: populated $RES/{alas_bridge,patches,python-env,mcp}"
