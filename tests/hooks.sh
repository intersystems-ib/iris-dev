#!/usr/bin/env bash
# Hook tests: iris-dev's edit hooks (check before an edit, upload and compile after it, the
# session-start sync) and its MCP server entry point, on a copy of the OMS demo code
# (tests/fixtures/oms).
#
#   tests/hooks.sh
#
# The tools are downloaded once into .test-data/ (gitignored) and kept; this test only checks
# that they are there and never downloads or installs anything:
#   CLAUDE_PLUGIN_DATA="$PWD/.test-data" plugins/iris-dev/scripts/setup.sh     # once
# The live compile case runs only when asked: IRIS_DEV_TEST_LIVE=host:webport/NAMESPACE, with
# IRIS_USERNAME and IRIS_PASSWORD; it uploads a scratch routine and deletes it.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
P="$KIT/plugins/iris-dev"
export CLAUDE_PLUGIN_DATA="${IRIS_DEV_TEST_DATA:-$KIT/.test-data}"
if ! "$P/scripts/setup.sh" --check >/dev/null 2>&1; then
  echo "FAIL tools missing in $CLAUDE_PLUGIN_DATA. Install them once with:"
  echo "  CLAUDE_PLUGIN_DATA=\"$CLAUDE_PLUGIN_DATA\" $P/scripts/setup.sh"
  exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/iris-dev-hooks.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
PROJ="$WORK/proj"
cp -R "$KIT/tests/fixtures/oms" "$PROJ"
# core.autocrlf false: the fixture keeps LF on Windows too, where the runner's git would check
# files out with CRLF after a reset.
(cd "$PROJ" && git init -q && git config core.autocrlf false && git add -A \
   && git -c user.name=test -c user.email=test@example.com commit -qm fixture)
PROJ="$(cd "$PROJ" && pwd -P)"
export CLAUDE_PROJECT_DIR="$PROJ"

fails=0 checks=0
payload() { jq -nc --arg f "$1" '{tool_name: "Edit", tool_input: {file_path: $f}}'; }
run() {  # run SCRIPT FILE [ARG]: sets RC, OUT, ERR
  payload "$2" | "$P/scripts/$1" ${3:+"$3"} >"$WORK/out" 2>"$WORK/err"
  RC=$?; OUT=$(cat "$WORK/out"); ERR=$(cat "$WORK/err")
}
post() { run post-edit.sh "$PROJ/$1"; }
reset() { (cd "$PROJ" && git checkout -q -- . && git clean -qfd); }
expect() {  # expect NAME RC [REGEX...]: every REGEX must match stdout+stderr
  local name=$1 want=$2 ok=1; shift 2
  checks=$((checks + 1))
  [[ "$RC" == "$want" ]] || ok=0
  for re in "$@"; do grep -qE -- "$re" <<<"$OUT"$'\n'"$ERR" || ok=0; done
  if ((ok)); then echo "PASS $name"; else
    echo "FAIL $name (exit $RC, wanted $want)"; printf '%s\n%s\n' "$OUT" "$ERR" | sed 's/^/    /' | head -15
    fails=$((fails + 1))
  fi
}
lacks() {  # lacks NAME REGEX: no line of OUT matches REGEX
  checks=$((checks + 1))
  if grep -qE -- "$2" <<<"$OUT"; then echo "FAIL $1"; fails=$((fails + 1)); else echo "PASS $1"; fi
}
conf() {  # conf JQ_FILTER: change the fixture's runtime config
  jq "$1" "$PROJ/.claude/iris-dev.json" >"$WORK/conf" && cp "$WORK/conf" "$PROJ/.claude/iris-dev.json"
}

