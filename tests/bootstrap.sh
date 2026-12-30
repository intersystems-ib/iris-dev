#!/usr/bin/env bash
# Bootstrap tests: detect, write (both modes, every source-control mode and layout, both packs),
# refusals, idempotence and the migration of an iris-legacy 0.x project, on clean copies of the
# OMS fixture's src/, in throwaway git repos. `prove` runs against a live IRIS only when asked:
#   IRIS_DEV_TEST_LIVE=host:webport/NAMESPACE   (credentials from IRIS_USERNAME / IRIS_PASSWORD)
# Its probe routine is deleted again. Prints PASS/FAIL per check.
#
# Needs the tools kept in .test-data (see tests/hooks.sh); never downloads anything.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN="$KIT/plugins/iris-dev"
B="$PLUGIN/scripts/bootstrap.sh"
export CLAUDE_PLUGIN_DATA="${IRIS_DEV_TEST_DATA:-$KIT/.test-data}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/iris-dev-bootstrap.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# Claude Code's own config, where the bootstrap looks for other IRIS servers: a scratch one, so the
# results do not depend on what the machine running the tests has registered.
export CLAUDE_CONFIG_DIR="$WORK/claude-config"
mkdir -p "$CLAUDE_CONFIG_DIR" && echo '{}' >"$CLAUDE_CONFIG_DIR/.claude.json"
fails=0 skips=0 checks=0
check() { checks=$((checks + 1)); if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
skip() { echo "SKIP $1"; skips=$((skips + 1)); }

"$PLUGIN/scripts/setup.sh" --check >/dev/null 2>&1 || {
  echo "FAIL tools missing in $CLAUDE_PLUGIN_DATA. Install them once with:"
  echo "  CLAUDE_PLUGIN_DATA=\"$CLAUDE_PLUGIN_DATA\" $PLUGIN/scripts/setup.sh"; exit 1; }

# fresh NAME: a git repo with a clean copy of the fixture's src/, as CLAUDE_PROJECT_DIR
fresh() {
  P="$WORK/$1"; mkdir -p "$P" && cp -R "$KIT/tests/fixtures/oms/src" "$P/" && git -C "$P" init -q
  P="$(cd "$P" && pwd -P)"
  export CLAUDE_PROJECT_DIR="$P"
}
# empty NAME: a git repo with no code (the code lives only in IRIS)
empty() { P="$WORK/$1"; mkdir -p "$P" && git -C "$P" init -q; P="$(cd "$P" && pwd -P)"; export CLAUDE_PROJECT_DIR="$P"; }
left_tokens() { grep -rlE '__[A-Z_]+__' "$P" --exclude-dir=.git | xargs grep -lE '__(NAME|NS|WEB_PORT|SS_PORT|IRIS_TAG|HOST|TEST_PACKAGE|SRC_DIRS|SCM|PROVIDER)__' 2>/dev/null; }
no_tags() { ! grep -qE '^<!--/?[a-z]+-->$' "$P/CLAUDE.md"; }
S() { jq -e "$1" "$P/.claude/settings.json" >/dev/null; }
C() { jq -e "$1" "$P/.claude/iris-dev.json" >/dev/null; }
EX=(--mode existing --host iris-dev.example --web-port 80 --namespace APPDEV)

echo "== detect"
fresh detect
"$B" detect >"$WORK/d.json" 2>"$WORK/d.err"
check "detect prints JSON" 'jq -e . "$WORK/d.json" >/dev/null'
check "source dir: src" '[[ $(jq -c .sourceDirs "$WORK/d.json") == "[\"src\"]" ]]'
check "15 routines, 7 classes" '[[ $(jq -c "[.files.routines, .files.classes]" "$WORK/d.json") == "[15,7]" ]]'
check "test package OM.Test" '[[ $(jq -r .tests.package "$WORK/d.json") == OM.Test ]]'
check "git, no svn, nothing existing, no headerless file, not a legacy project" '[[ $(jq -c "[.git, .svn, (.existing | length), (.headerless | length), .legacyProject]" "$WORK/d.json") == "[true,false,0,0,false]" ]]'
check "free docker ports proposed" 'jq -e ".dockerPorts.web > 0 and .dockerPorts.superserver > 0" "$WORK/d.json" >/dev/null'
check "detect wrote nothing" '[[ -z "$(git -C "$P" status --porcelain | grep -v "^?? src/")" ]]'
printf ' ; no header\nOLD ;\n q\n' >"$P/src/rtn/OLD.rtn"
check "a routine without a header is listed" '[[ $("$B" detect | jq -c .headerless) == "[\"src/rtn/OLD.rtn\"]" ]]'

echo "== detect: other IRIS servers, their connection, never their password"
jq -n '{ mcpServers: { "iris-interop-dev": { command: "/opt/bin/iris-interop-dev", args: ["mcp"],
          env: { IRIS_HOST: "iris1.example", IRIS_WEB_PORT: "52773", IRIS_NAMESPACE: "INTEROP", IRIS_PASSWORD: "s3cret", IRIS_USERNAME: "dev" } } } }' \
  >"$CLAUDE_CONFIG_DIR/.claude.json"
"$B" detect >"$WORK/d2.json"
check "the user-scope server and its connection" '[[ $(jq -c ".otherServers[0] | [.name, .scope, .env.IRIS_HOST, .env.IRIS_NAMESPACE, .env.IRIS_USERNAME]" "$WORK/d2.json") == "[\"iris-interop-dev\",\"user scope\",\"iris1.example\",\"INTEROP\",\"dev\"]" ]]'
check "its password is not read out" '! grep -q s3cret "$WORK/d2.json" && ! jq -e ".otherServers[0].env | has(\"IRIS_PASSWORD\")" "$WORK/d2.json" >/dev/null'
echo '{}' >"$CLAUDE_CONFIG_DIR/.claude.json"

