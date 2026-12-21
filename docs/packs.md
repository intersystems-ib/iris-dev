# Writing a skill pack for iris-dev

A skill pack is a Claude Code plugin that adds skills, agents and hooks for one kind of IRIS code
and runs on the iris-dev runtime. `iris-legacy` (routines and globals) and `iris-interop-skills`
(productions) are the two so far. This is what a pack can rely on, and what it must do.

## What iris-dev provides

- **One IRIS MCP server**, `iris`, in the plugin `iris-dev`: the tools are named
  `mcp__plugin_iris-dev_iris__<tool>`. Match tools with a pattern that does not name the server
  (`mcp__.*__iris_doc`), so a project that registers iris-interop-dev under another name still
  works. The server's profile is chosen from the packs (`legacy` → `routines`, `interop` →
  `interop`, both → `interop,routines`); a new pack that needs another profile adds its mapping
  to iris-dev's `scripts/mcp.py`.
- **The connection**, `.iris-agentic-dev.toml` (host, web port, namespace), and the developer's
  credentials in the environment. A pack never asks for a password.
- **The edit loop.** When `uploadOnSave` is on, every edit of a `.mac`, `.int`, `.inc` or `.cls`
  file in the source dirs is uploaded and compiled by iris-dev's hook. When it is off, nothing is
  uploaded on save, and the pack's workflow puts documents through `iris_doc`. When IRIS holds the
  truth (`sourceControl` `server` or `none`), each edit first refreshes the file from IRIS,
  whatever the pack does next.
- **The bootstrap**, `/iris-dev:bootstrap`, which writes the connection, `.claude/iris-dev.json`,
  the project settings and iris-dev's block of `CLAUDE.md`, then hands over to each pack's init
  skill.

## The runtime config a pack reads

`.claude/iris-dev.json` (read it, never write it; a key may be missing):

| Key | Meaning |
| --- | --- |
| `sourceDirs` | the folders that hold the project's ObjectScript (may be empty in the `inside` layout) |
| `environment` | `docker` or `existing` |
| `sourceControl` | `client` (the files are the truth), `server` (IRIS, with source-control hooks), `none` (IRIS, no source control) |
| `provider` | the server-side system, `CCR` when it is CCR |
| `layout` | in server mode: `separate` (a local copy) or `inside` (the project is the server's working copy; code files are not editable) |
| `packs` | the packs the project uses: `legacy`, `interop` |
| `uploadOnSave` | iris-dev's hook uploads and compiles each edit |
| `tests.package` | the `%UnitTest` package |
| `instances` | with several IRIS instances: `{<name>: {sourceDirs, sourceControl, provider?, sync?}}`. `sourceDirs` then lists every instance's folders, and an instance's own `sourceControl` and `provider` override the top-level ones for its files |

The 0.x names `files` and `ccr` are not used here. For the old readers, iris-dev also writes
`IRIS_INTEROP_SCM=ccr` (project settings) and `.claude/iis-scm` under CCR, and neither otherwise.

## Several IRIS instances

A project can reach several IRIS instances (`bootstrap.sh add-instance`). The connection file then
has `mode = "operate"` and one `[instance.<name>]` block per instance, each with its own
`source_control`. On the `iris` server:

- every tool that reaches IRIS takes `server: "<name>"`; without it a call is refused
  (`SERVER_REQUIRED`), and an unknown name is refused too (`SERVER_NOT_FOUND`). Nothing goes to a
  default instance;
- `check_config` without `server` lists the instances under `instances`;
- each instance has its own write gate, so one may be LIVE and read-only beside a development one.

A file belongs to the instance whose `sourceDirs` hold it. A pack that writes into IRIS on the
developer's behalf finds the instance from the file's folder, the way iris-dev's hooks do, and
passes it as `server`. A one-shot `iris-interop-dev` command (`compile`, `hook`, `sync`) takes
`--server` or `IRIS_SERVER`.

## What a pack must do

1. **Depend on iris-dev**: `"dependencies": ["iris-dev"]` in its `plugin.json`, and be listed in the
   `intersystems-ib` marketplace, so that the dependency resolves (from another marketplace it
   needs `allowCrossMarketplaceDependenciesOn` in that marketplace).
2. **Ship no MCP server for IRIS.** A second server shows Claude every tool twice.
3. **Keep its own settings in its own file**, `.claude/<pack>.json`, and act only where both that
   file and `.claude/iris-dev.json` exist.
4. **Offer an init skill**, `/<pack>:init`, that iris-dev's bootstrap can hand over to: it writes
   the pack's file and its own block of `CLAUDE.md` (`<!-- <pack>:begin -->` ... `<!-- <pack>:end -->`),
   replaces that block when it runs again, and commits nothing.
5. **Follow the source-control mode.** With IRIS as the truth, the local files are a copy: never
   treat a local file as newer than IRIS, never write a document into IRIS without the version
   check (`iris_doc` put checks against the version the session read), and never commit or check
   in on the developer's behalf. In the `inside` layout, change code only through the MCP.
6. **Pin its own tools** in its data directory, if it has any; it cannot rely on iris-dev's (a
   plugin's data directory is not a contract for other plugins).

## iris-interop-skills 2.0: what changes

Compared with 1.x, which runs on any IRIS server and knows the modes `files` and `ccr`:

- `dependencies: ["iris-dev"]`; listed in `intersystems-ib` (it is, from its repository). Its own
  `iris-interop-skills` marketplace would need iris-dev listed there too, or
  `allowCrossMarketplaceDependenciesOn: ["intersystems-ib"]`.
- `iis_scm.py`: read `sourceControl`, `provider` and `layout` from `.claude/iris-dev.json` first,
  then the 1.x sources. `client` is `files`; `server` with provider `CCR` is `ccr`; `server`
  otherwise and `none` are new: IRIS holds the truth, so the "write `src/` first" gate (rule 7)
  becomes "keep the copy in step" (the file is iris-dev's copy, refreshed before each edit), and
  in the `inside` layout the gate must not ask for a file write the project settings deny.
- With `uploadOnSave` off (interop alone, the default), its `iris_doc` put after writing the file
  stays the workflow; with the legacy pack too (`uploadOnSave` on), iris-dev's hook already
  uploads every edit, so the session rule should say to skip the put for files in the source dirs.
- Several instances: its gates must accept and require `server` on the IRIS tools, and read the
  mode of the instance a file belongs to (`instances` in `.claude/iris-dev.json`). 1.x knows one
  mode per project, so iris-dev writes `ccr` for it only when every instance is under CCR, and
  `files` otherwise, which keeps its write gates on.
- An `init` skill for iris-dev's bootstrap to hand over to (its block of `CLAUDE.md`, the test
  package convention, `.claude/iis-source-roots` from `sourceDirs`).
