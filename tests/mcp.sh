#!/usr/bin/env bash
# The MCP launcher, scripts/mcp.py: a project that is not ready yet gets a waiting server, never a
# failed start (Claude Code skips a failed server for 15 minutes), and the real server takes over in
# the same session. Prints PASS/FAIL per check. Needs a python3; not on Windows (see mcp_client.py).
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PY=$(command -v python3 || command -v python) || { echo "FAIL no python"; exit 1; }
"$PY" "$KIT/tests/mcp_client.py" "$KIT/plugins/iris-dev/scripts/mcp.py"