echo "== write, docker, legacy pack"
fresh docker
mkdir -p "$P/.claude" && echo '{"model": "keep-me", "permissions": {"allow": ["Bash(make:*)"]}}' >"$P/.claude/settings.json"
"$B" write --mode docker --pack legacy --name dev-test --publish ui=scripts/ui.sh >"$WORK/w1" 2>&1; rc=$?
check "write succeeds" '[[ $rc == 0 ]]'
check "no template token left" '[[ -z "$(left_tokens)" ]]'
check "toml: dev credentials and container" 'grep -q "^password = \"SYS\"" "$P/.iris-agentic-dev.toml" && grep -q "^container = \"dev-test-iris\"" "$P/.iris-agentic-dev.toml"'
check "toml: a free web port" 'grep -qE "^web_port = [0-9]+$" "$P/.iris-agentic-dev.toml"'
check "runtime config" '[[ $(jq -c "[.sourceDirs, .environment, .sourceControl, .packs, .uploadOnSave, .tests.package, .container]" "$P/.claude/iris-dev.json") == "[[\"src\"],\"docker\",\"client\",[\"legacy\"],true,\"OM.Test\",\"dev-test-iris\"]" ]]'
check "runtime config: publish entry" '[[ $(jq -c .publish "$P/.claude/iris-dev.json") == "[{\"dir\":\"ui\",\"command\":\"scripts/ui.sh\"}]" ]]'
check "runtime config: no legacy keys" 'C "has(\"errors\") or has(\"lint\") | not"'
check "settings: marketplace intersystems-ib, plugins iris-dev and iris-legacy" 'S ".extraKnownMarketplaces[\"intersystems-ib\"].source == {source: \"github\", repo: \"intersystems-ib/iris-dev\"} and .enabledPlugins[\"iris-dev@intersystems-ib\"] == true and .enabledPlugins[\"iris-legacy@intersystems-ib\"] == true and (.enabledPlugins | has(\"iris-interop-skills@intersystems-ib\") | not)"'
check "settings: existing keys and rules kept" 'S ".model == \"keep-me\" and (.permissions.allow | index(\"Bash(make:*)\"))"'
check "settings: iris-dev's read-only tools allowed, iris_execute not" 'S "(.permissions.allow | index(\"mcp__plugin_iris-dev_iris__iris_search\")) and ((.permissions.allow | index(\"mcp__plugin_iris-dev_iris__iris_execute\")) | not)"'
check "settings: no iris-legacy tool name" '! grep -q plugin_iris-legacy "$P/.claude/settings.json"'
check "settings: credentials file unreadable" 'S ".permissions.deny | index(\"Read(./.claude/settings.local.json)\")"'
check "settings: the standard IRIS servers' tools hidden" 'S "(.permissions.deny | index(\"mcp__iris-interop-dev\")) and (.permissions.deny | index(\"mcp__iris-agentic-dev\"))"'
check "client: no IRIS_INTEROP_SCM, no iis-scm" 'S "(.env.IRIS_INTEROP_SCM // null) == null" && [[ ! -e "$P/.claude/iis-scm" ]]'
check "no other IRIS server, no note" '! grep -q "^Note: the IRIS MCP server" "$WORK/w1"'
check "says what the legacy pack runs next" 'grep -q "/iris-legacy:init" "$WORK/w1"'
check "gitignore: local settings, sync store, conflicts, .env, key" 'for l in .claude/settings.local.json .claude/iris-dev-sync.json .claude/iris-dev-conflicts/ .env iris.key; do grep -qxF "$l" "$P/.gitignore" || exit 1; done'
check "stack files written" 'for f in docker-compose.yml docker-compose.licensed.yml .env.example docker/iris/Dockerfile docker/iris/iris.script docker/webgateway/CSP.ini scripts/up.sh scripts/load.sh scripts/test.sh; do [[ -f "$P/$f" ]] || exit 1; done'
check "scripts executable and parse" 'for f in "$P"/scripts/*.sh; do [[ -x "$f" ]] && bash -n "$f" || exit 1; done'
check "load.sh reads the runtime config" 'grep -q ".claude/iris-dev.json" "$P/scripts/load.sh"'
# check.sh against a curl stand-in that logs its arguments, answers 200 and gives each web
# application a session cookie: one jar for every call, then IRISLogout=end for each session.
mkdir -p "$WORK/curlstub"
cat >"$WORK/curlstub/curl" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CURL_LOG"
url="" jar="" fmt=""
while (($#)); do
  case "$1" in -c) jar=$2; shift ;; -w) fmt=$2; shift ;; -b | -o | -K | -X | --max-time) shift ;; http*) url=$1 ;; esac
  shift
done
if [[ -n "${CURL_DOWN:-}" ]]; then [[ -z "$fmt" ]] || printf 000; exit 7; fi
app=$(sed -nE 's#^https?://[^/]+(/api/atelier/|/csp/sys/).*#\1#p' <<<"$url")
if [[ -n "$jar" && -n "$app" ]] && ! grep -qs "UP${app//\//-}" "$jar"; then
  printf '#HttpOnly_localhost\tFALSE\t%s\tFALSE\t0\tCSPSESSIONID-SP-1-UP%s\tx\n' "$app" "${app//\//-}" >>"$jar"
fi
[[ -z "$fmt" ]] || printf 200
EOF2
chmod +x "$WORK/curlstub/curl"
CURL_LOG="$WORK/curl.log" PATH="$WORK/curlstub:$PATH" "$P/scripts/check.sh" >"$WORK/chk1" 2>&1; rc=$?
jar=$(sed -nE 's/.* -c ([^ ]+) .*/\1/p' "$WORK/curl.log" | sort -u)
check "check.sh: one cookie jar for every call" '[[ $rc == 0 && $(grep -c . <<<"$jar") == 1 ]] && ! grep -v IRISLogout "$WORK/curl.log" | grep -vqF -- "-b $jar -c $jar"'
check "check.sh: ends the Atelier and the portal session last" '[[ "$(tail -2 "$WORK/curl.log" | grep -oE "/[a-z/]+(UtilHome.csp)?\?IRISLogout=end" | tr "\n" " ")" == "/api/atelier/?IRISLogout=end /csp/sys/UtilHome.csp?IRISLogout=end " ]] && tail -2 "$WORK/curl.log" | grep -qF -- "-b $jar"'
check "check.sh: the jar is removed, no password in an argument" '[[ ! -e "$jar" ]] && ! grep -q "_SYSTEM:SYS" "$WORK/curl.log"'
: >"$WORK/curl.log"
CURL_DOWN=1 CURL_LOG="$WORK/curl.log" PATH="$WORK/curlstub:$PATH" "$P/scripts/check.sh" >"$WORK/chk2" 2>&1; rc=$?
check "check.sh: no session, no logout request" '[[ $rc == 1 ]] && grep -q "check: FAILED" "$WORK/chk2" && ! grep -q IRISLogout "$WORK/curl.log"'
check "CLAUDE.md: docker sections only" 'grep -q "scripts/test.sh \[class or package\]" "$P/CLAUDE.md" && ! grep -q "shared development instance" "$P/CLAUDE.md" && no_tags'
check "CLAUDE.md: client with upload-on-save" 'grep -q "a hook uploads and compiles it" "$P/CLAUDE.md" && ! grep -q "save it to IRIS with \`iris_doc\` (mode put)" "$P/CLAUDE.md"'
check "CLAUDE.md: names the source-control mode and the namespace argument" 'grep -q "source control \`client\`" "$P/CLAUDE.md" && grep -q "Pass \`namespace: \"DEV_TEST\"\`" "$P/CLAUDE.md"'
check "CLAUDE.md: one iris-dev block" '[[ $(grep -c "^<!-- iris-dev:begin" "$P/CLAUDE.md") == 1 && $(grep -c "^<!-- iris-dev:end -->" "$P/CLAUDE.md") == 1 ]]'
if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  check "compose file validates" '(cd "$P" && cp .env.example .env && docker compose config -q)'
else
  skip "compose file validates (no docker compose)"
fi

