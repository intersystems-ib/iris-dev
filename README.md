# iris-dev

The runtime for Claude Code on InterSystems IRIS code, and the `intersystems-ib` marketplace that
distributes it with its skill packs.

| Plugin | What it is | Repository |
| --- | --- | --- |
| `iris-dev` | The runtime: the IRIS MCP server, the edit loop, the bootstrap | this one |
| `iris-legacy` | Skill pack for legacy routines and globals: idioms, global map, characterization tests, lint | [iris-legacy-kit](https://github.com/intersystems-ib/iris-legacy-kit) |
| `iris-interop-skills` | Skill pack for interoperability productions: components, TDD, conformance review | [iris-interop-skills](https://github.com/intersystems-ib/iris-interop-skills) |

A pack depends on `iris-dev`, so installing a pack installs the runtime too. One runtime serves
every pack: a project with legacy code and productions has one IRIS server, one edit loop and one
bootstrap.

What `iris-dev` gives a Claude Code session in an IRIS code repository:

- **An MCP server**, [iris-interop-dev](https://github.com/intersystems-ib/iris-interop-dev),
  pinned, started in the project with the tool profile its packs need: `routines` for legacy,
  `interop` for productions, both for both. Each tool once, under one name.
- **An edit loop**, decided by where source control lives (below): with the files as the truth,
  every edit in the source dirs is uploaded and compiled, and compile errors come straight back
  to Claude; with IRIS as the truth, each edit starts from IRIS's version and each save is
  checked against it, so nobody's change is overwritten.
- **A bootstrap**, `/iris-dev:bootstrap`, that sets a repository up: connection, packs,
  source-control mode, `CLAUDE.md`, project settings, a proof that the loop works. It commits
  nothing.
- **Pinned tools** (iris-interop-dev, jq, uv), installed into the plugin's data directory on the
  first session and checked against the checksums in `versions.json`, with a weekly release
  watch that proposes pin bumps.

See [DESIGN.md](DESIGN.md) for how it is put together.

## Install

In the project (a git repository), add the marketplace and the packs the project needs, at
project scope:

```bash
claude plugin marketplace add intersystems-ib/iris-dev --scope project
claude plugin install iris-legacy@intersystems-ib --scope project           # legacy code
claude plugin install iris-interop-skills@intersystems-ib --scope project   # productions
```

Each pack brings `iris-dev`; `claude plugin install iris-dev@intersystems-ib --scope project`
installs the runtime alone. Then ask Claude for `/iris-dev:bootstrap`.

`--scope project` records the marketplace and the plugins in the project's
`.claude/settings.json`, so teammates who open the repo are offered the same ones. At the first
session start, a hook installs the pinned tools into the plugin's data directory
(`~/.claude/plugins/data/iris-dev-intersystems-ib/`); `/iris-dev:setup` checks or repeats that,
keeping each download whose checksum matches. In that first session the MCP server started
before uv was there and could not run; Claude Code then skips it for 15 minutes, in new sessions
too, so the session-start line asks you to reconnect `plugin:iris-dev:iris` in `/mcp`. Later, a
project that is not ready yet (no `.iris-agentic-dev.toml` before the bootstrap, or the binary
still being installed) gets a waiting server with one tool, `iris_dev_status`, and the IRIS tools
take its place in the same session as soon as the bootstrap has written the connection file.

On native Windows, one command does all of it, in PowerShell, in the project's folder, with no
admin rights:

```powershell
$env:IRIS_DEV_PACKS='legacy'; powershell -ExecutionPolicy Bypass -c "irm https://raw.githubusercontent.com/intersystems-ib/iris-dev/main/install.ps1 | iex"
```

[`install.ps1`](install.ps1) installs Git for Windows for the current user when there is none
(its installer checked against the sha256 GitHub publishes) and points `CLAUDE_CODE_GIT_BASH_PATH`
at its Git Bash; installs Claude Code when the `claude` command is missing; in a git repository,
adds the marketplace, `iris-dev` and the packs in `IRIS_DEV_PACKS` (`legacy`, `interop`) at
project scope, and installs iris-dev's tools right away. It keeps what is done: after a failure,
run it again.

Platforms: macOS (arm64, x86_64), Linux (x86_64, arm64) and Windows (x86_64). On Windows, Git for
Windows is required: Claude Code runs the hooks in its Git Bash. Claude Code in WSL is Linux.

Requirements: `bash`, `git`, `curl`, `unzip` (on Windows, Git for Windows brings the first three
and Windows' own `tar.exe` stands in for `unzip`); Docker for a project whose IRIS runs in Docker.
iris-dev brings its own `jq` and [`uv`](https://docs.astral.sh/uv/); uv starts the MCP server on a
Python 3.9 or later from the machine, or one it downloads once where there is none.

### From iris-legacy 0.x

iris-legacy 0.x was the runtime and the legacy skills in one plugin. In such a project,
`/iris-dev:bootstrap` offers the migration (`bootstrap.sh migrate`): the runtime keys of
`.claude/iris-legacy.json` move to `.claude/iris-dev.json` (`ccr` becomes `server` with provider
CCR), the sync record and the conflicts folder move, and `.claude/settings.json` swaps the
`iris-legacy-kit` marketplace for `intersystems-ib`. The tool names change from
`mcp__plugin_iris-legacy_iris__*` to `mcp__plugin_iris-dev_iris__*`. Review the diff and commit.

## Project files

The hooks and the MCP server act only in a project that has both of these (the bootstrap writes
them):

`.iris-agentic-dev.toml`, the IRIS the MCP server and the hooks use:

```toml
host = "localhost"
web_port = 46080          # the Web Gateway's port: Atelier REST, not the superserver
namespace = "APP"         # a development namespace, never production
username = "_SYSTEM"
password = "SYS"          # Docker dev stack only. For an existing instance the bootstrap writes no
                          # credentials: each developer sets IRIS_USERNAME and IRIS_PASSWORD in
                          # .claude/settings.local.json (gitignored)
container = "app-iris"    # Docker dev stack only
```

`.claude/iris-dev.json`, the runtime config:

```json
{
  "sourceDirs": ["src"],
  "environment": "existing",
  "sourceControl": "client",
  "packs": ["legacy", "interop"],
  "uploadOnSave": true,
  "tests": { "package": "App.Test" }
}
```

- `sourceDirs`: ObjectScript under these is the project's code. Anything elsewhere is never sent
  to IRIS.
- `environment`: `docker` (the generated stack) or `existing` (a development instance).
- `sourceControl`: `client`, `server` or `none`, below. `provider` names the server-side system
  when there is one (`CCR`); `layout` and `workingCopy` say where the files are in server mode.
- `packs`: the skill packs the project uses. They choose the MCP server's profile: `legacy` →
  `routines`, `interop` → `interop`, both → `interop,routines`. `toolset` overrides it with any
  profile the pinned iris-interop-dev has; a name it does not have stops the server, which lists
  the ones it has. An `IRIS_TOOLSET` in the environment changes nothing, nor does an
  `IRIS_INTEROP_SCM`: the server's source-control mode comes from `sourceControl` too.
- `uploadOnSave`: upload and compile each edit in the source dirs. On for the legacy pack, off for
  interop alone, whose skills put classes through the MCP's `iris_doc`.
- `tests`, `container`: the `%UnitTest` package, the Docker stack's IRIS container.
- `publish` (optional): a command run from the project root after an edit under `dir`.
- `sync` (optional): `match` and `exclude` patterns over IRIS document names, for a local copy of
  part of the namespace when IRIS holds the truth.

A pack keeps its own settings in its own file (`.claude/iris-legacy.json` for the legacy pack's
error trap and lint switches). Restart Claude Code after changing the runtime config.

## Source control

Where people edit today decides which side holds the truth, and the hooks work from that.

| `sourceControl` | The truth | The local files | Before an edit | After an edit (with `uploadOnSave`) |
| --- | --- | --- | --- | --- |
| `client` | the files: git or SVN on each developer's machine | the code | — | upload and compile. On a shared instance the upload is checked: a document someone changed in IRIS since this copy last uploaded it is not overwritten; IRIS's version goes to `.claude/iris-dev-conflicts/`, and saving again is the decision to overwrite it |
| `server` | IRIS, with source-control hooks in the namespace (a `%Studio.SourceControl` class, CCR among them) | a copy, out of git | the copy is refreshed from IRIS if IRIS has a newer version | save checked against the version the copy came from, compile; a save the hooks refuse comes back with their reason |
| `none` | IRIS, with no source control (code edited in Studio or over `isfs://`) | a copy, which git records as the history of the code | as `server` | as `server` |

With IRIS as the truth (`server`, `none`):

- Each session starts by refreshing the copy from IRIS, only the documents whose IRIS version
  moved. The bootstrap takes the first copy.
- When IRIS changed under local edits, IRIS wins: the file gets IRIS's version and the local text
  goes to `.claude/iris-dev-conflicts/yours/`, to be re-applied.
- Nothing is deleted on either side by a sync: a document deleted in IRIS is reported.
- In `none`, the bootstrap proposes a baseline commit of the first copy, and each sync's changes
  can be proposed as one commit. Nothing is committed on its own.
- In `server`, the copy can live in the project (`layout: separate`, the default), with the
  team's working copy of the server's repository readable but not editable
  (`workingCopy`); or the project can be that working copy (`layout: inside`): no local copy,
  code files not editable, every change through the MCP. With provider CCR, `CLAUDE.md` carries
  the CCR rules: never check in, never move a CCR's state.

The record of which IRIS version each copy came from is `.claude/iris-dev-sync.json`, per
developer and gitignored, like `.claude/iris-dev-conflicts/`.

## One IRIS server per project

A second IRIS server in the same session shows Claude the same tools twice under two names,
usually on the same namespace, and the permission rules cover only one of them. The bootstrap
writes `mcp__iris-interop-dev` and `mcp__iris-agentic-dev` into `permissions.deny` in
`.claude/settings.json`: a deny rule without a tool name hides all of that server's tools in this
project, for everyone who opens it. If it finds an IRIS server under another name, it names it
and the command to remove it. Better still, keep IRIS servers out of user scope altogether.

## IRIS licence units

iris-interop-dev ends every web session it opens (`IRISLogout=end`, and `CacheLogout=end` for
Caché), so on a key that counts users, edits do not use up units; each MCP server holds one
session. The generated Docker stack also ends idle `/api/atelier` sessions after 60 s.

## What it contains

| Path | What |
| --- | --- |
| `.claude-plugin/marketplace.json` | The `intersystems-ib` marketplace: `iris-dev` here, the packs from their repositories |
| `plugins/iris-dev/versions.json` | The only place versions and checksums are pinned: iris-interop-dev, jq, uv |
| `plugins/iris-dev/hooks/hooks.json` | SessionStart: install the tools, refresh the local copy (IRIS as the truth). PreToolUse on edits: start from IRIS's version. PostToolUse on edits: upload and compile |
| `plugins/iris-dev/.mcp.json`, `scripts/mcp.py` | MCP server `iris`: the pinned iris-interop-dev in the project root, its profile and source-control mode from the runtime config |
| `plugins/iris-dev/scripts/setup.sh` | Installs and checks the pinned tools (`--check`, `--hook`) |
| `plugins/iris-dev/scripts/pre-edit.sh`, `post-edit.sh`, `sync.sh` | The edit loop |
| `plugins/iris-dev/scripts/bootstrap.sh` | The bootstrap's steps: `detect`, `write`, `migrate`, `scm-class`, `sync`, `prove` |
| `plugins/iris-dev/scripts/common.sh` | Shared project and config lookup, Windows paths |
| `plugins/iris-dev/templates/` | What the bootstrap writes: the `CLAUDE.md` block, permissions, `.gitignore` lines, the Docker stack |
| `plugins/iris-dev/skills/` | `bootstrap`, `setup` |
| `install.ps1` | Windows: Git for Windows, Claude Code, iris-dev and the packs in the project, in one step |
| `tools/release-watch.sh`, `.github/workflows/release-watch.yml` | The release watch |
| `tests/`, `.github/workflows/tests.yml` | The test suites, run by CI on Linux, macOS and Windows |

## Tests

The tests never download anything. Fetch the pinned tools once into `.test-data/` (gitignored):

```bash
CLAUDE_PLUGIN_DATA="$PWD/.test-data" plugins/iris-dev/scripts/setup.sh    # once, needs network
```

```bash
tests/smoke.sh          # manifests validate; a fresh install from the kept downloads, also with
                        # no jq on the machine; a re-run changes nothing; a wrong checksum is refused
tests/install.sh        # marketplace add and install at project scope in a throwaway project
tests/hooks.sh          # hook routing, the source-control modes against a stand-in binary, the MCP
                        # server's tool list per pack, and what the launcher passes the server
tests/bootstrap.sh      # detect, write in every mode and layout, migrate from iris-legacy 0.x,
                        # refusals, idempotence, other IRIS servers named, no password leaked
tests/mcp.sh            # the MCP launcher: a waiting server until the project is ready, then the
                        # real one in the same session (not on Windows: the stand-in is a script)
tests/release-watch.sh  # the release watch against captured GitHub and PyPI answers
```

Each suite prints its count of checks. The live checks run only when asked:
`IRIS_DEV_TEST_LIVE=host:webport/NAMESPACE` with `IRIS_USERNAME` and `IRIS_PASSWORD`, against a
development namespace; they write a `ZZIRISDEVPROBE` routine and delete it.

## Release watch

`tools/release-watch.sh` compares each pin with the tool's latest release and never downloads a
tool: new checksums are the sha256 digests the release publishes. `--updates` lists them,
`--write [TOOL...]` rewrites the pins (all or nothing), and `--pr [TOOL...]` makes a
`pin/<tool>-<version>` branch with one commit; only `--push` pushes and opens it. The weekly
workflow does that per tool, with the new pin installed and tested on the runner.

## Licence

MIT, see [LICENSE](LICENSE). The tools iris-dev installs keep their own licences.
