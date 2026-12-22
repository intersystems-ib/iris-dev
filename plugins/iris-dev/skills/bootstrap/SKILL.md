---
name: bootstrap
description: Connect a project to its InterSystems IRIS instance for Claude Code - find the code, choose the skill packs (legacy routines and globals, interop productions, or both), connect to a Docker or an existing development IRIS, settle where source control lives (client, server or none, and in server mode the layout), write CLAUDE.md, the connection file, the runtime config and the project settings, take the local copy from IRIS when IRIS holds the truth, prove the connection and the edit loop, then run each pack's own init. Also adds a second (or third) IRIS instance to a project, for example the interoperability instance beside the legacy application it integrates with, and migrates an iris-legacy 0.x project. Use when the user asks to bootstrap, onboard, set up or connect a project to IRIS, or when a hook or the MCP server says the project has no .iris-agentic-dev.toml or .claude/iris-dev.json.
---

# Bootstrap a project for iris-dev

iris-dev's MCP server and hooks act only in a project that has a connection file
(`.iris-agentic-dev.toml`) and a runtime config (`.claude/iris-dev.json`). This skill writes
them, with the rest of the setup, by running one script step by step and asking the user what
only they can decide. **It commits nothing**: the user reviews the result with `git diff`.

All steps run the same script, from the project root:

```bash
S="${CLAUDE_PLUGIN_ROOT}/scripts/bootstrap.sh"
export CLAUDE_PLUGIN_DATA="${CLAUDE_PLUGIN_DATA}" CLAUDE_PROJECT_DIR="${CLAUDE_PROJECT_DIR}"
```

(Set both variables in the same command as each call: shell state does not carry over.)

## 1. Find what is there

Run `"$S" detect` and summarise its JSON for the user in a few lines: how many routines and
classes, in which folders (`sourceDirs`), test classes and their package, what is already there
(`existing`), and other IRIS MCP servers (`otherServers`).

- `legacyProject: true`: an iris-legacy 0.x project. Run `"$S" migrate`, show what it changed,
  then continue at step 4 (the connection and source control are settled already); the write step
  keeps the files that exist.
- `git: false` and `svn: false`: stop. Ask the user to put the project under version control
  first (an empty git repository is fine when the code lives only in IRIS); every change Claude
  makes must be reviewable and reversible.
- `existing` lists `.iris-agentic-dev.toml` or `.claude/iris-dev.json`: the project was
  bootstrapped before. The write step keeps those files; go to step 4 unless the user wants to
  start over (then they move the files away themselves).
- `otherServers`: an IRIS MCP server registered elsewhere (often `iris-interop-dev` at user scope,
  from the iris-interop-skills README). Its `env` shows the instance it connects to: offer it as
  the answer to step 3's connection questions, so the user need not type it again. Passwords are
  never shown, and you never ask for one.
- `headerless` not empty: routine files without a `ROUTINE` header. The edit loop cannot take
  them; with the legacy pack, `/iris-legacy:init` converts them (step 6).

## 2. Ask which skill packs the project uses

One question, several answers allowed:

- **legacy**: routines and globals (iris-legacy). Turns on upload-on-save: every edit of a
  source file is uploaded and compiled by a hook.
- **interop**: interoperability productions (iris-interop-skills). The agent saves to IRIS with
  `iris_doc` after writing the file, as the interop skills require.

Each pack becomes `--pack legacy` or `--pack interop` in step 3. The packs also choose the MCP
server's tool profile (`routines`, `interop`, or both).

## 3. Ask where IRIS runs, and where source control lives

First where IRIS runs (one question, two options):

- **Docker**: iris-dev generates a development IRIS (Community by default; licensed with an
  `iris.key`) and a Web Gateway, on free ports, plus `scripts/up.sh`, `down.sh`, `load.sh`,
  `check.sh`, `test.sh`, `iris.sh`. Needs Docker. The namespace defaults to the project name.
- **An existing development instance**: ask for the host, the web server port (the one that
  serves `/api/atelier`, e.g. 80, 443 or 52773), an optional URL prefix, http or https, and the
  namespace. **Never ask for the password in the conversation.**

For an existing instance, then ask **where source control lives**. It decides what the files
are, so never guess it; `write` refuses an existing instance without it. Three options:

