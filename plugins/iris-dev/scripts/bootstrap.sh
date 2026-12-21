#!/usr/bin/env bash
# Connect a project to its IRIS instance for Claude Code: the steps of /iris-dev:bootstrap.
# Every step works on the project root ($CLAUDE_PROJECT_DIR, else the current directory) and
# never commits anything.
#
#   bootstrap.sh detect
#       What is there: ObjectScript files and where, test classes, git or an SVN working copy,
#       existing Claude and IRIS config (an iris-legacy 0.x project among them), IRIS MCP servers
#       registered elsewhere, free ports. JSON on stdout; changes nothing.
#   bootstrap.sh write --mode docker|existing --pack legacy|interop [options]
#       Write the connection file, the runtime config, the CLAUDE.md block, .claude/settings.json
#       and .gitignore lines; in docker mode also the stack (compose file, image, gateway,
#       scripts/). Existing files are kept (CLAUDE.md gets its block replaced, settings.json is
#       merged).
#         --pack P              repeatable, at least one: the skill packs the project uses,
#                               legacy (routines and globals) and interop (productions). legacy
#                               turns on upload-on-save; interop-only projects save with iris_doc
#         --namespace NS        required for existing; docker default: from the project name
#         --host HOST           existing only (required)
#         --web-port PORT       existing: required; docker: default the first free 46080+100k
#         --web-prefix PREFIX   existing: when Atelier is at /PREFIX/api/atelier/
#         --scheme http|https   existing: default http
#         --source-dir DIR      repeatable; default: the directories detect found
#         --test-package PKG    default: the package of the test classes detect found
#         --name NAME           docker: compose project and container prefix; default: the folder name
#         --iris-tag TAG        docker: IRIS image tag; default 2026.2
#         --publish DIR=CMD     repeatable: after an edit under DIR, run CMD from the project root
#         --not-production      the namespace or host only looks like production (e.g. PRODUCTS):
#                               pass it only after the user has confirmed that
#         --source-control M    where source control lives; required for existing, docker is client:
#                                 client  git on the developer's machine, the files are the truth
#                                 server  source-control hooks in IRIS (CCR, an SVN class, other);
#                                         IRIS is the truth
#                                 none    no source control; IRIS is the truth, and the local copy
#                                         is versioned with git as its history
#                               (ccr is read as server with --provider CCR)
#         --provider CLASS      server: the namespace's source-control class, as scm-class reads it
#         --layout L            server: separate (default; this project keeps a local copy, out of
#                               git) or inside (this project is the IRIS-side working copy: its code
#                               files are denied to Edit and Write, no local copy)
#         --working-copy DIR    server, separate layout: the IRIS-side working copy, added
#                               read-only (Read allowed, Edit and Write denied)
#         --sync-match GLOB     server/none, repeatable: the IRIS documents the copy holds,
#         --sync-exclude GLOB   e.g. 'APP*.mac', 'App.*.cls'; default: all of the namespace's own
#   bootstrap.sh migrate
#       An iris-legacy 0.x project: split .claude/iris-legacy.json into the runtime config and the
#       legacy settings, move the sync store and conflicts folder, point .claude/settings.json at
#       the intersystems-ib marketplace and iris-dev's tool names. Prints what it changed.
#   bootstrap.sh scm-class CLASS
#       The source-control mode a namespace's source-control class suggests (the class comes from
#       ##class(%Studio.SourceControl.Interface).SourceControlClassGet(), read with iris_execute):
#       JSON {class, suggests, provider, why}. Changes nothing.
#   bootstrap.sh sync [--check]
#       server, none: take the local copy from IRIS (scripts/sync.sh).
#   bootstrap.sh prove
#       Tools installed, Atelier REST and the namespace answer; with upload-on-save, a probe routine
#       compiles through the edit hook and a broken one comes back as a hook error, and the probe
#       is deleted again. Under source control in IRIS (server) no probe is written: the
#       namespace's hooks would record it.
set -uo pipefail
. "$(dirname "$0")/common.sh"
TPL="$KIT/templates"
MARKETPLACE=intersystems-ib
MODE_ARG="${1:-}"; shift || true

die() { echo "bootstrap: $*" >&2; exit 1; }
say() { echo "bootstrap: $*"; }

# ---------------------------------------------------------------------------------------------
# File discovery. Paths are relative to ROOT; tool, VCS, dependency and stack folders are skipped.
list_files() {
  (cd "$ROOT" && find . \( -name .git -o -name .svn -o -name node_modules -o -name .claude -o -name docker \
     -o -name .venv -o -name .tools -o -name .test-data \) -prune -o -type f -print 2>/dev/null) | sed 's#^\./##'
}

first_code_line() { awk 'NF { print; exit }' "$ROOT/$1" 2>/dev/null; }

has_header() {  # routine file starts with "ROUTINE NAME"
  first_code_line "$1" | grep -qiE '^ROUTINE[[:space:]]+[%A-Za-z0-9.]+'
}

