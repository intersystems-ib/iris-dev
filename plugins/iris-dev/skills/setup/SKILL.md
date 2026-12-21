---
name: setup
description: Install or check iris-dev's pinned tools (iris-interop-dev, jq, uv and a Python for uv). Use when the session-start message says iris-dev's tools are not ready, when an iris-dev hook or script reports a missing tool, or when asked to check the IRIS runtime's installation.
---

# iris-dev tools: install and check

iris-dev installs its tools into the plugin data directory, `${CLAUDE_PLUGIN_DATA}`, and nowhere
else. Every download is checked against the sha256 pinned in `${CLAUDE_PLUGIN_ROOT}/versions.json`.
A session-start hook does this automatically; use this skill when it reported a problem.

1. Check what is installed (installs nothing):

   ```bash
   CLAUDE_PLUGIN_DATA="${CLAUDE_PLUGIN_DATA}" "${CLAUDE_PLUGIN_ROOT}/scripts/setup.sh" --check
   ```

2. Install what is missing (needs network to GitHub):

   ```bash
   CLAUDE_PLUGIN_DATA="${CLAUDE_PLUGIN_DATA}" "${CLAUDE_PLUGIN_ROOT}/scripts/setup.sh"
   ```

3. Report each tool's line (`ok`, `installed`, `missing` or `failed`) to the user. On a failure,
   show the message and stop: a checksum mismatch means the download is not the pinned release,
   so never work around it by downloading another version or skipping the check.

4. If it installed `uv` or `python`, iris-dev's MCP server could not start in this session, and
   Claude Code skips a server that failed to start for 15 minutes, also in a new session: tell the
   user to reconnect `plugin:iris-dev:iris` in `/mcp`. If it installed only `iris-interop-dev`,
   nothing is needed: the server was waiting for it, and its tools appear in this session.

Requirements: `curl` and `unzip` on the machine; iris-dev brings its own `jq` and `uv`, and uv
downloads a Python where the machine has none. On Windows, Git for Windows brings `curl`, and
Windows' own `tar.exe` stands in for `unzip`; when Git for Windows is missing, the hooks cannot run
at all: the user runs `install.ps1` from the iris-dev repository (see its README), which installs it.