echo "== write again: nothing changes"
for f in CLAUDE.md .claude/settings.json .gitignore .iris-agentic-dev.toml .claude/iris-dev.json; do cp "$P/$f" "$WORK/before.$(basename "$f")"; done
"$B" write --mode docker --pack legacy --name dev-test --publish ui=scripts/ui.sh >"$WORK/w2" 2>&1
check "second write identical" 'for f in CLAUDE.md .claude/settings.json .gitignore .iris-agentic-dev.toml .claude/iris-dev.json; do cmp -s "$P/$f" "$WORK/before.$(basename "$f")" || exit 1; done'
check "second write keeps the stack files" 'grep -q "Kept" "$WORK/w2" && grep -q "scripts/up.sh" "$WORK/w2"'
sed -i.bak 's/^The ObjectScript in/EDITED The ObjectScript in/' "$P/CLAUDE.md" && rm -f "$P/CLAUDE.md.bak" && echo "project note" >>"$P/CLAUDE.md"
"$B" write --mode docker --pack legacy --name dev-test --publish ui=scripts/ui.sh >/dev/null 2>&1
sed -i.bak '/^\.claude\/iris-dev-conflicts\/$/d' "$P/.gitignore" && rm -f "$P/.gitignore.bak"
"$B" write --mode docker --pack legacy --name dev-test --publish ui=scripts/ui.sh >/dev/null 2>&1
check "a missing line comes back under the one iris-dev heading" '[[ $(grep -cxF "# iris-dev" "$P/.gitignore") == 1 ]] && grep -qxF ".claude/iris-dev-conflicts/" "$P/.gitignore"'
check "the iris-dev block is regenerated, notes outside it kept" '! grep -q "^EDITED" "$P/CLAUDE.md" && grep -q "^project note$" "$P/CLAUDE.md" && [[ $(grep -c "iris-dev:begin" "$P/CLAUDE.md") == 1 ]]'

echo "== write, a new project with no code yet"
empty new-interop
"$B" write --mode existing --pack interop --source-control client --host localhost --web-port 80 --namespace APPDEV >"$WORK/wn" 2>&1; rc=$?
check "client, no code at all: src/ is made, not refused" '[[ $rc == 0 && -d "$P/src" ]] && C ".sourceDirs == [\"src\"] and .sourceControl == \"client\""'
empty headerless-only
mkdir -p "$P/rtn" && printf 'ABC ; no header\n quit\n' >"$P/rtn/ABC.mac"
"$B" write --mode existing --pack legacy --source-control client --host localhost --web-port 80 --namespace APPDEV >"$WORK/wh" 2>&1; rc=$?
check "client, only headerless routines: still refused, init named" '[[ $rc != 0 ]] && grep -q "iris-legacy:init" "$WORK/wh" && [[ ! -e "$P/src" ]]'

echo "== write, existing instance, interop pack"
fresh existing
printf '# Our app\n\nKeep me.\n' >"$P/CLAUDE.md"
"$B" write --mode existing --pack interop --source-control client --host iris-dev.example --web-port 443 --scheme https --web-prefix iris --namespace APPDEV >"$WORK/w3" 2>&1; rc=$?
check "write succeeds" '[[ $rc == 0 ]]'
check "toml: no credentials" '! grep -qE "^(username|password)" "$P/.iris-agentic-dev.toml"'
check "toml: host, https, prefix, namespace" 'grep -q "^host = \"iris-dev.example\"" "$P/.iris-agentic-dev.toml" && grep -q "^scheme = \"https\"" "$P/.iris-agentic-dev.toml" && grep -q "^web_prefix = \"iris\"" "$P/.iris-agentic-dev.toml" && grep -q "^namespace = \"APPDEV\"" "$P/.iris-agentic-dev.toml"'
check "interop: no upload-on-save" 'C ".packs == [\"interop\"] and .uploadOnSave == false"'
check "settings: plugins iris-dev and iris-interop-skills" 'S ".enabledPlugins[\"iris-dev@intersystems-ib\"] == true and .enabledPlugins[\"iris-interop-skills@intersystems-ib\"] == true and (.enabledPlugins | has(\"iris-legacy@intersystems-ib\") | not)"'
check "no stack files" '[[ ! -e "$P/docker-compose.yml" && ! -e "$P/scripts" ]]'
check "CLAUDE.md: block appended, own text kept" '[[ "$(head -3 "$P/CLAUDE.md" | tr "\n" "|")" == "# Our app||Keep me.|" ]] && grep -q "iris-dev:begin" "$P/CLAUDE.md"'
check "CLAUDE.md: existing-instance sections only" 'grep -q "shared development instance at \`iris-dev.example\`" "$P/CLAUDE.md" && grep -q "iris_test" "$P/CLAUDE.md" && ! grep -q "scripts/up.sh" "$P/CLAUDE.md" && no_tags'
check "CLAUDE.md: interop saves with iris_doc, no upload hook" 'grep -q "save it to IRIS with \`iris_doc\` (mode put)" "$P/CLAUDE.md" && ! grep -q "a hook uploads and compiles it" "$P/CLAUDE.md"'
check "CLAUDE.md: a shared instance never loses someone else's change" 'grep -q "a save never overwrites a version someone changed in IRIS" "$P/CLAUDE.md"'
check "no legacy next step" '! grep -q "/iris-legacy:init" "$WORK/w3"'
check "says how to set the credentials" 'grep -q "IRIS_PASSWORD" "$WORK/w3"'
env -u IRIS_USERNAME -u IRIS_PASSWORD "$B" prove >"$WORK/p0" 2>&1; rc=$?
check "prove refuses without credentials" '[[ $rc != 0 ]] && grep -q "FAIL credentials" "$WORK/p0"'

echo "== write, both packs"
fresh both
"$B" write "${EX[@]}" --pack legacy --pack interop --source-control client >/dev/null 2>&1
check "both packs, upload-on-save on, all three plugins" 'C ".packs == [\"interop\", \"legacy\"] and .uploadOnSave == true" && S "[.enabledPlugins[\"iris-dev@intersystems-ib\", \"iris-legacy@intersystems-ib\", \"iris-interop-skills@intersystems-ib\"]] == [true, true, true]"'

echo "== write again with another pack: the packs follow, the rest is kept"
fresh repack
"$B" write "${EX[@]}" --pack legacy --source-control client --publish ui=scripts/ui.sh >/dev/null 2>&1
"$B" add-instance --name int --host localhost --web-port 80 --namespace INTEROP --source-control client --source-dir src2 --first-name oms --pack interop >"$WORK/rp0" 2>&1; rc=$?
check "add-instance --pack with a pack the project lacks: refused, naming write" '[[ $rc != 0 ]] && grep -q "Run write again with every pack" "$WORK/rp0" && ! grep -q "instance" "$P/.iris-agentic-dev.toml"'
"$B" write "${EX[@]}" --pack legacy --pack interop --source-control client >"$WORK/rp1" 2>&1; rc=$?
check "packs updated, upload-on-save kept on, the other settings kept" '[[ $rc == 0 ]] && C ".packs == [\"interop\", \"legacy\"] and .uploadOnSave == true and .publish[0].dir == \"ui\" and .sourceDirs == [\"src\"]" && grep -q "packs: interop, legacy" "$WORK/rp1"'
check "and the interop plugin enabled" 'S ".enabledPlugins[\"iris-interop-skills@intersystems-ib\"] == true"'
"$B" write "${EX[@]}" --pack interop --source-control client >/dev/null 2>&1
check "interop alone: upload-on-save off" 'C ".packs == [\"interop\"] and .uploadOnSave == false"'

