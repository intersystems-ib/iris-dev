#!/usr/bin/env bash
# Install iris-dev's pinned tools into the plugin's data directory, each one checked against the
# sha256 in versions.json: iris-interop-dev (the MCP server, and the command the edit loop runs),
# and the jq and uv that the hooks and the MCP launcher run on (one already on the PATH comes first
# for the scripts). Nothing else is installed anywhere, except the Python uv downloads into its own
# directory when the machine has none. Idempotent, and safe when two sessions start at the same
# time.
#
#   setup.sh           install what is missing or at another version; one line per tool
#   setup.sh --check   install nothing; one line per tool; exit 1 if a tool is missing
#   setup.sh --hook    SessionStart hook: install what is missing, print one status line, exit 0
#
# The data directory is $CLAUDE_PLUGIN_DATA. Claude Code sets it for plugin hooks; pass it
# explicitly when running this by hand or from a skill.
#
# Layout: $CLAUDE_PLUGIN_DATA/bin/{iris-interop-dev,jq,uv} (.exe on Windows), downloads in dl/.
set -uo pipefail

MODE="${1:-install}"
case "$MODE" in install|--check|--hook) ;; *) echo "usage: $0 [--check|--hook]" >&2; exit 64 ;; esac
source "$(dirname "$0")/common.sh"
VERSIONS="$KIT/versions.json"
# jq first: the rest of this script reads versions.json with it.
TOOLS="jq uv iris-interop-dev"

# In hook mode a failure must not block the session: say what is wrong in one line and exit 0.
fail() {
  if [[ "$MODE" == --hook ]]; then
    echo "iris-dev: tools not ready ($1). Run /iris-dev:setup for details."
    exit 0
  fi
  echo "setup.sh: $1" >&2
  exit 1
}

[[ -n "${CLAUDE_PLUGIN_DATA:-}" ]] || fail "CLAUDE_PLUGIN_DATA is not set"
command -v curl >/dev/null || fail "curl is not installed"
# Without unzip, Windows has its own tar.exe, which reads zip files.
WINTAR="$(upath "${SYSTEMROOT:-C:/Windows}")/System32/tar.exe"
command -v unzip >/dev/null || [[ -n "$WINDOWS" && -x "$WINTAR" ]] || fail "unzip is not installed"
DATA="$CLAUDE_PLUGIN_DATA"
DL="$DATA/dl"
mkdir -p "$BIN" "$DL" || fail "cannot create $DATA"

os=$(uname -s | tr '[:upper:]' '[:lower:]')
[[ -n "$WINDOWS" ]] && os=windows
arch=$(uname -m)
PLATFORM="$os-$arch"

sha_ok() {  # sha_ok SUM FILE: a 64-digit SUM is a sha256, a 128-digit one a sha512
  local a=256
  [[ ${#1} == 128 ]] && a=512
  if command -v sha${a}sum >/dev/null; then echo "$1  $2" | sha${a}sum -c - >/dev/null 2>&1
  else echo "$1  $2" | shasum -a $a -c - >/dev/null 2>&1; fi
}

fetch() {  # fetch URL SHA OUT: download unless OUT is already there with the right checksum
  [[ -f "$3" ]] && sha_ok "$2" "$3" && return 0
  curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 -o "$3.part" "$1" ||
    { rm -f "$3.part"; echo "download failed: $1" >&2; return 1; }
  if ! sha_ok "$2" "$3.part"; then rm -f "$3.part"; echo "checksum mismatch: $1" >&2; return 1; fi
  mv "$3.part" "$3"
}

# No jq program on the PATH (common.sh adds $BIN to it): install the pinned one first. type -P,
# not command -v: on Windows common.sh defines a jq function, which command -v also finds.
if ! type -P jq >/dev/null && [[ "$MODE" != --check ]]; then
  read -r _url _sha < <(jq_pin "$PLATFORM")
  [[ -n "${_url:-}" ]] || fail "no jq pinned for $PLATFORM"
  fetch "$_url" "$_sha" "$DL/$(basename "$_url")" && install -m 755 "$DL/$(basename "$_url")" "$BIN/jq$EXE" ||
    fail "jq could not be installed"
fi
type -P jq >/dev/null || fail "jq is not installed"

# pin TOOL FIELD: version | reports | url | sha256 for this platform ("" when there is none)
pin() {
  jq -r --arg t "$1" --arg f "$2" --arg p "$PLATFORM" '
    .[$t] as $x | ($x.assets[$p] // {}) as $a |
    if $f == "version" then $x.version
    elif $f == "reports" then ($x.reports // ($x.version | ltrimstr("v")))
    elif $f == "url" then (if $a.name then ($x.url | gsub("\\{version\\}"; $x.version) | gsub("\\{asset\\}"; $a.name)) else "" end)
    else ($a[$f] // "") end' "$VERSIONS"
}

installed() {  # the version a tool reports, or "" when it is not installed
  case "$1" in
    jq) "$BIN/jq$EXE" --version 2>/dev/null | tr -d '\r' | sed -n '1s/^jq-//p' ;;
    *) "$BIN/$1$EXE" --version 2>/dev/null | tr -d '\r' | awk 'NR==1 {print $2}' ;;
  esac
}

# place FILE DEST: install an executable. Windows cannot replace a running .exe, and the MCP server
# runs uv and iris-interop-dev, but it can rename one: the old file is moved aside and removed by a
# later run, once nothing runs it.
place() {
  [[ -n "$WINDOWS" && -e "$2" ]] && mv -f "$2" "$2.old.$$" 2>/dev/null
  install -m 755 "$1" "$2"
}

unpack() {  # unpack ARCHIVE DIR: a .tar.gz, or a .zip or .whl
  case "$1" in
    *.tar.gz | *.tgz) tar xzf "$1" -C "$2" ;;
    *) if command -v unzip >/dev/null; then unzip -o -q "$1" -d "$2"
       else "$WINTAR" -xf "$(npath "$1")" -C "$(npath "$2")"; fi ;;
  esac
}

install_tool() {
  local t=$1 url sha file tmp
  url=$(pin "$t" url); sha=$(pin "$t" sha256)
  [[ -n "$url" && -n "$sha" ]] || { echo "no $t release for $PLATFORM" >&2; return 1; }
  file="$DL/$(basename "$url")"
  fetch "$url" "$sha" "$file" || return 1
  tmp=$(mktemp -d "$DATA/.unpack.XXXXXX")
  case "$t" in
    jq | iris-interop-dev) place "$file" "$BIN/$t$EXE" ;;
    uv) unpack "$file" "$tmp" && place "$(find "$tmp" -name "uv$EXE" -type f | head -1)" "$BIN/uv$EXE" ;;
  esac
  local rc=$?
  rm -rf "$tmp"
  return $rc
}

