# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///
"""MCP server entry point (the plugin's .mcp.json, through `uv run --script`): iris-dev's pinned
iris-interop-dev, started in the project root so that it reads the project's
.iris-agentic-dev.toml. That file wins over IRIS_* variables, so a server configured elsewhere for
another stack cannot reach the wrong instance from here. A folder without that file has no IRIS to
connect to: the server never discovers an instance on its own.

When the project is not ready (no connection file yet, the binary not installed yet, or a binary
too old for the file), this script does NOT exit with an error. Claude Code remembers a server that
failed to start and skips it for the next 15 minutes, also in new sessions (measured with Claude
Code 2.1.333: `mcp-needs-auth-cache.json`, "Skipping connection (recent failure cached)"), so the
first session of every project, which starts before /iris-dev:bootstrap has written the file, used
to leave the next sessions without IRIS tools as well. Instead it answers as a waiting server: one
tool, iris_dev_status, which says what is missing. It checks again every few seconds; once the
project is ready it starts the real server, hands it the session's initialize request, and tells
Claude Code that the tools changed (notifications/tools/list_changed), so the IRIS tools appear in
the same session, right after the bootstrap. A real server that stops at start (for example for a
missing password) leaves the waiting server in place with its message; it is tried again when the
connection file changes.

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

Several IRIS instances (mode = "operate" and [instance.<name>] blocks in .iris-agentic-dev.toml,
written by bootstrap.sh add-instance): each block carries its own source_control, which outranks
IRIS_INTEROP_SCM, and every tool call names its instance. An iris-interop-dev older than
INSTANCES_MIN reads such a file as one connection without a host and falls back to the
environment, which is another instance, so the server is not started with one. IRIS_SERVER is
removed: it chooses the instance of a one-shot command, never the server's.

Python, not bash like the hooks: Claude Code starts an MCP server without a shell, and on Windows
only a real program such as uv.exe can be started that way.

    mcp.py PROJECT_DIR    (Claude Code passes ${CLAUDE_PROJECT_DIR}; falls back to the cwd)
"""
import json
import os
import queue
import subprocess
import sys
import threading
import time
from pathlib import Path

PACK_TOOLSETS = {"legacy": "routines", "interop": "interop"}
INSTANCES_MIN = (0, 34, 0)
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


def has_instances(toml_text: str) -> bool:
    return any(line.strip().startswith("[instance.") for line in toml_text.splitlines())


def version(exe: Path) -> tuple:
    """The binary's version, from `--version` ("iris-interop-dev 0.34.0"); () when unreadable."""
    try:
        out = subprocess.run([str(exe), "--version"], capture_output=True, text=True, timeout=20).stdout
        return tuple(int(x) for x in out.split()[1].split("-")[0].split("."))
    except (OSError, subprocess.SubprocessError, IndexError, ValueError):
        return ()


def binary(env: dict) -> Path:
    return Path(env.get("CLAUDE_PLUGIN_DATA") or "/nonexistent", "bin",
                "iris-interop-dev.exe" if os.name == "nt" else "iris-interop-dev")


def not_ready(project: Path, exe: Path):
    """Why the real server cannot start yet, or None when it can."""
    if not (exe.is_file() and os.access(exe, os.X_OK)):
        return ("iris-interop-dev is not installed yet. iris-dev's session-start hook installs it; "
                "if it reported a failure, run /iris-dev:setup")
    toml = project / ".iris-agentic-dev.toml"
    if not toml.is_file():
        return (f"{project} has no .iris-agentic-dev.toml, so there is no IRIS to connect to yet; "
                "run /iris-dev:bootstrap")
    if has_instances(toml.read_text(encoding="utf-8", errors="replace")):
        v = version(exe)
        if v < INSTANCES_MIN:
            have = ".".join(map(str, v)) or "unknown"
            want = ".".join(map(str, INSTANCES_MIN))
            return (f"{toml} names several IRIS instances and the installed iris-interop-dev ({have}) "
                    f"cannot tell them apart; it needs {want} or later. Run /iris-dev:setup")
    return None


def server_env(project: Path) -> dict:
    conf = runtime_config(project)
    env = dict(os.environ, IRIS_TOOLSET=toolset(conf), IRIS_INTEROP_SCM=scm_mode(conf))
    env.pop("IRIS_SERVER", None)
    return env


STATUS_TOOL = {
    "name": "iris_dev_status",
    "description": "Why iris-dev's IRIS tools are not available yet, and what to do about it. The IRIS "
                   "tools (check_config, iris_doc, iris_compile, ...) replace this one in the same "
                   "session as soon as the project is ready.",
    "inputSchema": {"type": "object", "properties": {}},
}


class Waiting:
    """A stand-in MCP server until the project is ready, then a relay to the real one."""

    HANDOVER_ID = "iris-dev-handover"

    def __init__(self, project: Path, exe: Path, why: str, poll: float):
        self.project, self.exe, self.why, self.poll = project, exe, why, poll
        self.out = sys.stdout.buffer
        self.lock = threading.Lock()
        self.inbox = queue.Queue()
        self.init = None
        self.tried = None  # the (toml mtime, binary mtime) a real server last failed to start with

    def send(self, msg: dict) -> None:
        with self.lock:
            self.out.write(json.dumps(msg).encode("utf-8") + b"\n")
            self.out.flush()

    def read_stdin(self) -> None:
        for line in iter(sys.stdin.buffer.readline, b""):
            self.inbox.put(line)
        self.inbox.put(None)

    def stamp(self):
        def mtime(p: Path):
            try:
                return p.stat().st_mtime_ns
            except OSError:
                return None
        return (mtime(self.project / ".iris-agentic-dev.toml"), mtime(self.exe))

    def answer(self, line: bytes) -> None:
        try:
            msg = json.loads(line)
        except ValueError:
            return
        if not isinstance(msg, dict):
            return
        method, mid = msg.get("method"), msg.get("id")
        if method == "initialize":
            self.init = msg
            params = msg.get("params") or {}
            self.send({"jsonrpc": "2.0", "id": mid, "result": {
                "protocolVersion": params.get("protocolVersion", "2025-06-18"),
                "capabilities": {"tools": {"listChanged": True}},
                "serverInfo": {"name": "iris-dev", "version": "waiting"},
                "instructions": (f"iris-dev's IRIS server is waiting: {self.why}. Its tools appear in "
                                 "this session as soon as that is done, without a restart; call "
                                 "check_config first then. iris_dev_status says what is still missing."),
            }})
        elif method == "tools/list":
            self.send({"jsonrpc": "2.0", "id": mid, "result": {"tools": [STATUS_TOOL]}})
        elif method == "tools/call":
            self.why = not_ready(self.project, self.exe) or self.why
            self.send({"jsonrpc": "2.0", "id": mid, "result": {
                "content": [{"type": "text", "text": f"Not available yet: {self.why}."}]}})
        elif method == "ping":
            self.send({"jsonrpc": "2.0", "id": mid, "result": {}})
        elif mid is not None:
            self.send({"jsonrpc": "2.0", "id": mid,
                       "error": {"code": -32601, "message": f"iris-dev is waiting: {self.why}"}})

    def start_real(self, mid):
        """Start the real server and pass it this session's initialize, under the id `mid`.
        (process, its initialize reply), or (None, None) when it did not start."""
        env = server_env(self.project)
        try:
            proc = subprocess.Popen([str(self.exe), "mcp"], cwd=str(self.project), env=env,
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE)
        except OSError as e:
            self.why = f"iris-interop-dev could not be started: {e}"
            return None, None
        err = []

        def relay_stderr():
            for line in iter(proc.stderr.readline, b""):
                err.append(line.decode("utf-8", "replace").rstrip())
                sys.stderr.buffer.write(line)
                sys.stderr.flush()
        threading.Thread(target=relay_stderr, daemon=True).start()
        init = dict(self.init, id=mid)
        try:
            proc.stdin.write(json.dumps(init).encode("utf-8") + b"\n")
            proc.stdin.flush()
            while True:
                line = proc.stdout.readline()
                if not line:
                    raise OSError("it stopped before answering")
                try:
                    reply = json.loads(line)
                except ValueError:
                    continue
                if isinstance(reply, dict) and reply.get("id") == mid:
                    break
            if "error" in reply:
                raise OSError(str(reply["error"]))
            if mid == self.HANDOVER_ID:
                proc.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
                proc.stdin.flush()
        except OSError as e:
            proc.kill()
            proc.wait()
            time.sleep(0.2)
            said = " ".join(line for line in err if line.strip())[-600:]
            self.why = f"the IRIS server stopped at start ({said or e})"
            return None, None
        return proc, reply

    def relay(self, proc, announce: bool) -> int:
        def pump_out():
            for line in iter(proc.stdout.readline, b""):
                with self.lock:
                    self.out.write(line)
                    self.out.flush()
        pump = threading.Thread(target=pump_out, daemon=True)
        pump.start()
        if announce:
            self.send({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        while True:
            line = self.inbox.get()
            if line is None:
                break
            try:
                proc.stdin.write(line)
                proc.stdin.flush()
            except OSError:
                break
        try:
            proc.stdin.close()
        except OSError:
            pass
        code = proc.wait()
        pump.join(timeout=5)
        return code

    def serve(self) -> int:
        threading.Thread(target=self.read_stdin, daemon=True).start()
        while True:
            try:
                line = self.inbox.get(timeout=self.poll)
            except queue.Empty:
                line = b""
            if line is None:
                return 0
            if line and self.init is None and self.first_initialize(line):
                # The real server answered the session's own initialize: relay from here on.
                return self.relay(self.proc, announce=False)
            if line:
                self.answer(line)
            if self.init is None:
                continue
            why = not_ready(self.project, self.exe)
            if why:
                self.why = why
                continue
            if self.tried == self.stamp():
                continue
            proc, _ = self.start_real(self.HANDOVER_ID)
            if proc is None:
                self.tried = self.stamp()
                continue
            return self.relay(proc, announce=True)

    def first_initialize(self, line: bytes) -> bool:
        """The session's initialize, when the project is ready: start the real server with it and
        pass its own answer (its instructions included) back. False leaves it to answer()."""
        try:
            msg = json.loads(line)
        except ValueError:
            return False
        if not (isinstance(msg, dict) and msg.get("method") == "initialize"):
            return False
        why = not_ready(self.project, self.exe)
        if why:
            self.why = why
            return False
        self.init = msg
        proc, reply = self.start_real(msg.get("id"))
        if proc is None:
            self.tried = self.stamp()
            self.init = None
            return False
        self.proc = proc
        self.send(reply)
        return True


def main() -> int:
    arg = sys.argv[1] if len(sys.argv) > 1 else ""
    project = Path(arg) if arg and Path(arg).is_dir() else Path.cwd()
    exe = binary(os.environ)
    why = not_ready(project, exe) or "the IRIS server has not started yet"
    poll = float(os.environ.get("IRIS_DEV_MCP_POLL") or 3)
    return Waiting(project, exe, why, poll).serve()


if __name__ == "__main__":
    sys.exit(main())