echo "== compile hook (routing)"
post README.md;                          expect "non-ObjectScript file is ignored" 0
post ui/index.html;                      expect "publish dir runs its command" 0 'ui published'
touch "$PROJ/ui/FAIL"
post ui/index.html;                      expect "failed publish is reported" 2 'NOT published'
reset
mkdir -p "$PROJ/tools"; printf 'ROUTINE ZZOUT\nZZOUT Q\n' >"$PROJ/tools/ZZOUT.mac"
post tools/ZZOUT.mac;                    expect "outside the source dirs: not uploaded" 0 'NOT uploaded'
reset
CLAUDE_PLUGIN_DATA="$WORK/empty" post src/rtn/OMORDL.mac; expect "tools missing: says not compile-checked" 2 'NOT compile-checked.*/iris-dev:setup'
mv "$PROJ/.iris-agentic-dev.toml" "$WORK/toml"
post src/rtn/OMORDL.mac;                 expect "no connection file: says not compile-checked" 2 'NOT compile-checked.*iris-agentic-dev\.toml'
mv "$WORK/toml" "$PROJ/.iris-agentic-dev.toml"
post src/rtn/OMORDL.mac;                 expect "IRIS unreachable: reported to the agent" 2
mv "$PROJ/.claude/iris-dev.json" "$WORK/conf.json"
post src/rtn/OMORDL.mac;                 expect "no runtime config: hooks stay out of the way" 0
mv "$WORK/conf.json" "$PROJ/.claude/iris-dev.json"
cp "$KIT/tests/fixtures/oms/.claude/iris-dev.json" "$WORK/legacy0.json"
mv "$PROJ/.claude/iris-dev.json" "$PROJ/.claude/iris-legacy.json"
post src/rtn/OMORDL.mac;                 expect "an iris-legacy 0.x config alone: hooks stay out of the way" 0
mv "$PROJ/.claude/iris-legacy.json" "$PROJ/.claude/iris-dev.json"
conf '.uploadOnSave = false | .packs = ["interop"]'
post src/rtn/OMORDL.mac;                 expect "interop only, no upload-on-save: silent, nothing uploaded" 0
[[ -z "$OUT$ERR" ]] && { checks=$((checks + 1)); echo "PASS interop only: not a word"; } || { checks=$((checks + 1)); echo "FAIL interop only: not a word"; fails=$((fails + 1)); }
post ui/index.html;                      expect "interop only: publish dirs still run" 0 'ui published'
reset

echo "== Windows paths"
# Claude Code on Windows puts C:/... paths in the environment and C:\... paths in the hook input.
if [[ -n "$(source "$P/scripts/common.sh" && echo "$WINDOWS")" ]]; then
  win() { CLAUDE_PROJECT_DIR="$(cygpath -m "$PROJ")" CLAUDE_PLUGIN_DATA="$(cygpath -m "$CLAUDE_PLUGIN_DATA")" \
            run "$1" "$(cygpath -w "$PROJ/$2")" ${3:+"$3"}; }
  mkdir -p "$PROJ/tools"; printf 'ROUTINE ZZOUT\nZZOUT Q\n' >"$PROJ/tools/ZZOUT.mac"
  win post-edit.sh tools/ZZOUT.mac;      expect "compile hook: outside the source dirs" 0 'NOT uploaded'; reset
  mv "$PROJ/.iris-agentic-dev.toml" "$WORK/toml"
  win post-edit.sh src/rtn/OMORDL.mac;   expect "compile hook: a source file" 2 'NOT compile-checked.*iris-agentic-dev\.toml'
  mv "$WORK/toml" "$PROJ/.iris-agentic-dev.toml"
else
  echo "SKIP Windows paths: not Git Bash"
fi