# iris_servers WHERE < JSON with .mcpServers: one JSON object per IRIS MCP server, with the
# connection its environment names. Passwords are never read out.
iris_servers() {
  jq -c --arg w "$1" '.mcpServers // {} | to_entries[]
    | select(((.value.command // "") + " " + ((.value.args // []) | join(" "))) | test("iris"; "i"))
    | {name: .key, scope: $w,
       env: ((.value.env // {}) | with_entries(select(.key | test("^IRIS_(HOST|WEB_PORT|PORT|NAMESPACE|SCHEME|WEB_PREFIX|USERNAME|TOOLSET|INTEROP_SCM)$"))))}' 2>/dev/null
}

other_servers() {  # the IRIS MCP servers registered outside this plugin, as JSON lines
  local cc="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
  [[ -f "$ROOT/.mcp.json" ]] && iris_servers .mcp.json <"$ROOT/.mcp.json"
  [[ -f "$cc" ]] && iris_servers "user scope" <"$cc"
  [[ -f "$cc" ]] && jq --arg r "$ROOT" '.projects[$r] // {}' "$cc" 2>/dev/null | iris_servers "local scope"
  return 0
}

# ---------------------------------------------------------------------------------------------
detect() {
  local all f ext mac="" cls="" headerless=""
  all=$(list_files)
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    ext=$(tr '[:upper:]' '[:lower:]' <<<"${f##*.}")
    case "$ext" in
      mac|int|inc) if has_header "$f"; then mac+="$f"$'\n'; else headerless+="$f"$'\n'; fi ;;
      rtn|m) headerless+="$f"$'\n' ;;
      cls) cls+="$f"$'\n' ;;
    esac
  done <<<"$all"

  # Source directories: the top-level folders that hold ObjectScript in a form the hooks take.
  local dirs
  dirs=$(printf '%s%s' "$mac" "$cls" | awk -F/ 'NF > 1 { print $1 }' | sort -u)

  # Test classes (%UnitTest.TestCase or TestProduction) and their common package.
  local tests="" pkg=""
  if [[ -n "$cls" ]]; then
    tests=$(while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      grep -qiE '^Class[[:space:]]+[%A-Za-z0-9.]+[[:space:]]+Extends[[:space:](]+[^{]*%UnitTest\.(TestCase|TestProduction)' "$ROOT/$f" &&
        sed -nE 's/^Class[[:space:]]+([%A-Za-z0-9.]+).*/\1/p' "$ROOT/$f" | head -1
    done <<<"$cls")
    pkg=$(awk 'NF { n = split($0, p, "."); if (!seen++) { m = n - 1; for (i = 1; i <= m; i++) c[i] = p[i] }
                    else { k = 0; for (i = 1; i <= m && i < n; i++) { if (c[i] != p[i]) break; k = i } m = k } }
               END { s = ""; for (i = 1; i <= m; i++) s = s (i > 1 ? "." : "") c[i]; print s }' <<<"$tests")
  fi

  local ex=()
  for f in CLAUDE.md .iris-agentic-dev.toml .claude/iris-dev.json .claude/iris-legacy.json .claude/iis-scm \
           .claude/settings.json .mcp.json docker-compose.yml; do
    [[ -e "$ROOT/$f" ]] && ex+=("$f")
  done
  local legacy0=false
  [[ -f "$LEGACY_CONF" && ! -f "$CONF" ]] && jq -e '.sourceDirs' "$LEGACY_CONF" >/dev/null 2>&1 && legacy0=true

  jq -n \
    --arg root "$ROOT" \
    --argjson git "$(git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 && echo true || echo false)" \
    --argjson svn "$([[ -d "$ROOT/.svn" ]] && echo true || echo false)" \
    --arg name "$(project_name)" \
    --arg dirs "$dirs" --arg mac "$mac" --arg cls "$cls" --arg headerless "$headerless" \
    --arg tests "$tests" --arg pkg "$pkg" \
    --arg existing "$(printf '%s\n' ${ex[@]+"${ex[@]}"})" --argjson legacy0 "$legacy0" \
    --argjson servers "$(other_servers | jq -sc .)" \
    --arg ports "$(free_ports)" '
    def lines: split("\n") | map(select(length > 0));
    {
      root: $root, git: $git, svn: $svn, name: $name,
      sourceDirs: ($dirs | lines),
      files: { routines: ($mac | lines | length), classes: ($cls | lines | length) },
      headerless: ($headerless | lines),
      tests: { classes: ($tests | lines), package: $pkg },
      existing: ($existing | lines),
      legacyProject: $legacy0,
      otherServers: $servers,
      dockerPorts: ($ports | split(" ") | {web: (.[0] | tonumber? // null), superserver: (.[1] | tonumber? // null)})
    }'
}

project_name() {  # a compose-safe name from the folder name
  basename "$ROOT" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-30
}

port_free() { ! (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

free_ports() {  # the first pair 46080+100k / 46972+100k with both ports free
  local k w s
  for k in $(seq 0 20); do
    w=$((46080 + 100 * k)); s=$((46972 + 100 * k))
    port_free "$w" && port_free "$s" && { echo "$w $s"; return; }
  done
}

looks_like_production() { grep -qiE 'pro?d|(^|[^a-z])live([^a-z]|$)|^%sys$' <<<"$1"; }

# render SRC DEST TAGS: copy a template, substituting the tokens and keeping only the sections
# whose tag is in TAGS, a space-separated list. Sections nest: a line is kept only when every
# section around it is (<!--upload--><!--mirror-->...<!--/mirror--><!--/upload-->).
render() {
  local src=$1 dest=$2 tags=$3
  awk -v tags=" $tags " '
    /^<!--[a-z]+-->$/ { t = substr($0, 5, length($0) - 7); n++; k[n] = index(tags, " " t " ") > 0; if (!k[n]) off++; next }
    /^<!--\/[a-z]+-->$/ { if (n > 0) { if (!k[n]) off--; n-- } next }
    off == 0' "$src" |
  sed -e "s|__NAME__|$NAME|g" -e "s|__NS__|$NS|g" -e "s|__WEB_PORT__|$WEB_PORT|g" \
      -e "s|__SS_PORT__|$SS_PORT|g" -e "s|__IRIS_TAG__|$IRIS_TAG|g" -e "s|__HOST__|$HOST|g" \
      -e "s|__TEST_PACKAGE__|$TEST_PKG|g" -e "s|__SRC_DIRS__|$SRC_LIST|g" \
      -e "s|__SCM__|$SCM|g" -e "s|__PROVIDER__|$PROVIDER_TEXT|g" >"$dest"
}

wrote=() kept=()
put() {  # put TEMPLATE DEST [TAGS]: render unless DEST exists
  local dest="$ROOT/$2"
  if [[ -e "$dest" ]]; then kept+=("$2"); return; fi
  mkdir -p "$(dirname "$dest")"
  render "$1" "$dest" "${3:-$TAGS}"
  [[ -x "$1" ]] && chmod +x "$dest"
  wrote+=("$2")
}

# iis_scm_value MODE PROVIDER: what .claude/iis-scm and IRIS_INTEROP_SCM say, for the interop
# skills' hooks. Only the two values iris-interop-skills 1.x knows: ccr for server mode under CCR,
# files for everything else. 1.x reports any other value at every session start as a mistyped
# mode, so server and none are written as files, which keeps its write gates on (stricter than
# needed, never looser). The MCP server is not affected: mcp.py passes it the mode from
# .claude/iris-dev.json. A pack that needs the three modes reads sourceControl from that file.
iis_scm_value() {
  case "$1:$2" in
    server:CCR) echo ccr ;;
    *) echo files ;;
  esac
}

# settings_merge FILE JQ_FILTER [JQ_ARGS...]: apply a filter to a settings file, creating it
settings_merge() {
  local s=$1; shift
  [[ -f "$s" ]] || echo '{}' >"$s"
  jq "$@" "$s" >"$s.tmp" && mv "$s.tmp" "$s"
}

# The permission rules that hide another IRIS server's tools: a deny rule without a tool name
# hides all of that server's tools, and it reaches teammates through git.
DENIED_SERVERS='["iris-interop-dev", "iris-agentic-dev"]'

# ---------------------------------------------------------------------------------------------
write() {
  MODE="" NS="" HOST="" WEB_PORT="" SS_PORT="" PREFIX="" SCHEME="http" TEST_PKG="" NAME="" IRIS_TAG="2026.2"
  SCM="" PROVIDER="" LAYOUT="" WC=""
  local dirs=() notprod=false pubs=() smatch=() sexclude=() packs=()
  while (($#)); do
    case "$1" in
      --not-production) notprod=true; shift; continue ;;
      --mode) MODE=$2 ;;
      --pack) packs+=("$2") ;;
      --namespace) NS=$2 ;;
      --host) HOST=$2 ;;
      --web-port) WEB_PORT=$2 ;;
      --web-prefix) PREFIX=$2 ;;
      --scheme) SCHEME=$2 ;;
      --source-dir) dirs+=("${2%/}") ;;
      --test-package) TEST_PKG=$2 ;;
      --name) NAME=$2 ;;
      --iris-tag) IRIS_TAG=$2 ;;
      --publish) [[ "$2" =~ ^[A-Za-z0-9._/-]+=.+$ ]] || die "--publish DIR=COMMAND"; pubs+=("$2") ;;
      --source-control) SCM=$2 ;;
      --provider) PROVIDER=$2 ;;
      --layout) LAYOUT=$2 ;;
      --working-copy) WC=$2 ;;
      --sync-match) smatch+=("$2") ;;
      --sync-exclude) sexclude+=("$2") ;;
      *) die "unknown option $1" ;;
    esac
    shift 2 || die "$1 needs a value"
  done
  [[ -f "$LEGACY_CONF" && ! -f "$CONF" ]] && jq -e '.sourceDirs' "$LEGACY_CONF" >/dev/null 2>&1 &&
    die "this is an iris-legacy 0.x project (.claude/iris-legacy.json holds its runtime settings): run 'bootstrap.sh migrate' instead of write"
  git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || [[ -d "$ROOT/.svn" ]] ||
    die "$ROOT is under neither git nor SVN. Put it under version control first, so every change Claude makes can be reviewed and undone."

  # The packs decide the edit loop: legacy uploads each saved file; interop saves with iris_doc.
  ((${#packs[@]})) || die "--pack legacy|interop (repeatable): ask the user which skill packs the project uses"
  local p upload=false
  for p in "${packs[@]}"; do
    case "$p" in legacy) upload=true ;; interop) ;; *) die "--pack $p: legacy or interop" ;; esac
  done

  # Where source control lives decides what the files are. Docker is one developer's instance,
  # with the code in git: client. On an existing instance only the user knows, so it is asked.
  [[ $SCM == ccr ]] && { SCM=server; PROVIDER=${PROVIDER:-CCR}; }
  [[ $SCM == files ]] && SCM=client
  [[ $PROVIDER == %Studio.SourceControl.ISC ]] && PROVIDER=CCR
  case "$MODE:$SCM" in
    docker: | docker:client) SCM=client ;;
    docker:*) die "--source-control $SCM: a Docker instance is the developer's own, with the code in git; it is client" ;;
    existing:client | existing:server | existing:none) ;;
    existing:) die "existing mode needs --source-control client|server|none: ask the user where source control lives (see the bootstrap skill, step 3)" ;;
    existing:*) die "--source-control $SCM: client, server or none" ;;
  esac
  [[ -z "$PROVIDER" || $SCM == server ]] || die "--provider is for server mode"
  case "$SCM:$LAYOUT" in
    server:) LAYOUT=separate ;;
    server:separate | server:inside) ;;
    server:*) die "--layout $LAYOUT: separate or inside" ;;
    *:) ;;
    *) die "--layout is for server mode" ;;
  esac
  [[ -z "$WC" || $LAYOUT == separate ]] || die "--working-copy is for server mode with the separate layout"
  if [[ -n "$WC" ]]; then
    [[ -d "$WC" ]] || die "--working-copy $WC: not a folder"
    WC=$(cd "$WC" && pwd -P)
    case "$WC/" in "$ROOT/"*) die "--working-copy $WC is inside this project: use --layout inside instead" ;; esac
  fi
  local truth=false mirror=false
  [[ $SCM == server || $SCM == none ]] && truth=true
  $truth && [[ $LAYOUT != inside ]] && mirror=true
  ((${#smatch[@]} + ${#sexclude[@]} == 0)) || $mirror || die "--sync-match and --sync-exclude are for a local copy of IRIS (server with the separate layout, none)"
  for x in ${smatch[@]+"${smatch[@]}"} ${sexclude[@]+"${sexclude[@]}"}; do
    [[ "$x" =~ ^[%A-Za-z0-9.*?_-]+$ ]] || die "sync pattern '$x': document names, * and ? only"
  done

  local d; d=$(detect)
  if [[ $LAYOUT == inside ]]; then
    # No local copy: the folder IS the working copy, and the edit loop has nothing to do.
    ((${#dirs[@]} == 0)) || die "--source-dir: the inside layout keeps no local copy, the code files here are the working copy's"
    $upload && say "note: upload-on-save stays off in the inside layout; code changes go through the MCP"
    upload=false
  else
    ((${#dirs[@]})) || while IFS= read -r x; do [[ -n "$x" ]] && dirs+=("$x"); done < <(jq -r '.sourceDirs[]' <<<"$d")
    # With IRIS as the truth the code may not be in the repository yet: bootstrap.sh sync takes it.
    ((${#dirs[@]})) || ! $truth || dirs=(src)
    ((${#dirs[@]})) || die "no source directory: no ObjectScript with headers in a folder. Pass --source-dir (or, for routines without a header, run /iris-legacy:init first)."
    for x in "${dirs[@]}"; do
      [[ "$x" != . && "$x" != /* && "$x" != *..* && "$x" =~ ^[A-Za-z0-9._/-]+$ ]] || die "--source-dir $x: not a folder inside the project"
      if [[ ! -d "$ROOT/$x" ]]; then
        $truth || die "--source-dir $x: not a folder inside the project"
        mkdir -p "$ROOT/$x"
      fi
    done
  fi
  [[ -n "$NAME" ]] || NAME=$(jq -r .name <<<"$d")
  [[ -n "$TEST_PKG" ]] || TEST_PKG=$(jq -r '.tests.package' <<<"$d")

  case "$MODE" in
    docker)
      [[ -n "$NS" ]] || NS=$(tr 'a-z-' 'A-Z_' <<<"$NAME" | tr -cd 'A-Z0-9_' | cut -c1-20)
      if [[ -z "$WEB_PORT" ]]; then read -r WEB_PORT SS_PORT <<<"$(jq -r '"\(.dockerPorts.web) \(.dockerPorts.superserver)"' <<<"$d")"; fi
      [[ -n "$SS_PORT" && "$SS_PORT" != null ]] || SS_PORT=$((WEB_PORT + 892))
      HOST=localhost ;;
    existing)
      [[ -n "$NS" && -n "$HOST" && -n "$WEB_PORT" ]] || die "existing mode needs --namespace, --host and --web-port" ;;
    *) die "--mode docker|existing" ;;
  esac
  # A package name is letters and digits: a namespace such as APP_DEV gives APPDEV.Test.
  [[ -n "$TEST_PKG" ]] || TEST_PKG="$(tr -cd 'A-Za-z0-9' <<<"$NS").Test"

  if ! $notprod && { looks_like_production "$NS" || looks_like_production "$HOST"; }; then
    die "'$NS' on '$HOST' looks like production. iris-dev writes into the namespace it is given: point it at a development namespace (or, if the user confirms it is not production, pass --not-production)."
  fi
  # Validate everything that goes into files, so substitution is safe and nothing odd is written.
  [[ "$NS" =~ ^[A-Za-z][A-Za-z0-9_-]{0,63}$ ]] || die "namespace '$NS': letters, digits, - and _ only"
  [[ "$NAME" =~ ^[a-z0-9][a-z0-9-]{0,29}$ ]] || die "name '$NAME': lower-case letters, digits and - only"
  [[ "$WEB_PORT" =~ ^[0-9]{1,5}$ && "$SS_PORT$MODE" =~ ^([0-9]{1,5}docker|existing)$ ]] || die "ports must be numbers"
  [[ "$HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die "host '$HOST': a host name or address"
  [[ "$PREFIX" =~ ^[A-Za-z0-9_/-]*$ && "$SCHEME" =~ ^https?$ ]] || die "bad --web-prefix or --scheme"
  [[ "$TEST_PKG" =~ ^[%A-Za-z][A-Za-z0-9.]*$ ]] || die "test package '$TEST_PKG'"
  [[ "$IRIS_TAG" =~ ^[A-Za-z0-9._-]+$ ]] || die "iris tag '$IRIS_TAG'"
  [[ "$PROVIDER" =~ ^[%A-Za-z0-9.]*$ ]] || die "provider '$PROVIDER': a class name"
  if ((${#dirs[@]})); then SRC_LIST=$(printf '`%s/`, ' "${dirs[@]}"); SRC_LIST=${SRC_LIST%, }; else SRC_LIST="(none)"; fi
  PROVIDER_TEXT=${PROVIDER:-the namespace\'s source-control class}
  [[ $PROVIDER == CCR ]] && PROVIDER_TEXT="CCR's UI"

  TAGS="$MODE $SCM"
  $truth && TAGS+=" iristruth"
  $mirror && TAGS+=" mirror"
  [[ $LAYOUT == inside ]] && TAGS+=" inside"
  [[ $SCM == client && $MODE == existing ]] && TAGS+=" sharedclient"
  [[ $PROVIDER == CCR ]] && TAGS+=" ccr"
  if $upload; then TAGS+=" upload"; else TAGS+=" noupload"; fi

  # The connection file. Docker: the dev stack's fixed credentials. Existing: none in the file.
  if [[ -e "$ROOT/.iris-agentic-dev.toml" ]]; then kept+=(.iris-agentic-dev.toml); else
    {
      echo "# Where iris-dev's MCP server and edit hooks connect. Written by /iris-dev:bootstrap."
      echo "# This file wins over IRIS_* environment variables for the keys it sets."
      echo "host = \"$HOST\""
      echo "web_port = $WEB_PORT"
      [[ -n "$PREFIX" ]] && echo "web_prefix = \"$PREFIX\""
      [[ "$SCHEME" != http ]] && echo "scheme = \"$SCHEME\""
      echo "namespace = \"$NS\""
      if [[ $MODE == docker ]]; then
        echo "# Dev-only credentials of the local Docker stack."
        echo "username = \"_SYSTEM\""
        echo "password = \"SYS\""
        echo "container = \"$NAME-iris\""
      else
        echo "# No credentials here: each developer sets IRIS_USERNAME and IRIS_PASSWORD in"
        echo "# .claude/settings.local.json (gitignored). Without IRIS_PASSWORD, iris-interop-dev"
        echo "# falls back to a default password, so bootstrap.sh prove refuses to run without it."
      fi
    } >"$ROOT/.iris-agentic-dev.toml"
    wrote+=(.iris-agentic-dev.toml)
  fi

  # The runtime config.
  if [[ -e "$CONF" ]]; then kept+=(.claude/iris-dev.json); else
    mkdir -p "$ROOT/.claude"
    local pubjson syncjson
    pubjson=$(printf '%s\n' ${pubs[@]+"${pubs[@]}"} | jq -Rn '[inputs | select(length > 0) | capture("^(?<dir>[^=]+)=(?<command>.+)$")]')
    syncjson=$(jq -n --args '$ARGS.positional' -- ${smatch[@]+"${smatch[@]}"} | jq -c --argjson x "$(jq -n --args '$ARGS.positional' -- ${sexclude[@]+"${sexclude[@]}"})" \
      '{match: ., exclude: $x} | with_entries(select(.value != []))')
    jq -n --args --arg mode "$MODE" --arg pkg "$TEST_PKG" --arg c "$NAME-iris" --argjson pub "$pubjson" \
      --arg scm "$SCM" --arg provider "$PROVIDER" --arg layout "$LAYOUT" --arg wc "${WC:+$(npath "$WC")}" --argjson sync "$syncjson" \
      --argjson packs "$(jq -nc --args '$ARGS.positional' -- "${packs[@]}")" --argjson upload "$upload" '{
        sourceDirs: $ARGS.positional,
        environment: $mode,
        sourceControl: $scm,
        packs: ($packs | unique),
        uploadOnSave: $upload,
        tests: { package: $pkg }
      } + (if $provider == "" then {} else { provider: $provider } end)
        + (if $layout == "" then {} else { layout: $layout } end)
        + (if $wc == "" then {} else { workingCopy: $wc } end)
        + (if $pub == [] then {} else { publish: $pub } end)
        + (if $sync == {} then {} else { sync: $sync } end)
        + (if $mode == "docker" then { container: $c } else {} end)' ${dirs[@]+"${dirs[@]}"} >"$CONF"
    wrote+=(.claude/iris-dev.json)
  fi

  # CLAUDE.md: replace the iris-dev block, or append it; create the file when there is none.
  local block; block=$(mktemp); render "$TPL/CLAUDE-block.md" "$block" "$TAGS"
  if [[ -f "$ROOT/CLAUDE.md" ]] && grep -q '^<!-- iris-dev:begin' "$ROOT/CLAUDE.md"; then
    awk -v b="$block" '/^<!-- iris-dev:begin/ { while ((getline l < b) > 0) print l; skip = 1; next }
                       /^<!-- iris-dev:end -->/ { skip = 0; next } !skip' "$ROOT/CLAUDE.md" >"$ROOT/CLAUDE.md.tmp" &&
      mv "$ROOT/CLAUDE.md.tmp" "$ROOT/CLAUDE.md"
    wrote+=("CLAUDE.md (iris-dev block replaced)")
  elif [[ -f "$ROOT/CLAUDE.md" ]]; then
    { echo; cat "$block"; } >>"$ROOT/CLAUDE.md"; wrote+=("CLAUDE.md (iris-dev block appended)")
  else
    { echo "# $NAME"; echo; echo "<!-- What the application does, for whoever works on it: fill in. -->"; echo; cat "$block"; } >"$ROOT/CLAUDE.md"
    wrote+=(CLAUDE.md)
  fi
  rm -f "$block"

  # .claude/settings.json: the marketplace and plugins for teammates, the permissions, and the
  # guard of the server-mode layout.
  local repo s="$ROOT/.claude/settings.json" plugins
  repo=$(jq -r '.repository' "$KIT/.claude-plugin/plugin.json" | sed -E 's#^https://github.com/##; s#\.git$##')
  plugins=$(jq -nc --args '["iris-dev"] + ($ARGS.positional | map(if . == "legacy" then "iris-legacy" else "iris-interop-skills" end))' -- "${packs[@]}")
  settings_merge "$s" --arg repo "$repo" --arg m "$MARKETPLACE" --argjson plugins "$plugins" \
    --slurpfile p "$TPL/permissions.json" --argjson denied "$DENIED_SERVERS" '
    .extraKnownMarketplaces[$m] = { source: { source: "github", repo: $repo } }
    | reduce $plugins[] as $x (.; .enabledPlugins["\($x)@\($m)"] = true)
    | .permissions.allow = (((.permissions.allow // []) + $p[0].allow) | unique)
    | .permissions.deny = (((.permissions.deny // []) + $p[0].deny + ($denied | map("mcp__" + .))) | unique)'
  if [[ $LAYOUT == inside ]]; then
    settings_merge "$s" '.permissions.deny = (((.permissions.deny // []) +
      (["cls", "mac", "int", "inc"] | map("Edit(./**/*." + . + ")", "Write(./**/*." + . + ")"))) | unique)'
  fi
  if [[ -n "$WC" ]]; then
    # An absolute path in a permission rule starts with //, then the path in rpath's form.
    local wcr; wcr="/$(rpath "$WC")"
    settings_merge "$s" --arg wc "$(npath "$WC")" --arg r "$wcr" '
      .permissions.additionalDirectories = (((.permissions.additionalDirectories // []) + [$wc]) | unique)
      | .permissions.deny = (((.permissions.deny // []) + ["Edit(\($r)/**)", "Write(\($r)/**)"]) | unique)'
  fi
  # The source-control mode for the interop skills' hooks (they read the environment, or this file
  # in a folder not yet trusted) and for any IRIS MCP server started outside iris-dev. iris-dev's
  # own server takes it from .claude/iris-dev.json.
  local v; v=$(iis_scm_value "$SCM" "$PROVIDER")
  if [[ $v == files ]]; then
    settings_merge "$s" 'del(.env.IRIS_INTEROP_SCM) | if .env == {} then del(.env) else . end'
    # files is the default: a file left from an earlier mode (ccr) would contradict it.
    [[ -e "$ROOT/.claude/iis-scm" ]] && rm -f "$ROOT/.claude/iis-scm" && wrote+=(".claude/iis-scm (removed: files is the default)")
  else
    settings_merge "$s" --arg v "$v" '.env.IRIS_INTEROP_SCM = $v'
    if [[ -e "$ROOT/.claude/iis-scm" ]] && [[ "$(grep -v '^#' "$ROOT/.claude/iis-scm" | tr -d '[:space:]')" == "$v" ]]; then
      kept+=(.claude/iis-scm)
    else
      printf '%s\n' "# Source control: $SCM${PROVIDER:+ ($PROVIDER)} (written by /iris-dev:bootstrap; read by iris-interop-dev and iris-interop-skills)" "$v" >"$ROOT/.claude/iis-scm"
      wrote+=(.claude/iis-scm)
    fi
  fi
  wrote+=(".claude/settings.json (merged)")

  # .gitignore lines. Under source control in IRIS (server) the local copy is IRIS's code, kept
  # out of git.
  local g="$ROOT/.gitignore" line added=0
  gitignore_lines() {
    cat "$TPL/gitignore"
    [[ $MODE == docker ]] && cat "$TPL/gitignore-docker"
    if [[ $SCM == server ]] && ((${#dirs[@]})); then printf '/%s/\n' "${dirs[@]}"; fi
    return 0
  }
  touch "$g"
  while IFS= read -r line; do
    [[ -n "$line" && "$line" != \#* ]] || continue
    grep -qxF "$line" "$g" && continue
    # The heading only once: a line that a later version adds goes at the end, without a second heading.
    [[ $added == 0 ]] && ! grep -qxF '# iris-dev' "$g" && printf '\n# iris-dev\n' >>"$g"
    echo "$line" >>"$g"; added=1
  done < <(gitignore_lines)
  [[ $added == 1 ]] && wrote+=(".gitignore (lines added)")
  local tracked=""
  if [[ $SCM == server ]] && ((${#dirs[@]})); then
    tracked=$(cd "$ROOT" && git ls-files -- "${dirs[@]}" 2>/dev/null | head -1)
  fi

  # The Docker stack.
  if [[ $MODE == docker ]]; then
    local t rel
    while IFS= read -r t; do
      rel=${t#"$TPL/docker/"}
      [[ "$rel" == env.example ]] && rel=.env.example
      put "$t" "$rel"
    done < <(find "$TPL/docker" -type f | sort)
  fi

  echo "Written:"; printf '  %s\n' "${wrote[@]}"
  ((${#kept[@]})) && { echo "Kept (already there, not changed):"; printf '  %s\n' "${kept[@]}"; }
  local name where
  while IFS=$'\t' read -r name where; do
    [[ -n "$name" ]] || continue
    if jq -e --arg n "$name" 'index($n)' <<<"$DENIED_SERVERS" >/dev/null; then
      echo "Note: the IRIS MCP server $name ($where) also starts here; the deny rule in .claude/settings.json hides its tools, so Claude sees only iris-dev's. Offer to remove it (claude mcp remove $name)."
    else
      echo "Note: the IRIS MCP server $name ($where) also starts here, and iris-dev provides one. Remove it, or add \"mcp__$name\" to permissions.deny in .claude/settings.json."
    fi
  done < <(other_servers | jq -r '"\(.name)\t\(.scope)"')
  [[ -n "$tracked" ]] && echo "Note: git already tracks files in $SRC_LIST, and with source control in IRIS the local copy stays out of git. Ask the user before untracking them (git rm -r --cached ...): .gitignore does not untrack them."
  $mirror && echo "With IRIS as the truth ($SCM): once connected, run bootstrap.sh sync to take the local copy from IRIS."
  [[ $SCM == none ]] && echo "Then propose a first commit of the copy (its baseline); the developer decides."
  local pk
  for pk in "${packs[@]}"; do
    [[ $pk == legacy ]] && echo "Next for the legacy pack: /iris-legacy:init (routine conversion, test and error settings, baseline)."
  done
  if [[ $MODE == existing ]]; then
    echo "Next: each developer sets IRIS_USERNAME and IRIS_PASSWORD in .claude/settings.local.json:"
    echo '  { "env": { "IRIS_USERNAME": "...", "IRIS_PASSWORD": "..." } }   (then restart Claude Code)'
  else
    echo "Next: scripts/up.sh (Docker must be running), then bootstrap.sh prove."
  fi
  echo "Nothing is committed: review with git status and git diff."
}

# ---------------------------------------------------------------------------------------------
# migrate: an iris-legacy 0.x project becomes an iris-dev project with the legacy pack.
migrate() {
  [[ -f "$LEGACY_CONF" ]] || die "no .claude/iris-legacy.json: nothing to migrate (use write)"
  [[ -f "$CONF" ]] && die ".claude/iris-dev.json exists: this project is already migrated"
  jq -e '.sourceDirs' "$LEGACY_CONF" >/dev/null 2>&1 || die ".claude/iris-legacy.json holds no runtime settings (no sourceDirs): nothing to migrate"
  local changed=()
  # The runtime keys move; ccr becomes server with provider CCR. What stays is the legacy pack's.
  # The 0.x toolset becomes packs where it names what packs give (routines: legacy; interop and
  # routines: both), so that a pack added later changes the profile; any other one is kept as is.
  jq '(.toolset // "routines" | split(",") | sort) as $ts
    | {
      sourceDirs, environment,
      sourceControl: ((.sourceControl // "client") | if . == "ccr" then "server" else . end),
      packs: (if $ts == ["interop", "routines"] then ["legacy", "interop"] else ["legacy"] end),
      uploadOnSave: true
    }
    + (if .sourceControl == "ccr" then { provider: "CCR" } else {} end)
    + (if (.sourceControl // "") == "server" or .sourceControl == "ccr" then { layout: "separate" } else {} end)
    + ({ tests, container, publish, sync } | with_entries(select(.value != null)))
    + (if $ts == ["routines"] or $ts == ["interop", "routines"] then {} else { toolset } end)' "$LEGACY_CONF" >"$CONF" ||
    { rm -f "$CONF"; die "could not read .claude/iris-legacy.json"; }
  changed+=(".claude/iris-dev.json (written from .claude/iris-legacy.json)")
  jq '{ tests, errors, lint } | with_entries(select(.value != null))' "$LEGACY_CONF" >"$LEGACY_CONF.tmp" &&
    mv "$LEGACY_CONF.tmp" "$LEGACY_CONF"
  changed+=(".claude/iris-legacy.json (runtime keys removed; tests, errors and lint kept)")

  # Per-developer state: gitignored, so each developer's next migrate moves their own.
  if [[ -f "$ROOT/.claude/iris-legacy-sync.json" && ! -e "$ROOT/$SYNC_STORE" ]]; then
    mv "$ROOT/.claude/iris-legacy-sync.json" "$ROOT/$SYNC_STORE"; changed+=("$SYNC_STORE (moved)")
  fi
  if [[ -d "$ROOT/.claude/iris-legacy-conflicts" && ! -e "$ROOT/$CONFLICTS" ]]; then
    mv "$ROOT/.claude/iris-legacy-conflicts" "$ROOT/$CONFLICTS"; changed+=("$CONFLICTS (moved)")
  fi

  # Settings: the new marketplace and plugins, the tool names of iris-dev's server.
  local s="$ROOT/.claude/settings.json" repo
  repo=$(jq -r '.repository' "$KIT/.claude-plugin/plugin.json" | sed -E 's#^https://github.com/##; s#\.git$##')
  if [[ -f "$s" ]]; then
    settings_merge "$s" --arg repo "$repo" --arg m "$MARKETPLACE" --slurpfile p "$TPL/permissions.json" '
      del(.extraKnownMarketplaces["iris-legacy-kit"])
      | (.extraKnownMarketplaces // {}) as $k | .extraKnownMarketplaces = ($k + { ($m): { source: { source: "github", repo: $repo } } })
      | del(.enabledPlugins["iris-legacy@iris-legacy-kit"])
      | .enabledPlugins["iris-dev@\($m)"] = true | .enabledPlugins["iris-legacy@\($m)"] = true
      | .permissions.allow = (((.permissions.allow // []) | map(sub("^mcp__plugin_iris-legacy_iris__"; "mcp__plugin_iris-dev_iris__"))) + $p[0].allow | unique)'
    changed+=(".claude/settings.json (marketplace $MARKETPLACE, plugins iris-dev and iris-legacy, tool names mcp__plugin_iris-dev_iris__*)")
  fi
  # .gitignore: the new state paths beside the old ones.
  local g="$ROOT/.gitignore" line added=0
  touch "$g"
  while IFS= read -r line; do
    [[ -n "$line" && "$line" != \#* ]] || continue
    grep -qxF "$line" "$g" && continue
    [[ $added == 0 ]] && ! grep -qxF '# iris-dev' "$g" && printf '\n# iris-dev\n' >>"$g"
    echo "$line" >>"$g"; added=1
  done <"$TPL/gitignore"
  [[ $added == 1 ]] && changed+=(".gitignore (iris-dev lines added)")

  echo "Migrated from iris-legacy 0.x:"; printf '  %s\n' "${changed[@]}"
  echo "Next: install iris-dev and iris-legacy from the $MARKETPLACE marketplace (each developer, once per clone),"
  echo "then run /iris-dev:bootstrap again to rewrite the CLAUDE.md blocks, and /iris-legacy:init for the legacy block."
  echo "Nothing is committed: review with git status and git diff."
}

# ---------------------------------------------------------------------------------------------
toml() { sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"?([^\"#]*[^\"#[:space:]])\"?.*/\1/p" "$ROOT/.iris-agentic-dev.toml" | head -1; }

prove() {
  local fails=0
  ok() { echo "PASS $1"; }
  no() { echo "FAIL $1"; fails=$((fails + 1)); }
  [[ -f "$ROOT/.iris-agentic-dev.toml" && -f "$CONF" ]] || die "run 'bootstrap.sh write' first"

  CLAUDE_PLUGIN_DATA="${CLAUDE_PLUGIN_DATA:-}" "$KIT/scripts/setup.sh" --check >/dev/null 2>&1 &&
    ok "tools installed" || { no "tools installed (run /iris-dev:setup)"; echo "TESTS: $fails failed"; return 1; }

  local host port ns user pass prefix scheme base
  host=$(toml host); port=$(toml web_port); ns=$(toml namespace); prefix=$(toml web_prefix); scheme=$(toml scheme)
  user=$(toml username); user=${user:-${IRIS_USERNAME:-}}
  pass=$(toml password); pass=${pass:-${IRIS_PASSWORD:-}}
  if [[ -z "$pass" || -z "$user" ]]; then
    no "credentials: set IRIS_USERNAME and IRIS_PASSWORD (in .claude/settings.local.json, then restart Claude Code); without them iris-interop-dev falls back to defaults"
    echo "TESTS: $fails failed"; return 1
  fi
  base="${scheme:-http}://$host:$port${prefix:+/$prefix}/api/atelier"
  # Credentials on stdin (curl -K -), never on the command line.
  cred() { local u=${user//\\/\\\\} p=${pass//\\/\\\\}; u=${u//\"/\\\"}; p=${p//\"/\\\"}; printf 'user = "%s:%s"\n' "$u" "$p"; }
  # One cookie jar, so these calls share one session, and the logout ends it on exit: each open
  # session holds a connection on the user's licence unit until it ends or times out. Both
  # parameters, because Caché reads only CacheLogout and keeps the session on IRISLogout alone.
  PROVE_JAR=$(mktemp) PROVE_BASE=$base PROBE_FILE=""
  trap 'grep -q CSPSESSIONID "$PROVE_JAR" && curl -s -o /dev/null --max-time 10 -b "$PROVE_JAR" "$PROVE_BASE/?IRISLogout=end&CacheLogout=end"; rm -f "$PROVE_JAR" "${PROBE_FILE:-}"' EXIT
  http() { cred | curl -s -o /dev/null -w '%{http_code}' --max-time 10 -b "$PROVE_JAR" -c "$PROVE_JAR" -K - "$@"; }

  local c
  c=$(http "$base/"); [[ $c == 200 ]] && ok "Atelier REST answers at $base" || no "Atelier REST at $base: HTTP $c (000: not reachable; 401: credentials; 404: no /api on that web server)"
  c=$(http "$base/v1/$ns/docnames/CLS"); [[ $c == 200 ]] && ok "namespace $ns" || no "namespace $ns: HTTP $c"
  [[ $fails == 0 ]] || { echo "TESTS: $fails failed"; return 1; }

  # Under source control in IRIS, the namespace's hooks would record a probe routine (CCR queues
  # it for a change request): check the listing the sync reads instead, and leave the edit loop to
  # the first real edit.
  local scm; scm=$(scm_mode)
  if [[ $scm == server ]]; then
    if [[ "$(conf .layout)" == inside ]]; then
      ok "no probe and no local copy (sourceControl server, inside layout: code changes go through the MCP)"
    elif "$KIT/scripts/sync.sh" --check >/dev/null 2>"$PROVE_JAR.err"; then
      ok "the namespace's documents can be listed for the local copy (sourceControl server: no probe is written, the namespace's hooks would record it)"
    else
      no "sync --check: $(tail -1 "$PROVE_JAR.err")"
    fi
    rm -f "$PROVE_JAR.err"
    echo "TESTS: $fails failed"
    [[ $fails == 0 ]]; return
  fi
  if ! upload_on_save; then
    ok "no edit-hook probe: upload-on-save is off (interop), so the agent saves with iris_doc and the MCP server checks each put"
    echo "TESTS: $fails failed"
    [[ $fails == 0 ]]; return
  fi

  # The probe goes through the plugin's edit hook exactly as Claude Code calls it.
  local dir name file payload out rc
  dir=$(source_dirs | head -1); name="ZZIRISDEVPROBE$$"; file="$ROOT/$dir/$name.mac"
  [[ -e "$file" ]] && die "$file exists"
  PROBE_FILE=$file
  payload=$(jq -nc --arg f "$file" --arg c "$ROOT" '{hook_event_name: "PostToolUse", tool_name: "Write", tool_input: {file_path: $f}, cwd: $c}')
  printf 'ROUTINE %s\n%s ; iris-dev probe, deleted again by bootstrap.sh prove\n quit\n' "$name" "$name" >"$file"
  out=$("$KIT/scripts/post-edit.sh" <<<"$payload" 2>&1); rc=$?
  [[ $rc == 0 && "$out" == *"no errors"* ]] && ok "a probe routine compiles through the edit hook" || no "probe compile: rc=$rc $out"
  printf 'ROUTINE %s\n%s ; iris-dev probe\n set x=(1\n quit\n' "$name" "$name" >"$file"
  out=$("$KIT/scripts/post-edit.sh" <<<"$payload" 2>&1); rc=$?
  [[ $rc == 2 && "$out" == *"$name"* ]] && ok "a compile error comes back as a hook error (exit 2)" || no "broken probe: rc=$rc $out"
  c=$(http -X DELETE "$base/v1/$ns/doc/$name.mac")
  [[ $c == 200 ]] && ok "probe deleted from $ns" || no "probe delete: HTTP $c (delete $name.mac by hand)"
  rm -f "$file"
  # The checked save recorded the probe in the sync store: forget it, or the next sync reports it
  # as deleted in IRIS.
  local st="$ROOT/$SYNC_STORE"
  [[ -f "$st" ]] && jq --arg k "$name.mac" 'del(.docs[$k])' "$st" >"$st.tmp" && mv "$st.tmp" "$st"
  echo "TESTS: $fails failed"
  [[ $fails == 0 ]]
}

# ---------------------------------------------------------------------------------------------
scm_class() {
  local c=${1:-}
  case "$c" in
    "") jq -n '{class: "", suggests: ["client", "none"], provider: "", why: "no source-control class in this namespace: either git on the developers'"'"' machines (client) or no source control at all (none). Ask where people edit today: in IRIS means none, local files they upload means client."}' ;;
    %Studio.SourceControl.ISC) jq -n --arg c "$c" '{class: $c, suggests: ["server"], provider: "CCR", why: "the namespace runs CCR'"'"'s source-control hooks"}' ;;
    *) jq -n --arg c "$c" '{class: $c, suggests: ["server"], provider: $c, why: "the namespace has source-control hooks (\($c)): every save goes through them"}' ;;
  esac
}

case "$MODE_ARG" in
  detect) detect ;;
  scm-class) scm_class "$@" ;;
  sync) exec "$KIT/scripts/sync.sh" "$@" ;;
  write) write "$@" ;;
  migrate) migrate ;;
  prove) prove ;;
  *) sed -n '2,60p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac
