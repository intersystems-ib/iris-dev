# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///
"""MCP server entry point (the plugin's .mcp.json, through `uv run --script`): iris-dev's pinned
iris-interop-dev, started in the project root so that it reads the project's
.iris-agentic-dev.toml. That file wins over IRIS_* variables, so a server configured elsewhere for
another stack cannot reach the wrong instance from here. A folder without that file has no IRIS to
connect to, and the server does not start: it never discovers an instance on its own.

Two settings come from the project's .claude/iris-dev.json, never from the environment, for the
same reason the connection comes from the file: a variable meant for another server must not
change this one.

  IRIS_TOOLSET       "toolset", else derived from "packs": legacy -> routines, interop -> interop,
                     both -> interop,routines; routines when neither is set. A profile the pinned
                     binary does not have stops the server with its own message naming the ones it
                     has.
  IRIS_INTEROP_SCM   "sourceControl": client, server or none (an old ccr is server, files is
                     client). In server and none mode the server checks each write against the
                     version this session read.

Python, not bash like the hooks: Claude Code starts an MCP server without a shell, and on Windows
only a real program such as uv.exe can be started that way.

    mcp.py PROJECT_DIR    (Claude Code passes ${CLAUDE_PROJECT_DIR}; falls back to the cwd)
"""
import json
import os
import subprocess
import sys
from pathlib import Path

PACK_TOOLSETS = {"legacy": "routines", "interop": "interop"}
SCM_MODES = {"client": "client", "files": "client", "server": "server", "ccr": "server", "none": "none"}


def runtime_config(project: Path) -> dict:
    try:
        conf = json.loads((project / ".claude" / "iris-dev.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return conf if isinstance(conf, dict) else {}


def toolset(conf: dict) -> str:
    if conf.get("toolset"):
        return str(conf["toolset"])
    packs = conf.get("packs") if isinstance(conf.get("packs"), list) else []
    # interop first: the order the server's combined profiles are named in
    sets = [PACK_TOOLSETS[p] for p in ("interop", "legacy") if p in packs]
    return ",".join(sets) or "routines"


def scm_mode(conf: dict) -> str:
    return SCM_MODES.get(str(conf.get("sourceControl") or "client"), "client")


def main() -> int:
    arg = sys.argv[1] if len(sys.argv) > 1 else ""
    project = Path(arg) if arg and Path(arg).is_dir() else Path.cwd()
    exe = Path(os.environ.get("CLAUDE_PLUGIN_DATA") or "/nonexistent", "bin",
               "iris-interop-dev.exe" if os.name == "nt" else "iris-interop-dev")
    if not (exe.is_file() and os.access(exe, os.X_OK)):
        print("iris-dev: iris-interop-dev is not installed; run /iris-dev:setup", file=sys.stderr)
        return 1
    if not (project / ".iris-agentic-dev.toml").is_file():
        print(f"iris-dev: {project} has no .iris-agentic-dev.toml, so there is no IRIS to connect to; "
              "run /iris-dev:bootstrap", file=sys.stderr)
        return 1
    conf = runtime_config(project)
    env = dict(os.environ, IRIS_TOOLSET=toolset(conf), IRIS_INTEROP_SCM=scm_mode(conf))
    os.chdir(project)
    if os.name == "nt":
        # Windows has no exec: the server shares this process's stdin and stdout until it ends.
        return subprocess.call([str(exe), "mcp"], env=env)
    os.execve(exe, [str(exe), "mcp"], env)


if __name__ == "__main__":
    sys.exit(main())