echo "== write: other IRIS servers"
fresh servers
cat >"$P/.mcp.json" <<'EOF'
{ "mcpServers": { "proj-iris": { "command": "/opt/iris-agentic-dev", "args": ["mcp"] },
                  "docs": { "command": "npx", "args": ["some-docs-server"] } } }
EOF
jq -n --arg r "$P" '{
  mcpServers: { "iris-interop-dev": { command: "/opt/homebrew/bin/iris-interop-dev", args: ["mcp"] },
                "playwright": { command: "npx", args: ["@playwright/mcp@latest"] } },
  projects: { ($r): { mcpServers: { "my-iris": { command: "/usr/local/bin/iris-interop-dev", args: ["mcp"] } } } }
}' >"$CLAUDE_CONFIG_DIR/.claude.json"
"$B" write "${EX[@]}" --pack interop --source-control client >"$WORK/s1" 2>&1; rc=$?
check "write succeeds" '[[ $rc == 0 ]]'
check "user scope, standard name: named as hidden, removal offered" 'grep -q "server iris-interop-dev (user scope) also starts here; the deny rule.*claude mcp remove iris-interop-dev" "$WORK/s1"'
check "local scope, other name: its deny rule named" 'grep -q "server my-iris (local scope) also starts here.*\"mcp__my-iris\"" "$WORK/s1"'
check "project .mcp.json: named" 'grep -q "server proj-iris (.mcp.json) also starts here.*\"mcp__proj-iris\"" "$WORK/s1"'
check "servers that are not IRIS: no note" '! grep -qE "server (playwright|docs) " "$WORK/s1"'
echo '{ not json' >"$CLAUDE_CONFIG_DIR/.claude.json"
rm -f "$P/.claude/iris-dev.json"
"$B" write "${EX[@]}" --pack interop --source-control client >"$WORK/s2" 2>&1; rc=$?
check "an unreadable Claude Code config: write still succeeds" '[[ $rc == 0 ]] && grep -q "server proj-iris (.mcp.json)" "$WORK/s2"'
echo '{}' >"$CLAUDE_CONFIG_DIR/.claude.json"

echo "== refusals"
mkdir -p "$WORK/novcs/src" && cp "$KIT/tests/fixtures/oms/src/rtn/OMUTL.mac" "$WORK/novcs/src/"
CLAUDE_PROJECT_DIR="$WORK/novcs" "$B" write --mode docker --pack legacy >"$WORK/r1" 2>&1; rc=$?
check "neither git nor svn: refused" '[[ $rc != 0 ]] && grep -q "under neither git nor SVN" "$WORK/r1" && [[ ! -e "$WORK/novcs/.iris-agentic-dev.toml" ]]'
mkdir -p "$WORK/novcs/.svn"
CLAUDE_PROJECT_DIR="$WORK/novcs" "$B" write --mode docker --pack legacy --name svn-test >"$WORK/r1b" 2>&1; rc=$?
check "an SVN working copy is version control too" '[[ $rc == 0 && -f "$WORK/novcs/.claude/iris-dev.json" ]]'
check "no test classes: the default test package drops the namespace's _" '[[ $(jq -r .tests.package "$WORK/novcs/.claude/iris-dev.json") == SVNTEST.Test ]]'

echo "== a guessed test package is replaced once the code is local"
# L4 (campaign 2026-12-21): bootstrapped before the sync brought any code, the project recorded
# APPDEV-style <NS>.Test while its tests were in OM.Test, and a later write rendered the CLAUDE.md
# block from the detected package while the runtime config kept the guess.
empty guess
"$B" write "${EX[@]}" --pack legacy --source-control none >"$WORK/g1" 2>&1; rc=$?
check "no code yet: the package is the namespace's, recorded as a guess" '[[ $rc == 0 ]] && C ".tests.package == \"APPDEV.Test\" and .tests.guessed == true" && grep -q "default \`APPDEV.Test\`\|tests are in \`APPDEV.Test\`" "$P/CLAUDE.md"'
"$B" write "${EX[@]}" --pack legacy --source-control none >"$WORK/g2" 2>&1
check "still no code: the guess stands, config and block alike" 'C ".tests.package == \"APPDEV.Test\" and .tests.guessed == true" && grep -q "APPDEV.Test" "$P/CLAUDE.md"'
cp -R "$KIT/tests/fixtures/oms/src/." "$P/src/"   # what a sync from IRIS brings
"$B" write "${EX[@]}" --pack legacy --source-control none >"$WORK/g3" 2>&1; rc=$?
check "the code is local: the detected package replaces the guess in the config" '[[ $rc == 0 ]] && C ".tests.package == \"OM.Test\" and (.tests | has(\"guessed\") | not)"'
check "... and in the CLAUDE.md block, with no trace of the guess" 'grep -q "OM.Test" "$P/CLAUDE.md" && ! grep -q "APPDEV.Test" "$P/CLAUDE.md"'
check "... and the report names the change" 'grep -q "test package: OM.Test, was APPDEV.Test" "$WORK/g3"'
"$B" write "${EX[@]}" --pack legacy --source-control none >"$WORK/g4" 2>&1
check "written again with nothing new: the runtime config is kept" '! grep -q "iris-dev.json (" "$WORK/g4" && C ".tests.package == \"OM.Test\""'
"$B" write "${EX[@]}" --pack legacy --source-control none --test-package Mine.Test >"$WORK/g5" 2>&1
check "--test-package always wins, config and block alike" 'C ".tests.package == \"Mine.Test\"" && grep -q "Mine.Test" "$P/CLAUDE.md" && ! grep -q "OM.Test" "$P/CLAUDE.md"'
"$B" write "${EX[@]}" --pack legacy --source-control none >"$WORK/g6" 2>&1
check "a package that was not a guess stands against detection, config and block alike" 'C ".tests.package == \"Mine.Test\"" && grep -q "Mine.Test" "$P/CLAUDE.md" && ! grep -q "OM.Test" "$P/CLAUDE.md"'
fresh nopack
"$B" write --mode docker >"$WORK/r0" 2>&1; rc=$?
check "no --pack: refused, nothing written" '[[ $rc != 0 ]] && grep -q "\-\-pack legacy|interop" "$WORK/r0" && [[ ! -e "$P/.iris-agentic-dev.toml" ]]'
"$B" write --mode docker --pack cobol >"$WORK/r0b" 2>&1; rc=$?
check "an unknown pack: refused" '[[ $rc != 0 ]] && grep -q "\-\-pack cobol: legacy or interop" "$WORK/r0b"'
fresh prod
for args in "--namespace OMSPROD --host localhost" "--namespace %SYS --host localhost" "--namespace APP --host prd-iris.example" "--namespace LIVE --host localhost"; do
  # shellcheck disable=SC2086
  "$B" write --mode existing --pack legacy --source-control client --web-port 80 $args >"$WORK/r2" 2>&1; rc=$?
  check "refused: $args" '[[ $rc != 0 ]] && grep -q "looks like production" "$WORK/r2" && [[ ! -e "$P/.iris-agentic-dev.toml" && ! -e "$P/CLAUDE.md" ]]'
