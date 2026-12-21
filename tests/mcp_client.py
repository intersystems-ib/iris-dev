"""tests/mcp.sh's driver: start scripts/mcp.py as Claude Code does and talk MCP to it.

A stand-in iris-interop-dev (a Python script) plays the real server. Each check prints PASS or FAIL;
the exit code is the number of failures. Not on Windows: the stand-in is a script, which only a
POSIX exec can start under the binary's name (install-windows in CI starts the real one there).
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import queue
import time
from pathlib import Path

MCP = Path(sys.argv[1])
fails = 0

FAKE = r'''#!/usr/bin/env python3
import json, os, sys
if sys.argv[1:] == ["--version"]:
    print("iris-interop-dev " + os.environ.get("FAKE_VERSION", "0.34.0")); sys.exit(0)
def log(s):  # what this server saw, beside the project (the tests read it)
    with open(os.path.join(os.getcwd(), "..", "fake.log"), "a") as f: f.write(s + "\n")
log("start")
if os.environ.get("FAKE_MODE") == "fail" or os.path.exists("FAIL"):
    print("Error: no password - refusing to continue", file=sys.stderr); sys.exit(1)
init = None
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize":
        init = m["params"]; log("initialize " + str(m["id"]))
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"protocolVersion": init["protocolVersion"],
              "capabilities": {"tools": {}}, "serverInfo": {"name": "fake", "version": "1"},
              "instructions": "FAKE-INSTRUCTIONS"}}), flush=True)
    elif m.get("method") == "notifications/initialized":
        log("initialized")
    elif m.get("method") == "tools/list":
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"tools": [{"name": "fake_tool",
              "inputSchema": {"type": "object"}}]}}), flush=True)
    elif m.get("method") == "tools/call":
        text = json.dumps({"client": init["clientInfo"]["name"], "toolset": os.environ.get("IRIS_TOOLSET"),
                           "server": os.environ.get("IRIS_SERVER"), "cwd": os.getcwd()})
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"content": [{"type": "text", "text": text}]}}), flush=True)
'''


def seen(work):
    f = work / "fake.log"
    return f.read_text().split("\n")[:-1] if f.exists() else []


def check(name, ok, detail=""):
    global fails
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else f"  [{detail}]"))
    if not ok:
        fails += 1


class Session:
    def __init__(self, project, data, env=None):
        e = dict(os.environ, CLAUDE_PLUGIN_DATA=str(data), IRIS_DEV_MCP_POLL="0.3", IRIS_SERVER="stray")
        e.update(env or {})
        self.p = subprocess.Popen([sys.executable, str(MCP), str(project)], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=e)
        self.q = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.n = 0

    def _read(self):
        for line in iter(self.p.stdout.readline, b""):
            self.q.put(json.loads(line))

    def send(self, msg):
        self.p.stdin.write(json.dumps(msg).encode() + b"\n")
        self.p.stdin.flush()

    def request(self, method, params=None, timeout=10):
        self.n += 1
        self.send({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}})
        return self.wait(lambda m: m.get("id") == self.n, timeout)

    def wait(self, pred, timeout=10):
        end = time.time() + timeout
        while time.time() < end:
            try:
                m = self.q.get(timeout=max(0.05, end - time.time()))
            except queue.Empty:
                break
            if pred(m):
                return m
        return None

    def initialize(self):
        r = self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                        "clientInfo": {"name": "test-client", "version": "0"}})
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return r

    def tools(self):
        r = self.request("tools/list")
        return [t["name"] for t in (r or {}).get("result", {}).get("tools", [])]

    def close(self):
        try:
            self.p.stdin.close()
        except OSError:
            pass
        try:
            return self.p.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.p.kill()
            return None


def setup(work, toml=True, binary=True, version="0.34.0", instances=False):
    proj, data = work / "proj", work / "data"
    shutil.rmtree(work, ignore_errors=True)
    (proj / ".claude").mkdir(parents=True)
    (data / "bin").mkdir(parents=True)
    (proj / ".claude" / "iris-dev.json").write_text('{"packs": ["legacy"]}')
    if toml:
        write_toml(proj, instances)
    if binary:
        install(data)
    return proj, data


def write_toml(proj, instances=False):
    body = 'host = "localhost"\nweb_port = 1\nnamespace = "OMS"\n'
    if instances:
        body = 'mode = "operate"\n[instance.a]\nhost = "localhost"\nweb_port = 1\nnamespace = "A"\n'
    (proj / ".iris-agentic-dev.toml").write_text(body)


def install(data):
    exe = data / "bin" / "iris-interop-dev"
    exe.write_text(FAKE)
    exe.chmod(0o755)


root = Path(tempfile.mkdtemp(prefix="iris-dev-mcp."))
try:
    # 1. A ready project: the real server's own answer reaches the client, instructions included.
    proj, data = setup(root / "ready")
    s = Session(proj, data)
    r = s.initialize()
    check("ready: the real server answers initialize", r and r["result"]["serverInfo"]["name"] == "fake", r)
    check("ready: its instructions reach the client", r and r["result"].get("instructions") == "FAKE-INSTRUCTIONS", r)
    check("ready: its tools are listed", s.tools() == ["fake_tool"])
    c = s.request("tools/call", {"name": "fake_tool", "arguments": {}})
    got = json.loads(c["result"]["content"][0]["text"]) if c else {}
    check("ready: the server sees the client's own initialize", got.get("client") == "test-client", got)
    check("ready: toolset from the runtime config, IRIS_SERVER removed, started in the project",
          got.get("toolset") == "routines" and got.get("server") is None
          and Path(got.get("cwd", "")).resolve() == proj.resolve(), got)
    check("ready: the session ends when the client closes", s.close() == 0)
    check("ready: one server, the session's initialize under its own id, then initialized",
          seen(root / "ready") == ["start", "initialize 1", "initialized"], seen(root / "ready"))

    # 2. No connection file yet: a waiting server, not a failed one; then the bootstrap writes it.
    proj, data = setup(root / "notoml", toml=False)
    s = Session(proj, data)
    r = s.initialize()
    check("no toml: initialize is answered (no failed start)", r and r["result"]["serverInfo"]["version"] == "waiting", r)
    check("no toml: the instructions say to bootstrap", r and "/iris-dev:bootstrap" in r["result"]["instructions"], r)
    check("no toml: tools/list carries the status tool", s.tools() == ["iris_dev_status"])
    c = s.request("tools/call", {"name": "iris_dev_status", "arguments": {}})
    check("no toml: the status tool names what is missing",
          c and ".iris-agentic-dev.toml" in c["result"]["content"][0]["text"], c)
    check("no toml: still running a while later", (time.sleep(1), s.p.poll())[1] is None)
    write_toml(proj)
    n = s.wait(lambda m: m.get("method") == "notifications/tools/list_changed", 10)
    check("toml written: the client is told the tools changed", n is not None)
    check("toml written: the real server's tools are listed", s.tools() == ["fake_tool"])
    c = s.request("tools/call", {"name": "fake_tool", "arguments": {}})
    got = json.loads(c["result"]["content"][0]["text"]) if c else {}
    check("toml written: the real server got the session's initialize", got.get("client") == "test-client", got)
    # Under an id of its own, so its answer cannot be taken for one the client is waiting for; and
    # followed by initialized, without which a server may refuse every request.
    check("toml written: one server, initialize under the handover id, then initialized",
          seen(root / "notoml") == ["start", "initialize iris-dev-handover", "initialized"], seen(root / "notoml"))
    s.close()

    # 3. The binary arrives after the session started (the session-start hook installs it).
    proj, data = setup(root / "nobin", binary=False)
    s = Session(proj, data)
    r = s.initialize()
    check("no binary: a waiting server that says it is not installed",
          r and "not installed" in r["result"]["instructions"], r)
    install(data)
    check("binary installed: tools changed", s.wait(lambda m: m.get("method") == "notifications/tools/list_changed", 10) is not None)
    check("binary installed: real tools", s.tools() == ["fake_tool"])
    s.close()

    # 4. The real server stops at start: the waiting server stays, with its message, and the next
    #    attempt waits for a change to the connection file.
    proj, data = setup(root / "fails")
    (proj / "FAIL").write_text("")
    s = Session(proj, data)
    r = s.initialize()
    check("server stops at start: initialize is still answered", r and r["result"]["serverInfo"]["version"] == "waiting", r)
    check("server stops at start: its message is in the instructions", r and "no password" in r["result"]["instructions"], r)
    check("server stops at start: no tools change while nothing changes",
          s.wait(lambda m: m.get("method") == "notifications/tools/list_changed", 1.5) is None)
    check("server stops at start: started once, not again at every poll",
          seen(root / "fails").count("start") == 1, seen(root / "fails"))
    (proj / "FAIL").unlink()
    time.sleep(0.05)
    write_toml(proj)  # a new mtime: tried again
    check("connection file changed: tried again, tools changed",
          s.wait(lambda m: m.get("method") == "notifications/tools/list_changed", 10) is not None)
    check("connection file changed: real tools", s.tools() == ["fake_tool"])
    s.close()

    # 5. Several instances and a binary too old for them: waiting, with the version named.
    proj, data = setup(root / "old", instances=True)
    s = Session(proj, data, {"FAKE_VERSION": "0.33.0"})
    r = s.initialize()
    check("instances, old binary: waiting, the versions named",
          r and "0.33.0" in r["result"]["instructions"] and "0.34.0" in r["result"]["instructions"], r)
    check("instances, old binary: the real server was not started", s.tools() == ["iris_dev_status"])
    s.close()
finally:
    shutil.rmtree(root, ignore_errors=True)

print(f"{fails} failure(s)")
sys.exit(min(fails, 100))