echo "== compile hook (live IRIS, only when asked)"
if [[ -n "${IRIS_DEV_TEST_LIVE:-}" ]]; then
  LH=${IRIS_DEV_TEST_LIVE%%:*}; rest=${IRIS_DEV_TEST_LIVE#*:}; LP=${rest%%/*}; LNS=${rest#*/}
  printf 'host = "%s"\nweb_port = %s\nnamespace = "%s"\n' "$LH" "$LP" "$LNS" >"$PROJ/.iris-agentic-dev.toml"
  printf 'ROUTINE ZZIRISDEVPROBE\nZZIRISDEVPROBE ; iris-dev hook test, deleted by the test\n Q 1\n' >"$PROJ/src/rtn/ZZIRISDEVPROBE.mac"
  post src/rtn/ZZIRISDEVPROBE.mac;       expect "clean compile" 0
  printf 'ROUTINE ZZIRISDEVPROBE\nZZIRISDEVPROBE ; iris-dev hook test, deleted by the test\n Q 1+\n' >"$PROJ/src/rtn/ZZIRISDEVPROBE.mac"
  post src/rtn/ZZIRISDEVPROBE.mac;       expect "compile error reaches the agent" 2 'ZZIRISDEVPROBE'
  curl -s -o /dev/null -X DELETE -K - "http://$LH:$LP/api/atelier/v1/$LNS/doc/ZZIRISDEVPROBE.mac?IRISLogout=end" \
    <<<"user = \"${IRIS_USERNAME:-}:${IRIS_PASSWORD:-}\""
  reset
else
  echo "SKIP live compile (set IRIS_DEV_TEST_LIVE=host:webport/NAMESPACE and IRIS_USERNAME, IRIS_PASSWORD)"
fi

echo "== MCP server entry point"
# mcp PROJECT_DIR: the server as .mcp.json starts it, with the placeholders Claude Code substitutes
mcp() {
  local cmd=() a
  while IFS= read -r a; do
    a=${a//'${CLAUDE_PLUGIN_DATA}'/$CLAUDE_PLUGIN_DATA}; a=${a//'${CLAUDE_PLUGIN_ROOT}'/$P}
    cmd+=("${a//'${CLAUDE_PROJECT_DIR}'/$1}")
  done < <(jq -r '.mcpServers.iris | .command, .args[]' "$P/.mcp.json" | tr -d '\r')
  "${cmd[@]}"
}
RC=0; OUT=$(jq -r .mcpServers.iris.command "$P/.mcp.json" | tr -d '\r'); ERR=""
expect ".mcp.json starts the server with iris-dev's own uv" 0 '^\$\{CLAUDE_PLUGIN_DATA\}/bin/uv$'
mcp_tools() {  # the tool names the server lists for the fixture project
  (printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"iris-dev-test","version":"0"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'; sleep 3) \
    | mcp "$PROJ" 2>"$WORK/mcp.err" | jq -r 'select(.id == 2) | .result.tools[].name' 2>/dev/null
}
mcp_say() {  # mcp_say DIR: initialize, then the server's version and its instructions, one per line
  (printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"iris-dev-test","version":"0"}}}'; sleep 2) \
    | mcp "$1" 2>"$WORK/mcp.err" | jq -r 'select(.id == 1) | "VERSION=\(.result.serverInfo.version)", .result.instructions' 2>/dev/null | tr -d '\r'
}
started() { sed -n 's/.*stopped at start (\(.*\))\. Its tools appear.*/\1/p'; }  # what a server that stopped said
# IRIS_TOOLSET as a user-scope server would have it: iris-dev's server must not take it.
RC=0; OUT=$(IRIS_TOOLSET=interop mcp_tools); ERR=""
expect "legacy pack: the routines profile, language and global tools" 0 '^iris_execute$' '^iris_doc$' '^iris_test$' '^iris_global$'
lacks "no interoperability tools, though IRIS_TOOLSET=interop is inherited" '^iris_production'
conf '.packs = ["interop"]'
RC=0; OUT=$(mcp_tools); ERR=""
expect "interop pack: the production tools" 0 '^iris_production$' '^iris_doc$'
lacks "interop pack: no global tools" '^iris_global$'
conf '.packs = ["legacy", "interop"]'
RC=0; OUT=$(mcp_tools); ERR=""
expect "both packs: production and global tools" 0 '^iris_production$' '^iris_global$'
conf '.toolset = "routnes"'
# Never a failed start: Claude Code skips a server that failed for 15 minutes, in new sessions too.
RC=0; OUT=$(mcp_say "$PROJ"); RC=$?
expect "an explicit toolset the binary lacks: a waiting server, naming the profiles" 0 '^VERSION=waiting$' 'routnes' 'Valid profiles: .*routines'
reset
RC=0; OUT=$(mcp_say "$WORK/nowhere"); RC=$?
expect "no connection file: a waiting server, naming the bootstrap" 0 '^VERSION=waiting$' 'no \.iris-agentic-dev\.toml' '/iris-dev:bootstrap'

echo "== MCP server entry point: what it passes the server (a stand-in that prints its environment)"
case "${OSTYPE:-}" in
  msys* | cygwin*) echo "SKIP environment: the stand-in is a script, not an .exe" ;;
  *)
  ENVD="$WORK/envdata"; mkdir -p "$ENVD/bin"
  cp "$CLAUDE_PLUGIN_DATA/bin/uv" "$ENVD/bin/uv"
  # It prints its environment on stderr and stops, which the waiting server reports.
  printf '#!/usr/bin/env bash\necho "TOOLSET=$IRIS_TOOLSET SCM=$IRIS_INTEROP_SCM CWD=$PWD ARGS=$*" >&2; exit 1\n' >"$ENVD/bin/iris-interop-dev"
  chmod +x "$ENVD/bin/iris-interop-dev"
  menv() { RC=0; OUT=$(IRIS_TOOLSET=interop IRIS_INTEROP_SCM=ccr CLAUDE_PLUGIN_DATA="$ENVD" mcp_say "$PROJ" | started); RC=$?; ERR=""; }
  menv;                                        expect "defaults: routines, client, in the project, mode mcp; inherited values ignored" 0 "^TOOLSET=routines SCM=client CWD=$PROJ ARGS=mcp$"
  conf '.packs = ["interop"] | .sourceControl = "server"'
  menv;                                        expect "interop pack, server mode" 0 '^TOOLSET=interop SCM=server '
  conf '.packs = ["interop", "legacy"] | .sourceControl = "none"'
  menv;                                        expect "both packs, none mode" 0 '^TOOLSET=interop,routines SCM=none '
  conf '.sourceControl = "ccr"'
  menv;                                        expect "the old ccr is passed as server" 0 ' SCM=server '
  conf '.sourceControl = "svn"'
  menv;                                        expect "an unknown mode is passed as client" 0 ' SCM=client '
  conf '.toolset = "baseline"'
  menv;                                        expect "an explicit toolset wins over the packs" 0 '^TOOLSET=baseline '
  echo '{ not json' >"$PROJ/.claude/iris-dev.json"
  menv;                                        expect "an unreadable runtime config: the defaults" 0 '^TOOLSET=routines SCM=client '
  reset ;;