done
"$B" write --mode existing --pack legacy --source-control client --web-port 80 --namespace PRODUCTS --host localhost --not-production >"$WORK/r3" 2>&1; rc=$?
check "--not-production lets PRODUCTS through" '[[ $rc == 0 ]] && grep -q "^namespace = \"PRODUCTS\"" "$P/.iris-agentic-dev.toml"'
fresh badsrc
"$B" write --mode docker --pack legacy --source-dir ../elsewhere >"$WORK/r4" 2>&1; rc=$?
check "source dir outside the project: refused" '[[ $rc != 0 ]] && grep -q "not a folder inside the project" "$WORK/r4"'

echo "== write: where source control lives"
fresh scm-missing
"$B" write "${EX[@]}" --pack legacy >"$WORK/m0" 2>&1; rc=$?
check "existing without --source-control: refused, nothing written" '[[ $rc != 0 ]] && grep -q "needs --source-control client|server|none" "$WORK/m0" && [[ ! -e "$P/.iris-agentic-dev.toml" ]]'
"$B" write --mode docker --pack legacy --name dev-test --source-control none >"$WORK/m1" 2>&1; rc=$?
check "docker with another mode: refused" '[[ $rc != 0 ]] && grep -q "it is client" "$WORK/m1"'
"$B" write "${EX[@]}" --pack legacy --source-control client --sync-match "A*" >"$WORK/m2" 2>&1; rc=$?
check "client with --sync-match: refused" '[[ $rc != 0 ]] && grep -q "are for a local copy of IRIS" "$WORK/m2"'
"$B" write "${EX[@]}" --pack legacy --source-control client --layout inside >"$WORK/m2b" 2>&1; rc=$?
check "client with --layout: refused" '[[ $rc != 0 ]] && grep -q "\-\-layout is for server mode" "$WORK/m2b"'
"$B" write "${EX[@]}" --pack legacy --source-control none --provider CCR >"$WORK/m2c" 2>&1; rc=$?
check "none with --provider: refused" '[[ $rc != 0 ]] && grep -q "\-\-provider is for server mode" "$WORK/m2c"'
"$B" write "${EX[@]}" --pack legacy --source-control svn >"$WORK/m2d" 2>&1; rc=$?
check "an unknown mode: refused, naming the three" '[[ $rc != 0 ]] && grep -q "client, server or none" "$WORK/m2d"'
fresh scm-client
"$B" write "${EX[@]}" --pack legacy --source-control client >/dev/null 2>&1
check "client: the files are the truth" 'C ".sourceControl == \"client\"" && grep -q "is the source of truth; git on the developer" "$P/CLAUDE.md" && ! grep -q "IRIS namespace \`APPDEV\` is the source of truth" "$P/CLAUDE.md"'
check "client: the source dir is not gitignored" '! grep -qxF "/src/" "$P/.gitignore"'
check "files is read as client" 'fresh scm-files && "$B" write "${EX[@]}" --pack legacy --source-control files >/dev/null 2>&1 && C ".sourceControl == \"client\""'
# none: the code lives only in IRIS, so the repository has none yet.
empty scm-none
"$B" write "${EX[@]}" --pack legacy --source-control none >"$WORK/m3" 2>&1; rc=$?
check "none: an empty repository is fine, src/ is made" '[[ $rc == 0 && -d "$P/src" ]] && C ".sourceDirs == [\"src\"] and .sourceControl == \"none\" and (has(\"layout\") | not)"'
check "none: IRIS is the truth, the copy is versioned, commits proposed" 'grep -q "IRIS namespace \`APPDEV\` is the source of truth" "$P/CLAUDE.md" && grep -q "versioned with git as the history" "$P/CLAUDE.md" && grep -q "Never commit on your" "$P/CLAUDE.md" && ! grep -qxF "/src/" "$P/.gitignore"'
check "none: the copy is refreshed before an edit, saved by the hook after it" 'grep -q "\*\*Before\*\* each edit" "$P/CLAUDE.md" && grep -q "\*\*After\*\* each edit, a hook saves it" "$P/CLAUDE.md"'
check "none: says to take the copy and propose a baseline commit" 'grep -q "run bootstrap.sh sync" "$WORK/m3" && grep -q "propose a first commit" "$WORK/m3"'
check "none: no IRIS_INTEROP_SCM, no iis-scm (iris-interop-skills 1.x knows only files and ccr)" 'S "(.env.IRIS_INTEROP_SCM // null) == null" && [[ ! -e "$P/.claude/iis-scm" ]]'
check "none: no client-only rule in CLAUDE.md, no tag left" '! grep -q "Anything that exists only in IRIS is lost" "$P/CLAUDE.md" && no_tags'
fresh scm-server
git -C "$P" add -A
"$B" write "${EX[@]}" --pack legacy --source-control server --provider Acme.SVN.Hooks >"$WORK/m4" 2>&1; rc=$?
check "server: separate layout by default, provider recorded" '[[ $rc == 0 ]] && C ".sourceControl == \"server\" and .layout == \"separate\" and .provider == \"Acme.SVN.Hooks\""'
check "server: the copy is gitignored" 'grep -qxF "/src/" "$P/.gitignore"'
check "server: names the files git still tracks" 'grep -q "git already tracks files in" "$WORK/m4"'
check "server: check-out through iris_source_control, commits by people with the provider's tools" 'grep -q "Source control lives in IRIS" "$P/CLAUDE.md" && grep -q "action=checkout" "$P/CLAUDE.md" && grep -q "(\`Acme.SVN.Hooks\`)" "$P/CLAUDE.md"'
check "server without CCR: no IRIS_INTEROP_SCM, no iis-scm" 'S "(.env.IRIS_INTEROP_SCM // null) == null" && [[ ! -e "$P/.claude/iis-scm" ]]'
check "server: no CCR rules" '! grep -q "The provider is \*\*CCR\*\*" "$P/CLAUDE.md"'
empty scm-ccr
"$B" write "${EX[@]}" --pack legacy --source-control ccr --sync-match "APP*" --sync-exclude "APP.Old.*" >"$WORK/m5" 2>&1; rc=$?
check "ccr: read as server with provider CCR, with the sync scope" '[[ $rc == 0 ]] && C ".sourceControl == \"server\" and .provider == \"CCR\" and .sync == {match: [\"APP*\"], exclude: [\"APP.Old.*\"]}"'
check "ccr: the old value ccr for the interop skills 1.x" 'S ".env.IRIS_INTEROP_SCM == \"ccr\"" && grep -qx ccr "$P/.claude/iis-scm"'
check "ccr: the CCR rules, the copy gitignored" 'grep -q "Never\*\* check in, submit" "$P/CLAUDE.md" && grep -q "%AddToSourceControl" "$P/CLAUDE.md" && grep -qxF "/src/" "$P/.gitignore" && grep -q "(\`CCR'"'"'s UI\`)" "$P/CLAUDE.md"'
check "ccr: no none section" '! grep -q "versioned with git as the history" "$P/CLAUDE.md"'
"$B" write "${EX[@]}" --pack legacy --source-control client --source-dir src >"$WORK/m5b" 2>&1
check "back to client: the ccr iis-scm and IRIS_INTEROP_SCM are gone" '[[ ! -e "$P/.claude/iis-scm" ]] && S "(.env.IRIS_INTEROP_SCM // null) == null" && grep -q "iis-scm (removed" "$WORK/m5b"'
"$B" write "${EX[@]}" --pack legacy --source-control none --sync-match 'a;rm' >"$WORK/m6" 2>&1; rc=$?
check "a sync pattern with other characters: refused" '[[ $rc != 0 ]] && grep -q "document names, \* and ? only" "$WORK/m6"'
check "scm-class: none, CCR, other hooks" '[[ $("$B" scm-class "" | jq -c .suggests) == "[\"client\",\"none\"]" && $("$B" scm-class "%Studio.SourceControl.ISC" | jq -c "[.suggests, .provider]") == "[[\"server\"],\"CCR\"]" && $("$B" scm-class "Acme.SC" | jq -c "[.suggests, .provider]") == "[[\"server\"],\"Acme.SC\"]" ]]'