# One installer at a time; a lock older than 10 minutes is left over from a killed run.
LOCK="$DATA/.setup.lock"
if [[ "$MODE" != --check ]]; then
  for _ in $(seq 1 300); do
    mkdir "$LOCK" 2>/dev/null && break
    [[ -n "$(find "$LOCK" -maxdepth 0 -mmin +10 2>/dev/null)" ]] && rmdir "$LOCK" 2>/dev/null
    sleep 1
  done
  [[ -d "$LOCK" ]] || fail "another setup is still running"
  trap 'rmdir "$LOCK" 2>/dev/null' EXIT
  rm -f "$BIN"/*.old.* 2>/dev/null
fi

missing="" summary="" fresh=""
for t in $TOOLS; do
  want=$(pin "$t" reports)
  have=$(installed "$t")
  if [[ -z "$want" ]]; then
    state="failed"  # versions.json unreadable: never "ok" because two empty strings match
  elif [[ "$have" == "$want" ]]; then
    state="ok"
  elif [[ "$MODE" == --check ]]; then
    state="missing"
  elif install_tool "$t" && [[ "$(installed "$t")" == "$want" ]]; then
    state="installed"
    fresh="$fresh $t"
  else
    state="failed"
  fi
  [[ "$state" == ok || "$state" == installed ]] || missing="$missing $t"
  summary="$summary, $t $want"
  [[ "$MODE" == --hook ]] || printf '%-10s %s %s\n' "$state" "$t" "$want"
done

# forget_failed_start: drop Claude Code's note that iris-dev's server failed to start.
# The first session starts the server at the same moment as this script, before uv exists, so it
# fails; Claude Code records that in mcp-needs-auth-cache.json and skips the server for 15 minutes,
# in new sessions too (measured on Linux with Claude Code 2.1.358). The cause is gone once uv is
# here, so the note is wrong. Only this plugin's entry goes; a file of another shape is left alone.
forget_failed_start() {
  local f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/mcp-needs-auth-cache.json" jq="$BIN/jq$EXE" t
  [[ -f "$f" && -x "$jq" ]] || return 0
  "$jq" -e 'type == "object" and has("plugin:iris-dev:iris")' "$f" >/dev/null 2>&1 || return 0
  t=$(mktemp "$f.XXXXXX") || return 0
  if "$jq" -c 'del(.["plugin:iris-dev:iris"])' "$f" >"$t" 2>/dev/null; then mv -f "$t" "$f"; else rm -f "$t"; fi
  return 0
}

# A Python for the MCP server's launcher (mcp.py, $PY_REQ): uv takes one from the machine, or
# downloads its own once, here rather than when the MCP server first starts.
UV="$BIN/uv$EXE"
if [[ -x "$UV" ]]; then
  if py=$("$UV" python find "$PY_REQ" 2>/dev/null) && [[ -n "$py" ]]; then
    state="ok"
  elif [[ "$MODE" == --check ]]; then
    state="missing"
  elif "$UV" python install --quiet "$PY_REQ" >/dev/null 2>&1 && "$UV" python find "$PY_REQ" >/dev/null 2>&1; then
    state="installed"
    fresh="$fresh python"
  else
    state="failed"
  fi
  [[ "$state" == ok || "$state" == installed ]] || missing="$missing python"
  [[ "$MODE" == --hook ]] || printf '%-10s %s\n' "$state" "python $PY_REQ (uv)"
fi

if [[ -n "$missing" ]]; then
  fail "missing or failed:$missing"
fi
if [[ "$MODE" == --hook ]]; then
  echo "iris-dev: tools ready in $BIN (${summary#, })."
  # The MCP server starts with the session, so on the first one it found none of this yet. Without
  # uv (or the Python it runs mcp.py on) it could not start in this session; /mcp reconnects it, and
  # a new session starts it once the failed start is forgotten. Without only iris-interop-dev,
  # mcp.py is running and waiting, and takes it up by itself.
  case " $fresh " in
    *" uv "* | *" python "*)
      forget_failed_start
      echo "Installed in this session:$fresh. iris-dev's IRIS MCP server could not start before them: in /mcp, reconnect plugin:iris-dev:iris, or start a new session." ;;
    *" iris-interop-dev "*)
      echo "Installed in this session:$fresh. iris-dev's IRIS MCP server was waiting for it and starts it in this session: nothing to do." ;;
  esac
fi
exit 0