esac

echo "== source-control modes (a stand-in iris-interop-dev that logs its arguments)"
case "${OSTYPE:-}" in
  msys* | cygwin*) echo "SKIP source-control modes: the stand-in is a script, not an .exe" ;;
  *)
  STUB="$WORK/stubdata"; mkdir -p "$STUB/bin"
  cat >"$STUB/bin/iris-interop-dev" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_LOG"
cat >/dev/null
[[ "$1" == sync ]] && printf '%s\n' '{"listed":3,"written":["A.mac"],"updated":[],"set_aside":["B.mac"],"deleted_in_iris":[],"without_source":[],"unchanged":1,"check_only":false}'
exit 0
EOF2
  chmod +x "$STUB/bin/iris-interop-dev"
  export STUB_LOG="$WORK/stub.log"
  mode() {  # mode SOURCECONTROL ENVIRONMENT [UPLOAD]: set them in the runtime config
    jq --arg m "$1" --arg e "$2" --argjson u "${3:-true}" '.sourceControl = $m | .environment = $e | .uploadOnSave = $u | .sync = {match: ["OM*"]}' \
      "$PROJ/.claude/iris-dev.json" >"$WORK/conf" && cp "$WORK/conf" "$PROJ/.claude/iris-dev.json"
  }
  stub() {  # stub SCRIPT [FILE [ARG]]: run a script against the stand-in; sets RC, OUT, ERR, LOG
    : >"$STUB_LOG"
    payload "${2:-$PROJ/src/rtn/OMORDL.mac}" | CLAUDE_PLUGIN_DATA="$STUB" "$P/scripts/$1" ${3:+"$3"} >"$WORK/out" 2>"$WORK/err"
    RC=$?; OUT=$(cat "$WORK/out"); ERR=$(cat "$WORK/err"); LOG=$(cat "$STUB_LOG")
  }
  logged() {  # logged NAME WANT: the stand-in's argument log is exactly WANT
    checks=$((checks + 1))
    if [[ "$LOG" == "$2" ]]; then echo "PASS $1"; else echo "FAIL $1"; printf '    got: %s\n    want: %s\n' "$LOG" "$2"; fails=$((fails + 1)); fi
  }
  mode client docker
  stub post-edit.sh; logged "client, Docker: the upload overwrites, as before" "hook post-edit"
  stub pre-edit.sh; logged "client: no pre-edit check" ""
  stub sync.sh "" --hook; logged "client: no sync at session start" ""
  mode client existing
  stub post-edit.sh; logged "client, shared instance: the upload is checked" "hook post-edit --sync-store .claude/iris-dev-sync.json --truth files"
  for m in none server ccr; do
    mode "$m" existing
    stub post-edit.sh; logged "$m: the save is checked, IRIS is the truth" "hook post-edit --sync-store .claude/iris-dev-sync.json --truth iris"
    stub pre-edit.sh; logged "$m: the edit starts from IRIS's version" "hook pre-edit --sync-store .claude/iris-dev-sync.json"
  done
  mode server existing false
  stub post-edit.sh; logged "server, interop only: no upload after an edit" ""
  stub pre-edit.sh; logged "server, interop only: the edit still starts from IRIS's version" "hook pre-edit --sync-store .claude/iris-dev-sync.json"
  stub sync.sh "" --hook; logged "server, interop only: the session-start sync still runs" "sync --sync-store .claude/iris-dev-sync.json --dir src --match OM*"
  mode none existing
  stub pre-edit.sh "$PROJ/README.md"; logged "pre-edit: not ObjectScript, not checked" ""
  stub pre-edit.sh "$WORK/elsewhere/X.mac"; logged "pre-edit: outside the source dirs, not checked" ""
  mkdir -p "$PROJ/src/rtn" && stub pre-edit.sh "$PROJ/src/rtn/ZZNEW.mac"; logged "pre-edit: a file being created is checked (its folder is in the project)" "hook pre-edit --sync-store .claude/iris-dev-sync.json"
  stub sync.sh "" --hook; logged "session start: the sync, with the runtime config's scope" "sync --sync-store .claude/iris-dev-sync.json --dir src --match OM*"
  expect "session start: one line on what moved" 0 "^iris-dev: local copy in src/ synced from IRIS" "1 new from IRIS \(A\.mac\)" "1 differed from IRIS \(B\.mac\).*iris-dev-conflicts/yours/"
  stub sync.sh "" --check; logged "sync.sh --check" "sync --sync-store .claude/iris-dev-sync.json --dir src --match OM* --check"
  conf '.sourceDirs = []'
  stub pre-edit.sh; logged "no source dirs (the inside layout): nothing checked" ""
  stub sync.sh "" --hook; logged "no source dirs: no sync" ""
  reset ;;
