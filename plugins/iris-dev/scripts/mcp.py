# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///
"""MCP server entry point (the plugin's .mcp.json, through `uv run --script`): the kit's pinned
iris-interop-dev, started in the project root so that it reads the project's
.iris-agentic-dev.toml. That file wins over IRIS_* variables, so a server configured elsewhere for
another stack cannot reach the wrong instance from here.

The tool profile is the project's: "toolset" in .claude/iris-legacy.json, `routines` when it is not
set. An IRIS_TOOLSET inherited from the environment is ignored, for the same reason the connection
comes from the file: a variable meant for another server must not change this one. A profile the
pinned binary does not have stops the server with its own message naming the ones it has.

Python, not bash like the hooks: Claude Code starts an MCP server without a shell, and on Windows
only a real program such as uv.exe can be started that way.

    mcp.py PROJECT_DIR    (Claude Code passes ${CLAUDE_PROJECT_DIR}; falls back to the cwd)
"""
import json
import os
import subprocess
import sys
from pathlib import Path


def main() -> int:
    arg = sys.argv[1] if len(sys.argv) > 1 else ""
    project = Path(arg) if arg and Path(arg).is_dir() else Path.cwd()
    exe = Path(os.environ.get("CLAUDE_PLUGIN_DATA") or "/nonexistent", "bin",
               "iris-interop-dev.exe" if os.name == "nt" else "iris-interop-dev")
    if not (exe.is_file() and os.access(exe, os.X_OK)):
        print("iris-legacy: iris-interop-dev is not installed; run /iris-legacy:setup", file=sys.stderr)
        return 1
    if not (project / ".iris-agentic-dev.toml").is_file():
        print(f"iris-legacy: {project} has no .iris-agentic-dev.toml, so there is no IRIS to connect to",
              file=sys.stderr)
        return 1
    try:
        toolset = json.loads((project / ".claude" / "iris-legacy.json").read_text(encoding="utf-8")).get("toolset")
    except (OSError, ValueError, AttributeError):
        toolset = None
    env = dict(os.environ, IRIS_TOOLSET=str(toolset) if toolset else "routines")
    os.chdir(project)
    if os.name == "nt":
        # Windows has no exec: the server shares this process's stdin and stdout until it ends.
        return subprocess.call([str(exe), "mcp"], env=env)
    os.execve(exe, [str(exe), "mcp"], env)


if __name__ == "__main__":
    sys.exit(main())
