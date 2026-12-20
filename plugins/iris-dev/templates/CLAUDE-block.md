<!-- iris-legacy:begin. Written by /iris-legacy:bootstrap, which replaces this block when it runs again; put project notes outside it. -->
## Working on the ObjectScript here

<!--client-->
The ObjectScript in __SRC_DIRS__ is the source of truth. It runs in IRIS namespace `__NS__`
__WHERE__.

- Edit the files with the normal file tools. After each edit of a `.mac`/`.int`/`.inc`/`.cls`
  file in those directories, a hook uploads and compiles it in `__NS__` and tells you the
  result. A compile error comes back as a hook error: fix it before moving on. Files elsewhere
  are never sent to IRIS.
<!--/client-->
<!--sharedclient-->
- Others work in `__NS__` too, so an upload never overwrites a version someone changed in IRIS
  since this copy last uploaded it: the hook refuses the save, keeps your edit in the file and
  puts IRIS's version in `.claude/iris-legacy-conflicts/`. Compare the two with the user before
  deciding which wins; never copy IRIS's version over the file without asking.
<!--/sharedclient-->
<!--iristruth-->
**The IRIS namespace `__NS__` __WHERE__ is the source of truth.** __SRC_DIRS__ hold a local copy of
its code, kept in step with it by the kit's hooks:

- At session start the copy is refreshed from IRIS (documents changed there since the last
  session, and new ones).
- Edit the files with the normal file tools. **Before** each edit of a `.mac`/`.int`/`.inc`/`.cls`
  file in those directories, a hook checks the copy against IRIS. If IRIS holds a newer version,
  the hook refreshes the file and blocks the edit once: read the file again and redo the edit on
  the new text.
- **After** each edit, a hook saves it to IRIS, checked against the version the copy came from,
  compiles it, and tells you the result. If someone saved the document in IRIS in the meantime,
  nothing is saved: the file gets IRIS's version and your edit goes to
  `.claude/iris-legacy-conflicts/yours/`. Read the file again and re-apply your change. The same
  happens before an edit when the copy had edits that never reached IRIS. When IRIS stores a
  different text than you wrote (a source-control hook changed it), the file gets IRIS's version:
  read it before editing again.
- A compile error comes back as a hook error: fix it before moving on. Files elsewhere are never
  sent to IRIS. Deleting a file does not delete the document in IRIS: ask the user first, then
  use `iris_doc` (mode delete).
<!--/iristruth-->
<!--none-->
- There is no source control in IRIS: the copy is committed to git as the history of the code.
  Commit what the user asks for; a change someone else made in IRIS shows up as a diff after the
  refresh.
<!--/none-->
<!--server-->
- Source control lives in IRIS: its hooks run on every save, and the copy stays out of git. If a
  save is refused (for example, the document is not checked out), check it out with
  `iris_source_control` (`action=checkout`, then answer its dialog), then save again. Check out
  only what the task changes, and undo the check-outs you did not use (`action=execute`,
  `action_id=%UndoCheckout`).
<!--/server-->
<!--ccr-->
- The namespace is under **CCR** change control: its hooks run on every save, and each saved item
  joins the uncommitted queue of a change request (CCR). The copy stays out of git.
  - Work only in a **BASE** namespace, connected as the developer's own IRIS user. Ask the user
    for the CCR ID before the first change.
  - **Never** check in, submit, upload or bundle, and never change a CCR's state (PREP/BASE
    complete, peer review, any transition): those are for named people, in the CCR UI.
  - Check out only what the CCR needs, with `iris_source_control` (`action=checkout`, then answer
    its dialog with yes for an item on the plan). After each yes, check the effect with
    `action=status`. Undo the check-outs you did not change (`action=execute`,
    `action_id=%UndoCheckout`).
  - A new document is not under source control until added: after its first save, run
    `iris_source_control` `action=execute` `action_id=%AddToSourceControl`.
  - With the iris-interop-skills plugin installed, its `ccr-workflow` skill has the full procedure.
<!--/ccr-->
- A second hook runs static checks after each edit: ascot errors anywhere in the source
  directories (for example callers of a label you renamed), and legacy smells your edit
  **added** to a routine (naked references, `LOCK` without timeout, `GOTO LABEL+n`, quitting
  inside an open transaction, `$ZU`). Fix the errors; avoid adding the smells.
<!--client-->
- Do not write documents straight into IRIS (`iris_doc` put, `iris_compile`) except for
  throwaway probes, and delete those afterwards. Anything that exists only in IRIS is lost.
<!--/client-->
<!--iristruth-->
- Change code by editing the copy, not with `iris_doc` put: the hooks keep the copy and IRIS in
  step, and a document written straight into IRIS leaves the copy stale until the next session.
<!--/iristruth-->
- New code: a routine starts with a `ROUTINE <NAME>` header line; a class needs its `Class`
  line. The hook names the document from that header, not from the file name.
- Match the style of the routine you are editing (abbreviated or full commands, dot syntax or
  braces). Change what the task needs; do not reformat or modernise the rest.
- **Before changing the behaviour of a legacy routine, pin its current behaviour with a
  characterization test** and check that it passes against the unchanged code
  (`iris-legacy:characterize` skill).
- For routine and global idioms (naked references, `$ORDER`/`$DATA`, `LOCK`, transactions,
  `LABEL+n`), use the `iris-legacy:legacy-routines-globals` skill.

### Running things

| Need | How |
|---|---|
| Run ObjectScript in `__NS__` | `iris_execute`. Output comes back only through `WRITE`. Older labels take their inputs from local variables: set them in the same call__U_NOTE__ |
| Find code in IRIS | `iris_search` needs a document scope, e.g. `documents: ["*.mac"]`; or grep the source directories |
| What IRIS compiled | `iris_doc` with `NAME.int` |
| Read globals | `iris_global` if the server has it (iris-interop-dev 0.27 and later; not in the `interop` profile, and read-only in `interop,routines`); otherwise `iris_execute` with `$ORDER`/`$DATA`/`$GET`, a few nodes at a time. Do not write or kill application globals unless the task requires it |
<!--docker-->
| Tests | `scripts/test.sh [class or package]` (default `__TEST_PACKAGE__`): PASS/FAIL per method, failed assertions with their location, non-zero exit on failure. `iris_test` also works |
<!--/docker-->
<!--existing-->
| Tests | `iris_test` with the class or package (the project's tests are in `__TEST_PACKAGE__`) |
<!--/existing-->
| Which labels read, set, kill or lock each global (static, from the code) | the `iris-legacy:map-globals` skill |
| Static checks of all the source directories | the `iris-legacy:lint` skill (ascot errors and legacy smells) |
| A tool misbehaves (false positive, wrong data, hook error that is not your code) | the `iris-legacy:report-upstream` skill: record it with a generic repro; never paste project code into an issue |

Tests are `%UnitTest.TestCase` subclasses; only methods named `Test*` run.

### Errors

<!--etn-->
- Code that traps errors with `__ERROR_TRAP__` logs them to the **application error log**,
  global `^ERRORS` in `__NS__`: `^ERRORS(day, n, "*STACK", level, ...)`, with the error text at
  `"*STACK", 0, "V", "$ZE"`. List recent errors with `iris_debug` `error_logs`, or with
  `iris_execute`:

  ```objectscript
  set d=$order(^ERRORS(""),-1) for  { quit:d=""  set n="" for  { set n=$order(^ERRORS(d,n),-1) quit:n=""  write $zdate(d,3)," #",n,"  ",$get(^ERRORS(d,n,"*STACK",0,"V","$ZE")),! } set d=$order(^ERRORS(d),-1) }
  ```

<!--/etn-->
- An error location `LABEL+n^RTN` counts lines in the compiled `RTN.int`, which drops blank
  lines. `iris_debug` `map_int` with the error text (e.g. `<UNDEFINED>LABEL+2^RTN *X`) returns the
  `.int` line and the `.mac` line it came from. By hand, count from `LABEL` in the `.int`
  (`iris_doc` `RTN.int`), not in the source file.

### IRIS for this project

<!--docker-->
A development IRIS in Docker: `scripts/up.sh` starts it and its Web Gateway and loads the
source directories; `scripts/check.sh` checks it; `scripts/load.sh` reloads everything;
`scripts/iris.sh` opens a terminal (for a person: it is interactive). Credentials
`_SYSTEM`/`SYS` are dev only.
<!--/docker-->
<!--existing-->
A shared development instance at `__HOST__` (web port `__WEB_PORT__`), namespace `__NS__`. The
username and password come from `IRIS_USERNAME` and `IRIS_PASSWORD` in each developer's
`.claude/settings.local.json` (gitignored), never from a committed file. Other people use this
namespace too: do not reload or reset it wholesale, and keep probes short-lived.
<!--/existing-->
<!-- iris-legacy:end -->