- **Git on the developers' machines** (`client`): the repository's files are the truth.
- **Source-control hooks in IRIS** (`server`): a `%Studio.SourceControl` class in the namespace
  runs on every save (CCR, a customer's SVN class, another). IRIS is the truth; people commit with
  the provider's own tools.
- **No source control yet** (`none`): the code lives in IRIS. If the user is unsure between
  `client` and `none`, ask **where people edit today**: in IRIS (Studio, VS Code over `isfs://`)
  means `none`; local files they upload means `client`.

Evidence to offer with the question: code in the repository (`files` in the detect output)
points to `client`. If the user does not know, say that step 4 reads the namespace's
source-control class and checks the answer.

In **server** mode, ask for the layout:

- **Separate project** (default, `--layout separate`): this folder is its own small repository,
  with a local copy of the namespace's code kept out of git and refreshed from IRIS. If the
  developer has the IRIS-side working copy on this machine (the folder the hooks export to), pass
  it as `--working-copy DIR`: Claude may read it, never write it.
- **Inside the working copy** (`--layout inside`): this folder is the IRIS-side working copy
  itself, and CLAUDE.md and `.claude/` are versioned next to the code. Its code files are denied
  to Edit and Write; code changes go through the MCP only.

A Docker instance is the developer's own, with the code in git: always `client`, no question.

With a local copy of IRIS (`none`, or `server` with the separate layout) the user can limit it to
part of the namespace: `--sync-match GLOB` and `--sync-exclude GLOB` (repeatable, document names,
e.g. `'APP*.mac'`, `'App.*.cls'`). The InterSystems libraries an interop or health namespace maps
in (`Ens*`, `HS.*`, …) are left out anyway.

Then run, for example:

```bash
"$S" write --mode docker --pack legacy
"$S" write --mode existing --pack interop --host iris-dev.example --web-port 443 --scheme https --namespace APPDEV --source-control client
"$S" write --mode existing --pack legacy --pack interop --host localhost --web-port 52773 --namespace APPDEV --source-control server --layout separate --working-copy 'C:/svn/app'
"$S" write --mode existing --pack legacy --host localhost --web-port 52773 --namespace APPDEV --source-control none --sync-match 'APP*'
```

Optional: `--source-dir DIR` (repeat; default the detected folders), `--test-package PKG`,
`--publish DIR=CMD`, `--name NAME` and `--iris-tag TAG` (Docker). The script refuses a namespace or
host that looks like production (`prod`, `prd`, `live`, `%SYS`). If the user confirms that it is
not production (a namespace such as `PRODUCTS`), add `--not-production`; never add it on your own.

Show the user the list the script prints (written and kept), and pass on its notes about other
IRIS MCP servers: two servers show Claude the same tools twice. A server named `iris-interop-dev`
or `iris-agentic-dev` is hidden by the deny rules written; offer to remove it with
`claude mcp remove <name>` (the user runs it; it changes their own configuration).

## 4. Bring IRIS up and prove the connection

- Docker: `scripts/up.sh` (it builds the image the first time, a few minutes; tell the user).
- Existing instance: each developer puts their credentials in `.claude/settings.local.json`,
  which is gitignored and which the generated settings stop you from reading:

  ```json
  { "env": { "IRIS_USERNAME": "their user", "IRIS_PASSWORD": "their password" } }
  ```

  Ask the user to add it themselves, then to **restart Claude Code** (the environment, the MCP
  server and the hooks read it at session start) and run this skill again; it continues here.

**Check the source-control answer against the namespace** (existing instance): read its class
with `iris_execute`:

```objectscript
write ##class(%Studio.SourceControl.Interface).SourceControlClassGet()
```

and pass what it wrote to `"$S" scm-class "<class>"` (empty output: `"$S" scm-class ""`). If
`suggests` does not include the mode chosen in step 3, show the user `why` and ask again. In
server mode, if `.claude/iris-dev.json` has no `provider`, add the one `scm-class` returned
(`CCR` for CCR): the CLAUDE.md block names it. To change the mode, the user moves
`.claude/iris-dev.json` away and step 3 runs again (the other files are kept).

**With a local copy of IRIS, take it now:** `"$S" sync --check` first (it lists what a sync
would write, and reads only the namespace's listings), show the user the counts, then `"$S" sync`.
A file already in the source directory that differs from IRIS gets IRIS's version, and its text
goes to `.claude/iris-dev-conflicts/yours/`: list those for the user. In `none` mode, propose a
first commit of the copy as its baseline; the developer decides.

If the sync says the test package was a guess (step 3 ran before any code was local, so it took
`<NAMESPACE>.Test`), run `"$S" write` again with the same arguments: it replaces the guess, in
`.claude/iris-dev.json` and in the CLAUDE.md block alike, with the package of the test classes
the copy brought. Edit neither by hand: a later write would put the block back.

Then `"$S" prove`. It checks the tools, Atelier REST and the namespace. With upload-on-save it
also checks that a probe routine compiles through the edit hook and that a broken one comes back
as a hook error, and deletes the probe from IRIS again. In server mode it writes no probe: the
namespace's hooks would record it (CCR queues it for a change request). Each FAIL line says what
to fix.

## 5. Check the tools are there

Call `check_config` on the `iris` server of iris-dev (`mcp__plugin_iris-dev_iris__check_config`)
with the namespace: it names the instance, the tool profile and the source-control mode the server
runs with. If the tool is missing, the plugin is not enabled in this session: check `/plugin`,
then restart.

## 6. Run each pack's init

- **legacy**: run the `iris-legacy:init` skill. It converts routines without headers, records the
  error trap and its log, writes its own CLAUDE.md block and records a baseline of the static
  findings.
- **interop**: run its init skill if it has one (`iris-interop-skills:init`, from 2.0). Up to 1.x
  there is none: its hooks know two modes, and read `ccr` from `.claude/iis-scm` and
  `IRIS_INTEROP_SCM` under CCR (step 3 wrote them); in every other mode they keep their
  file-first write gates. In server or none mode, tell the user that those gates ask for the file
  before an `iris_doc` put, which the local copy satisfies.

## 7. Hand over

Run `git status` and `git diff --stat`, and tell the user:

- what was written, and that nothing is committed;
- the `CLAUDE.md` block between the `iris-dev:begin` and `end` markers is regenerated by a later
  bootstrap; project notes go outside it, and the top of a new `CLAUDE.md` waits for a paragraph
  on what the application does;
- teammates: the committed `.claude/settings.json` names the marketplace and turns the plugins on,
  but does not download them. Each developer installs them once per clone (`/plugin`, marketplace
  `intersystems-ib`, plugin `iris-dev` and the packs; iris-dev comes with a pack as its
  dependency). On an existing instance each of them adds their own credentials (step 4);
- with IRIS as the truth (`server`, `none`): each session refreshes the local copy from IRIS, an
  edit starts from IRIS's version, and a save that would overwrite someone else's is refused, with
  the edit set aside in `.claude/iris-dev-conflicts/yours/`. In server mode each developer
  connects as their own IRIS user, which check-outs are attributed to.

## Adding another IRIS instance

Use this when the project's code spans several IRIS instances, for example an interoperability
instance and the legacy application it integrates with, each with its own folder. The project
must be bootstrapped already, against an existing instance: a Docker project is refused, because
instances are reached over HTTP only.

1. Ask the user for the new instance: a short name (letters, digits, `-`, `_`), host, web port,
   namespace, where its source control lives (step 3's question, for this instance alone), and
   the folder its code lives in. That folder must be apart from every other instance's folder.
2. If the new instance needs a skill pack the project does not use yet (an interop instance
   beside a legacy one), run step 3's `write` again first, with every pack and the other answers
   unchanged: it updates the packs, `CLAUDE.md` and `.claude/settings.json`, and keeps the rest.
   The packs belong to the project, not to one instance.
3. The first time, also ask for a name for the instance the project already uses
   (`--first-name`). That connection becomes the first instance, keeping its folders, mode and
   sync store.
4. Run it:

   ```bash
   "$S" add-instance --name his --host his-dev.example --web-port 57772 --namespace HISDEV \
     --source-control client --source-dir his --first-name lab
   ```

   The same refusals as `write` apply: a production-looking namespace or host needs the user's
   confirmation (`--not-production`); `--provider`, `--sync-match` and `--sync-exclude` work as
   for `write`.
5. The connection file now has `mode = "operate"` and one `[instance.<name>]` block per instance.
   `.claude/iris-dev.json` maps each instance to its folders and mode, and `CLAUDE.md` gets a
   section listing the instances. Each developer adds `IRIS_USERNAME_<NAME>` and
   `IRIS_PASSWORD_<NAME>` to `.claude/settings.local.json` when the shared credentials are not
   right for that instance (the script prints the variable names), then restarts Claude Code. The
   server reads the instances at startup.
6. The installed iris-interop-dev must be 0.34.0 or later: an older one would read the file as
   one connection and fall back to another instance, so the hooks and the server refuse it. Run
   `/iris-dev:setup` if `prove` says so.
7. Run `"$S" prove`: it checks each instance in turn. When IRIS holds the new instance's code,
   run `"$S" sync` to take its local copy.

From then on, every IRIS tool call names its instance (`server: "<name>"`), and `check_config`
without `server` lists them all. An edit is sent to the instance whose folder holds the file, with
that instance's source-control mode.
