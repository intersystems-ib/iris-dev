<!-- iris-dev:begin. Written by /iris-dev:bootstrap, which replaces this block when it runs again; put project notes outside it. -->
## IRIS for this project

<!--docker-->
A development IRIS in Docker, namespace `__NS__`: `scripts/up.sh` starts it and its Web Gateway
and loads the source directories; `scripts/check.sh` checks it; `scripts/load.sh` reloads
everything; `scripts/iris.sh` opens a terminal (for a person: it is interactive). Credentials
`_SYSTEM`/`SYS` are dev only.
<!--/docker-->
<!--existing-->
A shared development instance at `__HOST__` (web port `__WEB_PORT__`), namespace `__NS__`. The
username and password come from `IRIS_USERNAME` and `IRIS_PASSWORD` in each developer's
`.claude/settings.local.json` (gitignored), never from a committed file. Other people use this
namespace too: do not reload or reset it wholesale, and keep probes short-lived.
<!--/existing-->

The IRIS tools come from the `iris` MCP server of the iris-dev plugin, connected to that instance
by `.iris-agentic-dev.toml`. Pass `namespace: "__NS__"` on every call.

## Where the code lives: source control `__SCM__`

<!--client-->
The ObjectScript in __SRC_DIRS__ is the source of truth; git on the developer's machine versions
it.
<!--/client-->
<!--upload-->
<!--client-->
- Edit the files with the normal file tools. After each edit of a `.mac`/`.int`/`.inc`/`.cls`
  file in those directories, a hook uploads and compiles it in `__NS__` and tells you the
  result. A compile error comes back as a hook error: fix it before moving on. Files elsewhere
  are never sent to IRIS.
- Do not write documents straight into IRIS (`iris_doc` put, `iris_compile`) except for
  throwaway probes, and delete those afterwards. Anything that exists only in IRIS is lost.
<!--/client-->
<!--/upload-->
<!--noupload-->
<!--client-->
- Write or change the file first, then save it to IRIS with `iris_doc` (mode put) and compile it.
  A document that exists only in IRIS is lost.
<!--/client-->
<!--/noupload-->
<!--sharedclient-->
- Others work in `__NS__` too, so a save never overwrites a version someone changed in IRIS since
  this copy last saved it: it is refused, your edit stays in the file and IRIS's version goes to
  `.claude/iris-dev-conflicts/`. Compare the two with the user before deciding which wins; never
  copy IRIS's version over the file without asking.
<!--/sharedclient-->
<!--iristruth-->
**The IRIS namespace `__NS__` is the source of truth.**
<!--/iristruth-->
<!--inside-->
This folder is the IRIS-side working copy that the namespace's source-control hooks export to.
Its code files are IRIS's output, not an input: editing them changes no IRIS document, and the
next export or load overwrites one side or the other. The project settings deny Edit and Write on
them.

- Read them freely: they are the fastest place to search the whole codebase.
- Change code only through the MCP: `iris_doc` (mode get) to read the current version, then
  (mode put) to save it, and `iris_compile`. A put is checked against the version this session
  read, so read before you change.
<!--/inside-->
<!--mirror-->
__SRC_DIRS__ hold a local copy of its code, kept in step with it:

- At session start the copy is refreshed from IRIS (documents changed there since the last
  session, and new ones).
- **Before** each edit of a `.mac`/`.int`/`.inc`/`.cls` file in those directories, a hook checks
  the copy against IRIS. If IRIS holds a newer version, the hook refreshes the file and blocks the
  edit once: read the file again and redo the edit on the new text.
<!--/mirror-->
<!--upload-->
<!--mirror-->
- **After** each edit, a hook saves it to IRIS, checked against the version the copy came from,
  compiles it, and tells you the result. If someone saved the document in IRIS in the meantime,
  nothing is saved: the file gets IRIS's version and your edit goes to
  `.claude/iris-dev-conflicts/yours/`. Read the file again and re-apply your change. When IRIS
  stores a different text than you wrote (a source-control hook changed it), the file gets IRIS's
  version: read it before editing again.
- A compile error comes back as a hook error: fix it before moving on. Deleting a file does not
  delete the document in IRIS: ask the user first, then use `iris_doc` (mode delete).
- Change code by editing the copy, not with `iris_doc` put: a document written straight into
  IRIS leaves the copy stale until the next session.
<!--/mirror-->
<!--/upload-->
<!--noupload-->
<!--mirror-->
- Change code through the MCP: `iris_doc` (mode get) to read the current version, then (mode put)
  to save it, and `iris_compile`. A put is checked against the version this session read. Bring
  the local copy along by writing the same text to the file.
<!--/mirror-->
<!--/noupload-->
<!--none-->
- There is no source control in IRIS. The local copy is versioned with git as the history of the
  code: propose a commit when the session start brings changes from IRIS (keep them apart from
  your own), and let the developer commit your changes after reviewing them. Never commit on your
  own.
<!--/none-->
<!--server-->
- Source control lives in IRIS: its hooks run on every save. If a save is refused (for example,
  the document is not checked out), check it out with `iris_source_control` (`action=checkout`,
  then answer its dialog), then save again. Check out only what the task changes, and undo the
  check-outs you did not use (`action=execute`, `action_id=%UndoCheckout`). Commits are made by
  people, with the provider's own tools (`__PROVIDER__`).
<!--/server-->
<!--ccr-->
- The provider is **CCR**: each saved item joins the uncommitted queue of a change request.
  - Work only in a **BASE** namespace, connected as the developer's own IRIS user. Ask the user
    for the CCR ID before the first change.
  - **Never** check in, submit, upload or bundle, and never change a CCR's state (PREP/BASE
    complete, peer review, any transition): those are for named people, in the CCR UI.
  - Check out only what the CCR needs; after each yes to a check-out dialog, check the effect
    with `action=status`. Undo the check-outs you did not change.
  - A new document is not under source control until added: after its first save, run
    `iris_source_control` `action=execute` `action_id=%AddToSourceControl`.
  - With the iris-interop-skills plugin installed, its `ccr-workflow` skill has the full procedure.
<!--/ccr-->
- New code: a routine starts with a `ROUTINE <NAME>` header line; a class needs its `Class`
  line. IRIS names the document from that header, not from the file name.

### Running things

| Need | How |
|---|---|
| Run ObjectScript in `__NS__` | `iris_execute`. Output comes back only through `WRITE` |
| Find code in IRIS | `iris_search` needs a document scope, e.g. `documents: ["*.mac"]`; or grep the source directories |
| What IRIS compiled | `iris_doc` with `NAME.int` |
<!--docker-->
| Tests | `scripts/test.sh [class or package]` (default `__TEST_PACKAGE__`): PASS/FAIL per method, failed assertions with their location, non-zero exit on failure. `iris_test` also works |
<!--/docker-->
<!--existing-->
| Tests | `iris_test` with the class or package (the project's tests are in `__TEST_PACKAGE__`) |
<!--/existing-->
<!-- iris-dev:end -->
