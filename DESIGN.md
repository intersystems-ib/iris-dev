# Design

iris-dev is the part of a Claude Code setup for IRIS code that every kind of IRIS project needs:
one MCP server on the project's development namespace, an edit loop that keeps the files and
IRIS from overwriting each other, and a bootstrap that writes the project's configuration. What
differs between kinds of code (legacy routines, productions) lives in skill packs, each in its
own repository, that depend on it.

## 1. Three repositories, one marketplace

| Repository | Plugin | Owns |
| --- | --- | --- |
| `iris-dev` (this one) | `iris-dev` | the MCP server, the edit loop, the bootstrap, the pinned runtime tools, the `intersystems-ib` marketplace, `install.ps1` |
| `iris-legacy-kit` | `iris-legacy` | legacy idioms, global map, characterization tests, lint (ascot, ast-grep), its own pinned tools |
| `iris-interop-skills` | `iris-interop-skills` | production skills, agents and their gates |

Why the runtime is separate: before, iris-legacy carried the server and the edit loop, so a
project with productions either installed the legacy plugin for its runtime or ran a second IRIS
server. One runtime that every pack depends on (`dependencies` in plugin.json, resolved within
the marketplace) means one server, one set of permission rules, one bootstrap, and the edit loop
for every pack, whether the session's tools come from iris-dev's server or not: the hooks run
iris-interop-dev as a command line, not through the MCP.

Each repository releases on its own. The marketplace lists `iris-dev` from this repository
(`./plugins/iris-dev`) and the packs from theirs (`git-subdir`, `github`).

`iris-legacy` is listed at a release tag (`ref: iris-legacy-vX.Y.Z`), not at `main`, so a merge in
iris-legacy-kit reaches users only when it is released: tag the merge commit, then move the `ref`
here. `iris-interop-skills` follows its default branch, because its own session releases it
several times a week and would otherwise need a change here each time; its `plugin.json` version
still decides when installed copies update.

```
iris-dev/
  .claude-plugin/marketplace.json        intersystems-ib: iris-dev, iris-legacy, iris-interop-skills
  plugins/iris-dev/
    .claude-plugin/plugin.json
    .mcp.json                            MCP server `iris`, through scripts/mcp.py
    hooks/hooks.json                     SessionStart: tools, sync. Pre/PostToolUse on edits
    skills/bootstrap, skills/setup
    scripts/                             setup, mcp.py, pre-edit, post-edit, sync, bootstrap, common
    templates/                           CLAUDE.md block, permissions, .gitignore lines, Docker stack
    versions.json                        iris-interop-dev, jq, uv: versions and checksums
  install.ps1
  tools/release-watch.sh
  tests/
```

## 2. Configuration: one file per owner

| File | Owner | Holds |
| --- | --- | --- |
| `.iris-agentic-dev.toml` | iris-interop-dev | host, web port, namespace, container; credentials only for the Docker stack |
| `.claude/iris-dev.json` | iris-dev | source dirs, environment, source-control mode (provider, layout, working copy), packs, upload-on-save, toolset, tests, publish, sync scope |
| `.claude/iris-legacy.json` | iris-legacy | error trap, lint switches |
| `.claude/settings.json` | Claude Code | permissions, marketplace, enabled plugins, `IRIS_INTEROP_SCM=ccr` for iris-interop-skills 1.x under CCR |

A hook acts only in a project with both the connection file and `.claude/iris-dev.json`. An
iris-legacy 0.x project (only `.claude/iris-legacy.json`) is left alone until it is migrated.

**What the server is given.** `mcp.py` sets `IRIS_TOOLSET` and `IRIS_INTEROP_SCM` from the runtime
config and never takes them from the environment, so that a value set for another server, or left
in a shell, cannot change this project's server. The profile follows the packs (`legacy` →
`routines`, `interop` → `interop`, both → `interop,routines`) unless `toolset` names one.

**Upload on save.** The legacy pack's workflow is to edit files and let the hook compile them; the
interop pack's is to put classes through `iris_doc` after writing the file. Both at once uploads
the same class twice, so `uploadOnSave` is on with the legacy pack and off with interop alone.
The pre-edit refresh and the session-start sync do not depend on it: when IRIS holds the truth,
every edit must start from IRIS's version whoever uploads it.

## 3. Three source-control modes

The mode answers one question, where do people edit today, and decides which side holds the
truth.

- `client`: the files, under git or SVN on each machine. After an edit: upload and compile. On a
  shared instance the upload is checked against the IRIS version this copy last saw.