echo "== server mode, inside the working copy"
fresh inside
"$B" write "${EX[@]}" --pack legacy --pack interop --source-control server --layout inside >"$WORK/i1" 2>&1; rc=$?
check "inside: written, no local copy, no upload-on-save" '[[ $rc == 0 ]] && C ".layout == \"inside\" and .sourceDirs == [] and .uploadOnSave == false"'
check "inside: says upload-on-save stays off" 'grep -q "upload-on-save stays off in the inside layout" "$WORK/i1"'
check "inside: Edit and Write denied on the code files" 'S "[\"Edit(./**/*.cls)\", \"Write(./**/*.cls)\", \"Edit(./**/*.mac)\", \"Write(./**/*.inc)\", \"Edit(./**/*.int)\"] - .permissions.deny == []"'
check "inside: no other deny rule lost" 'S ".permissions.deny | index(\"Read(./.claude/settings.local.json)\")"'
check "inside: the code is not gitignored, no sync step" '! grep -qxF "/src/" "$P/.gitignore" && ! grep -q "run bootstrap.sh sync" "$WORK/i1"'
check "inside: CLAUDE.md says change code through the MCP, no mirror text" 'grep -q "This folder is the IRIS-side working copy" "$P/CLAUDE.md" && ! grep -q "hold a local copy of its code" "$P/CLAUDE.md" && no_tags'
fresh inside-src
"$B" write "${EX[@]}" --pack legacy --source-control server --layout inside --source-dir src >"$WORK/i2" 2>&1; rc=$?
check "inside with --source-dir: refused" '[[ $rc != 0 ]] && grep -q "keeps no local copy" "$WORK/i2"'

echo "== server mode, separate layout with the working copy read-only"
fresh separate
mkdir -p "$WORK/svn-wc/App" && WCDIR="$(cd "$WORK/svn-wc" && pwd -P)"
# The forms Windows needs: native (C:/Users/...) in the files, and /c/Users/... after the // of a
# permission rule, the form Claude Code matches rules against there.
case "${OSTYPE:-}" in
  msys* | cygwin*) WCN=$(cygpath -m "$WCDIR"); WCR=$(printf '%s' "$WCN" | sed -E 's#^([A-Za-z]):#/\L\1#') ;;
  *) WCN=$WCDIR WCR=$WCDIR ;;
esac
"$B" write "${EX[@]}" --pack interop --source-control server --working-copy "$WCDIR" >"$WORK/sp1" 2>&1; rc=$?
[[ $rc == 0 ]] || sed 's/^/  | /' "$WORK/sp1"
check "separate: written, the working copy recorded" '[[ $rc == 0 ]] && C ".layout == \"separate\" and .workingCopy == \"'"$WCN"'\""'
check "separate: the working copy readable, Edit and Write denied on it" 'S "(.permissions.additionalDirectories | index(\"'"$WCN"'\")) and (.permissions.deny | index(\"Edit(/'"$WCR"'/**)\")) and (.permissions.deny | index(\"Write(/'"$WCR"'/**)\"))"'
# rpath's Windows branch, on every OS: a stand-in cygpath answers for a D: drive with a space.
mkdir -p "$WORK/fake-cygpath" && printf '#!/bin/sh\n[ "$1" = -m ] && echo "D:/Work Dir/wc"\n' >"$WORK/fake-cygpath/cygpath" && chmod +x "$WORK/fake-cygpath/cygpath"
got=$(PATH="$WORK/fake-cygpath:$PATH"; source "$PLUGIN/scripts/common.sh" >/dev/null 2>&1; WINDOWS=1; rpath "/d/Work Dir/wc")
check "rule path on Windows: lowercase drive, /d/Work Dir/wc not D:/Work Dir/wc" '[[ $got == "/d/Work Dir/wc" ]]'
check "separate, interop: change code through the MCP, the copy follows" 'grep -q "hold a local copy of its code" "$P/CLAUDE.md" && grep -q "Bring" "$P/CLAUDE.md" && ! grep -q "\*\*After\*\* each edit, a hook saves it" "$P/CLAUDE.md" && no_tags'
fresh separate-bad
"$B" write "${EX[@]}" --pack interop --source-control server --working-copy "$WORK/nowhere" >"$WORK/sp2" 2>&1; rc=$?
check "a working copy that does not exist: refused" '[[ $rc != 0 ]] && grep -q "not a folder" "$WORK/sp2"'
mkdir -p "$P/wc"
"$B" write "${EX[@]}" --pack interop --source-control server --working-copy "$P/wc" >"$WORK/sp3" 2>&1; rc=$?
check "a working copy inside the project: refused, pointing at the inside layout" '[[ $rc != 0 ]] && grep -q "use --layout inside" "$WORK/sp3"'
"$B" write "${EX[@]}" --pack interop --source-control none --working-copy "$WCDIR" >"$WORK/sp4" 2>&1; rc=$?
check "--working-copy outside server mode: refused" '[[ $rc != 0 ]] && grep -q "\-\-working-copy is for server mode" "$WORK/sp4"'