esac

echo "== several IRIS instances (a stand-in that logs IRIS_SERVER and its arguments)"
case "${OSTYPE:-}" in
  msys* | cygwin*) echo "SKIP several instances: the stand-in is a script, not an .exe" ;;
  *)
  INS="$WORK/instdata"; mkdir -p "$INS/bin"
  cp "$CLAUDE_PLUGIN_DATA/bin/uv" "$INS/bin/uv"
  cat >"$INS/bin/iris-interop-dev" <<'EOF2'
#!/usr/bin/env bash
[[ "$1" == --version ]] && { echo "iris-interop-dev ${STUB_VERSION:-0.34.0}"; exit 0; }
printf '%s\n' "${IRIS_SERVER:-}|$*" >>"$STUB_LOG"
[[ "$1" == mcp ]] && { echo "SERVER=${IRIS_SERVER-unset} ARGS=$*" >&2; exit 1; }
cat >/dev/null
[[ "$1" == sync ]] && printf '%s\n' '{"listed":1,"written":["A.mac"],"updated":[],"set_aside":[],"deleted_in_iris":[],"without_source":[],"unchanged":0,"check_only":false}'
exit 0
EOF2
  chmod +x "$INS/bin/iris-interop-dev"
  export STUB_LOG="$WORK/inst.log"
  istub() {  # istub SCRIPT FILE [ARG]: like stub, against this stand-in
    : >"$STUB_LOG"
    payload "$2" | CLAUDE_PLUGIN_DATA="$INS" "$P/scripts/$1" ${3:+"$3"} >"$WORK/out" 2>"$WORK/err"
    RC=$?; OUT=$(cat "$WORK/out"); ERR=$(cat "$WORK/err"); LOG=$(cat "$STUB_LOG")
  }
  mkdir -p "$PROJ/his" "$PROJ/stray"; printf 'ROUTINE HISX\nHISX Q\n' >"$PROJ/his/HISX.mac"; printf 'ROUTINE ZST\nZST Q\n' >"$PROJ/stray/ZST.mac"
  conf '.environment = "existing" | .uploadOnSave = true | .sourceDirs = ["src", "his", "stray"]
        | .instances = {lab: {sourceDirs: ["src"], sourceControl: "server", sync: {match: ["OM*"]}},
                        his: {sourceDirs: ["his"], sourceControl: "client"}}'
  printf 'mode = "operate"\n[instance.lab]\nhost = "h1"\n[instance.his]\nhost = "h2"\n' >"$PROJ/.iris-agentic-dev.toml"
  istub post-edit.sh "$PROJ/src/rtn/OMORDL.mac"; logged "a file in lab's dirs is saved to lab, with lab's store and mode" "lab|hook post-edit --sync-store .claude/iris-dev-sync.lab.json --truth iris"
  istub post-edit.sh "$PROJ/his/HISX.mac"; logged "a file in his's dirs is saved to his, with its own mode (client)" "his|hook post-edit --sync-store .claude/iris-dev-sync.his.json --truth files"
  istub pre-edit.sh "$PROJ/src/rtn/OMORDL.mac"; logged "pre-edit: lab (IRIS is the truth) is checked" "lab|hook pre-edit --sync-store .claude/iris-dev-sync.lab.json"
  istub pre-edit.sh "$PROJ/his/HISX.mac"; logged "pre-edit: his (client) is not" ""
  istub post-edit.sh "$PROJ/stray/ZST.mac"; logged "a source dir no instance holds: nothing sent" ""
  expect "a source dir no instance holds: says so" 0 'in none of the IRIS instances'
  IRIS_SERVER=lab istub post-edit.sh "$PROJ/his/HISX.mac"; logged "an IRIS_SERVER in the environment does not choose: the folder does" "his|hook post-edit --sync-store .claude/iris-dev-sync.his.json --truth files"
  istub sync.sh "$PROJ/src/rtn/OMORDL.mac" --hook; logged "session start: only the instance IRIS holds is synced, into its dir, with its scope" "lab|sync --sync-store .claude/iris-dev-sync.lab.json --dir src --match OM*"
  expect "session start: the line names the instance" 0 '^iris-dev: instance lab: local copy in src/ synced from IRIS: 1 new'
  istub sync.sh "$PROJ/src/rtn/OMORDL.mac" --check
  expect "sync --check: one JSON line per instance, with its name" 0 '^\{"instance":"lab","listed":1'
  STUB_VERSION=0.33.0 istub post-edit.sh "$PROJ/src/rtn/OMORDL.mac"; logged "a binary older than 0.34.0: nothing sent" ""
  expect "a binary older than 0.34.0: the save is refused, naming setup" 2 'NOT compile-checked.*several IRIS instances.*0\.33\.0.*/iris-dev:setup'
  STUB_VERSION=0.33.0 istub pre-edit.sh "$PROJ/src/rtn/OMORDL.mac"; expect "a binary older than 0.34.0: pre-edit refuses too" 2 'cannot tell them apart'
  STUB_VERSION=0.33.0 istub sync.sh "$PROJ/src/rtn/OMORDL.mac"; logged "a binary older than 0.34.0: no sync" ""
  STUB_VERSION=0.100.0 istub post-edit.sh "$PROJ/src/rtn/OMORDL.mac"; logged "versions compare as numbers (0.100.0 is newer than 0.34.0)" "lab|hook post-edit --sync-store .claude/iris-dev-sync.lab.json --truth iris"
  ienv() { RC=0; OUT=$(IRIS_SERVER=his CLAUDE_PLUGIN_DATA="$INS" mcp_say "$PROJ"); RC=$?; ERR=""; }
  ienv; OUT=$(started <<<"$OUT"); expect "the MCP server starts with every instance, IRIS_SERVER removed" 0 '^SERVER=unset ARGS=mcp$'
  STUB_VERSION=0.33.0 ienv; expect "the MCP server is not started on a binary older than 0.34.0: waiting, naming setup" 0 '^VERSION=waiting$' 'several IRIS instances.*0\.33\.0.*0\.34\.0.*/iris-dev:setup'
  conf 'del(.instances) | .sourceDirs = ["src", "his"]'
  printf 'host = "h1"\nweb_port = 1\nnamespace = "N"\n' >"$PROJ/.iris-agentic-dev.toml"
  IRIS_SERVER=lab istub post-edit.sh "$PROJ/his/HISX.mac"; logged "one connection: a stray IRIS_SERVER is not passed on" "|hook post-edit --sync-store .claude/iris-dev-sync.json --truth files"
  STUB_VERSION=0.33.0 istub post-edit.sh "$PROJ/his/HISX.mac"; logged "one connection: an older binary is fine" "|hook post-edit --sync-store .claude/iris-dev-sync.json --truth files"
  reset ;;
esac

echo "TESTS: $checks checks, $fails failed"
exit $((fails > 0))