- `server`: IRIS, with a source-control class in the namespace (CCR is the provider `CCR`). The
  local files are a copy. Before an edit the copy is refreshed if IRIS moved; a save is checked
  and the class's refusal comes back to Claude. Two layouts: `separate` (the copy in the
  project, out of git; the team's working copy readable through `additionalDirectories` and
  denied to Edit and Write), and `inside` (the project is the working copy: no copy, code files
  denied to Edit and Write, every change through the MCP).
- `none`: IRIS, with no source control. The copy is the only history the code will have, so the
  bootstrap proposes a baseline commit and `CLAUDE.md` asks Claude to propose one commit per sync
  that brought changes. Nothing commits on its own.

The bootstrap asks the question, then reads the namespace's source-control class
(`scm-class`) and checks the answer against it. The same mode reaches three places: the hooks
(`--truth`, `--sync-store`), iris-interop-dev's server (`IRIS_INTEROP_SCM`: `client`, `server`,
`none`, set by `mcp.py` from the runtime config), and iris-interop-skills 1.x, which knows only
`files` and `ccr` and reports any other value as a mistyped mode at every session start. So
`.claude/iis-scm` and `IRIS_INTEROP_SCM` in the project settings say `ccr` for server mode under
CCR and nothing otherwise (`files`, the default, which keeps its write gates on). A pack that needs
the three modes reads `sourceControl` from `.claude/iris-dev.json` ([docs/packs.md](docs/packs.md)).

## 4. Bootstrap (`/iris-dev:bootstrap`)

1. `detect`: the code (headers, source dirs, tests), git or SVN, an existing configuration, an
   iris-legacy 0.x project (then `migrate`), other IRIS servers (names and connection variables,
   never a password), Docker ports.
2. Packs, environment (Docker stack or existing instance), source-control mode, layout.
3. `write`: connection file, runtime config, `CLAUDE.md` block (rendered from nested tags for the
   mode, layout, provider and upload), settings, `.gitignore`. Refuses a namespace that looks
   like production unless told otherwise, and a folder with neither git nor SVN.
4. Credentials from the developer's environment, never asked in the conversation; the server
   restarted; `scm-class`; the first `sync` when IRIS holds the truth; `prove` (a probe routine
   compiled and deleted, skipped under server-side source control, whose hooks would record it,
   and when upload-on-save is off).
5. The packs' own init (`/iris-legacy:init`).
6. The diff is shown; nothing is committed.

## 5. Platforms and tools

macOS, Linux and native Windows (x86_64). On Windows Claude Code runs hooks in Git Bash with
`C:/...` paths (`C:\...` in the hook input); `common.sh` converts them, runs `jq -b`, and adds
`.exe`. The MCP server starts through iris-dev's own uv (`${CLAUDE_PLUGIN_DATA}/bin/uv run
--script scripts/mcp.py`) on every platform, because Claude Code starts a server without a shell.
jq and uv are pinned like iris-interop-dev; on a machine without jq, `setup.sh` reads the jq pin
with awk first. A running `.exe` cannot be replaced, so `setup.sh` renames it aside. Plugins with
a top-level `bin/` are refused by claude.ai and Cowork, so the tools go to `${CLAUDE_PLUGIN_DATA}`.

## 6. Tests

Offline: tools downloaded once into `.test-data/`, a curl stand-in blocks network fetches, and
the source-control modes are checked against a stand-in iris-interop-dev that logs its arguments.
CI runs every suite on Linux, macOS and Windows, and `install.ps1` on Windows up to Claude Code
starting the server. The live compile check runs only when `IRIS_DEV_TEST_LIVE` names an instance.

## 7. Known limits

- A pack and iris-dev must come from the same marketplace for `dependencies` to resolve; a pack
  installed from another marketplace needs `allowCrossMarketplaceDependenciesOn`.
- With IRIS as the truth, the local copy is as fresh as the last check (session start, and each
  document before its edit). A conflict sets the local edit aside rather than merging.
- The source-control mode is checked against the namespace once, at bootstrap.
- Permission policy cannot ship in a plugin; the bootstrap writes it into the project settings.
  Only the two standard IRIS server names are denied up front.
- Windows: the `Edit(//c/...)` form of the working-copy deny rules has not been tested there.
- In the first session the MCP server starts before its tools are installed; the session-start
  line says to reconnect it. `install.ps1` installs them beforehand.