echo "== add-instance: a second IRIS instance"
fresh inst
"$B" write "${EX[@]}" --pack interop --pack legacy --source-control server --provider CCR --sync-match 'OM*' >/dev/null 2>&1
printf '{"docs":{}}\n' >"$P/.claude/iris-dev-sync.json"
cp "$P/.iris-agentic-dev.toml" "$WORK/inst.toml"; cp "$P/.claude/iris-dev.json" "$WORK/inst.json"
AI=(--name his --host his.example --web-port 57772 --namespace HISDEV --source-control client --source-dir his)
mkdir -p "$P/his"
"$B" add-instance "${AI[@]}" >"$WORK/ai0" 2>&1; rc=$?
check "the first add-instance needs a name for the existing connection" '[[ $rc != 0 ]] && grep -q -- "--first-name NAME.*iris-dev.example:80, namespace APPDEV" "$WORK/ai0"'
check "and changes nothing" 'cmp -s "$P/.iris-agentic-dev.toml" "$WORK/inst.toml" && cmp -s "$P/.claude/iris-dev.json" "$WORK/inst.json"'
"$B" add-instance "${AI[@]}" --first-name app --source-dir src/rtn >"$WORK/ai1" 2>&1; rc=$?
check "a folder inside another instance's folder is refused" '[[ $rc != 0 ]] && grep -q "src/rtn is inside src/" "$WORK/ai1" && cmp -s "$P/.claude/iris-dev.json" "$WORK/inst.json"'
"$B" add-instance --name his --host prod-his.example --web-port 1 --namespace HIS --source-control client --source-dir his --first-name app >"$WORK/ai2" 2>&1; rc=$?
check "a production-looking instance is refused" '[[ $rc != 0 ]] && grep -q "looks like production" "$WORK/ai2"'
"$B" add-instance --name "a b" --host h --web-port 1 --namespace N --source-control client --source-dir his --first-name app >"$WORK/ai3" 2>&1; rc=$?
check "a name that is not letters, digits, - and _ is refused" '[[ $rc != 0 ]] && grep -q "letters, digits" "$WORK/ai3"'
"$B" add-instance "${AI[@]}" --first-name app >"$WORK/ai" 2>&1; rc=$?
check "add-instance succeeds" '[[ $rc == 0 ]]'
check "toml: mode operate, the first instance from the flat file, then the new one" '[[ $(grep -cE "^\[instance\.(app|his)\]$" "$P/.iris-agentic-dev.toml") == 2 ]] && grep -q "^mode = \"operate\"$" "$P/.iris-agentic-dev.toml" && ! grep -qE "^host = \"iris-dev.example\"$" <(sed -n "1,/^\[instance/p" "$P/.iris-agentic-dev.toml")'
# tblock NAME KEYS: the KEYS lines (an ERE alternation) of the toml's [instance.NAME] block, on one line
tblock() { awk -v s="[instance.$1]" '/^\[/ { f = ($0 == s); next } f' "$P/.iris-agentic-dev.toml" | grep -E "^($2) " | tr '\n' ' '; }
check "toml: each instance's own host, namespace and mode" '[[ "$(tblock app "host|namespace|source_control")" == "host = \"iris-dev.example\" namespace = \"APPDEV\" source_control = \"server\" " && "$(tblock his "host|web_port|namespace|source_control")" == "host = \"his.example\" web_port = 57772 namespace = \"HISDEV\" source_control = \"client\" " ]]'
check "runtime config: each instance's dirs, mode, provider and sync scope" 'C ".instances.app == {sourceDirs: [\"src\"], sourceControl: \"server\", provider: \"CCR\", sync: {match: [\"OM*\"]}} and .instances.his == {sourceDirs: [\"his\"], sourceControl: \"client\"}"'
check "runtime config: every instance's dirs in sourceDirs; no project-wide sync or provider left" 'C ".sourceDirs == [\"src\", \"his\"] and (has(\"sync\") | not) and (has(\"provider\") | not)"'
check "the sync store moved to the first instance's name" '[[ -f "$P/.claude/iris-dev-sync.app.json" && ! -e "$P/.claude/iris-dev-sync.json" ]]'
check "gitignore: the instances' sync stores" 'grep -qxF ".claude/iris-dev-sync.*.json" "$P/.gitignore"'
check "CLAUDE.md: the instances section, with each instance's row and the server= rule" 'grep -q "^<!-- iris-dev:instances:begin" "$P/CLAUDE.md" && grep -qF "| \`app\` | iris-dev.example:80 | \`APPDEV\` | \`src/\` | server |" "$P/CLAUDE.md" && grep -qF "| \`his\` | his.example:57772 | \`HISDEV\` | \`his/\` | client |" "$P/CLAUDE.md" && grep -q "server: \"<instance>\"" "$P/CLAUDE.md"'
check "the interop skills see files: not every instance is under CCR" '! S ".env.IRIS_INTEROP_SCM" && [[ ! -e "$P/.claude/iis-scm" ]]'
check "names the credential variables" 'grep -qF "IRIS_PASSWORD_HIS" "$WORK/ai"'
check "the hooks find each file's instance" '(source "$PLUGIN/scripts/common.sh"; [[ "$(instance_of "$P/src/rtn")" == app && "$(instance_of "$P/his")" == his ]])'
"$B" add-instance --name lab-2 --host lab.example --web-port 52773 --namespace LAB --source-control server --provider CCR --source-dir lab --sync-match 'LB*' >"$WORK/ai4" 2>&1; rc=$?
check "a third instance: added, its folder created (IRIS holds its code)" '[[ $rc == 0 && -d "$P/lab" ]] && C ".instances[\"lab-2\"].sync.match == [\"LB*\"] and .sourceDirs == [\"src\", \"his\", \"lab\"]"'
check "a third instance: one CLAUDE.md section, three rows" '[[ $(grep -c "^<!-- iris-dev:instances:begin" "$P/CLAUDE.md") == 1 && $(grep -cE "^\| \`(app|his|lab-2)\` " "$P/CLAUDE.md") == 3 ]]'
check "a third instance: its folder is kept out of git (server)" 'grep -qxF "/lab/" "$P/.gitignore"'
check "the variable name of lab-2 is IRIS_PASSWORD_LAB_2" 'grep -qF "IRIS_PASSWORD_LAB_2" "$WORK/ai4"'
"$B" add-instance --name his --host h --web-port 1 --namespace N --source-control client --source-dir other >"$WORK/ai5" 2>&1; rc=$?
check "an instance name that exists is refused" '[[ $rc != 0 ]] && grep -q "named his exists" "$WORK/ai5"'
"$B" add-instance --name x --host h --web-port 1 --namespace N --source-control client --source-dir other --first-name y >"$WORK/ai6" 2>&1; rc=$?
check "--first-name once instances exist is refused" '[[ $rc != 0 ]] && grep -q "only for the first add-instance" "$WORK/ai6"'
fresh instd
"$B" write --mode docker --pack legacy --name inst-d >/dev/null 2>&1
"$B" add-instance "${AI[@]}" --first-name app >"$WORK/ai7" 2>&1; rc=$?
check "a Docker project is refused (instances are HTTP only)" '[[ $rc != 0 ]] && grep -q "Docker stack, reached through the container" "$WORK/ai7" && ! grep -q "^\[instance" "$P/.iris-agentic-dev.toml"'
fresh instk
"$B" write "${EX[@]}" --pack interop --source-control client >/dev/null 2>&1
echo 'container = "hand-added"' >>"$P/.iris-agentic-dev.toml"; mkdir -p "$P/his"
"$B" add-instance "${AI[@]}" --first-name app >"$WORK/ai8" 2>&1; rc=$?
check "an existing-instance file that names a container is refused too" '[[ $rc != 0 ]] && grep -q "names a container" "$WORK/ai8" && ! grep -q "^\[instance" "$P/.iris-agentic-dev.toml"'
fresh instc
"$B" write "${EX[@]}" --pack interop --source-control server --provider CCR >/dev/null 2>&1
mkdir -p "$P/two"
"$B" add-instance --name two --host two.example --web-port 1 --namespace TWO --source-control ccr --source-dir two --first-name one >/dev/null 2>&1
check "every instance under CCR: the interop skills see ccr" 'S ".env.IRIS_INTEROP_SCM == \"ccr\"" && grep -qx ccr "$P/.claude/iis-scm"'

echo "== migrate an iris-legacy 0.9 project"
fresh migrate
mkdir -p "$P/.claude/iris-legacy-conflicts/yours"
echo '{"docs": {"OMUTL.mac": {"ts": "x"}}}' >"$P/.claude/iris-legacy-sync.json"
jq -n '{ sourceDirs: ["src"], environment: "existing", sourceControl: "ccr", tests: {package: "OM.Test"},
         errors: {trap: "ERR^OMUTL", log: "^ERRORS"}, lint: {ascot: true, smells: true}, toolset: "routines",
         sync: {match: ["OM*"]} }' >"$P/.claude/iris-legacy.json"
jq -n '{ extraKnownMarketplaces: {"iris-legacy-kit": {source: {source: "github", repo: "intersystems-ib/iris-legacy-kit"}}},
         enabledPlugins: {"iris-legacy@iris-legacy-kit": true, "other@elsewhere": true},
         env: {IRIS_INTEROP_SCM: "ccr"},
         permissions: {allow: ["mcp__plugin_iris-legacy_iris__iris_search", "Bash(make:*)"], deny: ["mcp__iris-agentic-dev"]} }' >"$P/.claude/settings.json"
check "detect: a legacy project" '[[ $("$B" detect | jq .legacyProject) == true ]]'
"$B" write "${EX[@]}" --pack legacy --source-control server >"$WORK/g0" 2>&1; rc=$?
check "write refuses a legacy project, pointing at migrate" '[[ $rc != 0 ]] && grep -q "run '"'"'bootstrap.sh migrate'"'"'" "$WORK/g0" && [[ ! -e "$P/.claude/iris-dev.json" ]]'
"$B" migrate >"$WORK/g1" 2>&1; rc=$?
check "migrate succeeds" '[[ $rc == 0 ]] && grep -q "Migrated from iris-legacy 0.x" "$WORK/g1"'
check "runtime config: ccr became server with provider CCR, legacy pack, upload-on-save, toolset routines left to the packs" 'C ".sourceControl == \"server\" and .provider == \"CCR\" and .layout == \"separate\" and .packs == [\"legacy\"] and .uploadOnSave == true and .sourceDirs == [\"src\"] and .sync.match == [\"OM*\"] and (has(\"toolset\") | not)"'
check "legacy config keeps only tests, errors and lint" '[[ $(jq -c "keys" "$P/.claude/iris-legacy.json") == "[\"errors\",\"lint\",\"tests\"]" ]]'
check "sync store and conflicts moved" '[[ -f "$P/.claude/iris-dev-sync.json" && ! -e "$P/.claude/iris-legacy-sync.json" && -d "$P/.claude/iris-dev-conflicts/yours" && ! -e "$P/.claude/iris-legacy-conflicts" ]]'
check "settings: new marketplace and plugins, the old ones gone, others kept" 'S "(.extraKnownMarketplaces | has(\"iris-legacy-kit\") | not) and .extraKnownMarketplaces[\"intersystems-ib\"] and .enabledPlugins[\"iris-dev@intersystems-ib\"] and .enabledPlugins[\"iris-legacy@intersystems-ib\"] and (.enabledPlugins | has(\"iris-legacy@iris-legacy-kit\") | not) and .enabledPlugins[\"other@elsewhere\"]"'
check "settings: tool names renamed, own rules kept" 'S "(.permissions.allow | index(\"mcp__plugin_iris-dev_iris__iris_search\")) and (.permissions.allow | index(\"Bash(make:*)\"))" && ! grep -q plugin_iris-legacy "$P/.claude/settings.json"'
check "settings: IRIS_INTEROP_SCM kept" 'S ".env.IRIS_INTEROP_SCM == \"ccr\""'
check "gitignore: the new state paths" 'grep -qxF ".claude/iris-dev-sync.json" "$P/.gitignore" && grep -qxF ".claude/iris-dev-conflicts/" "$P/.gitignore"'
"$B" migrate >"$WORK/g2" 2>&1; rc=$?
check "migrate twice: refused, nothing changed" '[[ $rc != 0 ]] && grep -q "already migrated" "$WORK/g2"'
check "detect: no longer a legacy project" '[[ $("$B" detect | jq .legacyProject) == false ]]'
fresh migrate-client
mkdir -p "$P/.claude"
jq -n '{ sourceDirs: ["src"], environment: "docker", container: "oms-iris", tests: {package: "OM.Test"} }' >"$P/.claude/iris-legacy.json"
"$B" migrate >/dev/null 2>&1
check "a docker project without sourceControl: client, no layout, container kept" 'C ".sourceControl == \"client\" and (has(\"layout\") | not) and (has(\"provider\") | not) and .container == \"oms-iris\" and .environment == \"docker\""'
fresh migrate-none
mkdir -p "$P/.claude"
echo '{"lint": {"ascot": true}}' >"$P/.claude/iris-legacy.json"
"$B" migrate >"$WORK/g3" 2>&1; rc=$?
check "a legacy config with no runtime keys: nothing to migrate" '[[ $rc != 0 ]] && grep -q "no runtime settings" "$WORK/g3" && [[ ! -e "$P/.claude/iris-dev.json" ]]'

echo "== migrate: the 0.x toolset"
for ts in 'interop,routines' 'baseline'; do
  fresh "mig-$ts"
  mkdir -p "$P/.claude"
  jq -n --arg t "$ts" '{sourceDirs: ["src"], toolset: $t}' >"$P/.claude/iris-legacy.json"
  "$B" migrate >/dev/null 2>&1
  case $ts in
    interop,routines) check "interop,routines becomes both packs, no toolset" 'C ".packs == [\"legacy\", \"interop\"] and (has(\"toolset\") | not)"' ;;
    baseline) check "another toolset is kept, legacy pack" 'C ".packs == [\"legacy\"] and .toolset == \"baseline\""' ;;
  esac
done

echo "== prove (live IRIS, only when asked)"
if [[ -n "${IRIS_DEV_TEST_LIVE:-}" ]]; then
  LH=${IRIS_DEV_TEST_LIVE%%:*}; rest=${IRIS_DEV_TEST_LIVE#*:}; LP=${rest%%/*}; LNS=${rest#*/}
  fresh live
  "$B" write --mode existing --pack legacy --source-control client --host "$LH" --web-port "$LP" --namespace "$LNS" --not-production >/dev/null 2>&1
  "$B" prove >"$WORK/p1" 2>&1; rc=$?
  sed 's/^/    prove: /' "$WORK/p1"
  check "prove passes" '[[ $rc == 0 ]] && grep -q "TESTS: 0 failed" "$WORK/p1"'
  check "no probe file left" '[[ -z "$(ls "$P/src/rtn" | grep ZZIRISDEV)" ]]'
  IRIS_PASSWORD=wrong-password "$B" prove >"$WORK/p2" 2>&1; rc=$?
  check "a wrong password is reported, not hidden" '[[ $rc != 0 ]] && grep -q "401" "$WORK/p2"'
else
  skip "prove (set IRIS_DEV_TEST_LIVE=host:webport/NAMESPACE and IRIS_USERNAME, IRIS_PASSWORD)"
fi

echo "TESTS: $checks checks, $fails failed, $skips skipped"
exit $((fails > 0))
