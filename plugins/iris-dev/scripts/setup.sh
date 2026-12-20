#!/usr/bin/env bash
# Install the kit's pinned tools into the plugin's data directory, each one checked against the
# sha256 in versions.json: the IRIS and lint tools, and the jq and uv that the hooks, the MCP
# server and the global map run on (one already on the PATH comes first for the scripts). Nothing
# else is installed anywhere, except the Python uv downloads into its own directory when the
# machine has no Python 3.10. Idempotent, and safe when two sessions start at the same time.
#
#   setup.sh           install what is missing or at another version; one line per tool
#   setup.sh --check   install nothing; one line per tool; exit 1 if a tool is missing
#   setup.sh --hook    SessionStart hook: install what is missing, print one status line, exit 0
#
# The data directory is $CLAUDE_PLUGIN_DATA. Claude Code sets it for plugin hooks; pass it
# explicitly when running this by hand or from a skill.
#
# Layout: $CLAUDE_PLUGIN_DATA/bin/{iris-interop-dev,ascot,ast-grep,jq,uv} (.exe on Windows),
#         $CLAUDE_PLUGIN_DATA/ascot/declarations.d.json.gz (the IRIS classes and routines ascot
#         resolves against, from ascot's npm package of the pinned version),
#         $CLAUDE_PLUGIN_DATA/grammars/tree-sitter-objectscript-<version>/, downloads in dl/.
set -uo pipefail

MODE="${1:-install}"
case "$MODE" in install|--check|--hook) ;; *) echo "usage: $0 [--check|--hook]" >&2; exit 64 ;; esac
source "$(dirname "$0")/common.sh"
VERSIONS="$KIT/versions.json"
# jq first: the rest of this script reads versions.json with it.
TOOLS="jq uv iris-interop-dev ascot ast-grep tree-sitter-objectscript"

# In hook mode a failure must not block the session: say what is wrong in one line and exit 0.
fail() {
  if [[ "$MODE" == --hook ]]; then
    echo "iris-legacy kit: tools not ready ($1). Run /iris-legacy:setup for details."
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
mkdir -p "$BIN" "$DL" "$DATA/grammars" "$DATA/ascot" || fail "cannot create $DATA"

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

# pin TOOL FIELD: version | reports | url | sha256 for this platform ("" when there is none);
# decl_url | decl_sha512 for the declarations a tool's pin carries (ascot)
pin() {
  jq -r --arg t "$1" --arg f "$2" --arg p "$PLATFORM" '
    .[$t] as $x | ($x.assets[$p] // {}) as $a |
    if $f == "version" then $x.version
    elif $f == "reports" then ($x.reports // ($x.version | ltrimstr("v")))
    elif $f == "url" then (if $a.name then ($x.url | gsub("\\{version\\}"; $x.version) | gsub("\\{asset\\}"; $a.name)) else "" end)
    elif $f == "decl_url" then (($x.declarations.url // "") | gsub("\\{version\\}"; $x.version))
    elif $f == "decl_sha512" then ($x.declarations.sha512 // "")
    else ($a[$f] // "") end' "$VERSIONS"
}

installed() {  # the version a tool reports, or "" when it is not installed
  case "$1" in
    tree-sitter-objectscript)
      local v; v=$(pin "$1" version)
      [[ -f "$DATA/grammars/tree-sitter-objectscript-$v/tree_sitter_objectscript_routine/$GRAMMAR_LIB" ]] && echo "$v" ;;
    ascot)  # the binary, and the declarations of its pin
      [[ "$(cat "$DATA/ascot/declarations.sha512" 2>/dev/null)" == "$(pin ascot decl_sha512)" ]] || return 0
      "$BIN/ascot$EXE" --version 2>/dev/null | tr -d '\r' | awk 'NR==1 {print $2}' ;;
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

# install_declarations TMPDIR: the pre-built IRIS declarations ascot reads with --iris FILE. They
# come from ascot's npm package of the pinned version, which never changes once published; the
# release asset ascot itself downloads into ~/.ascot is replaced in place when upstream rebuilds it.
install_declarations() {
  local url sha f d
  url=$(pin ascot decl_url); sha=$(pin ascot decl_sha512)
  [[ -n "$url" && -n "$sha" ]] || { echo "no ascot declarations pinned" >&2; return 1; }
  f="$DL/$(basename "$url")"
  fetch "$url" "$sha" "$f" || return 1
  mkdir -p "$1/npm" && tar xzf "$f" -C "$1/npm" package/lib || return 1
  d=$(find "$1/npm/package/lib" -maxdepth 1 -name '*.d.json.gz' | head -2)
  [[ -f "$d" ]] || { echo "not one declarations file in $(basename "$url")" >&2; return 1; }
  install -m 644 "$d" "$DATA/ascot/declarations.d.json.gz" && echo "$sha" >"$DATA/ascot/declarations.sha512"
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
    ascot) unpack "$file" "$tmp" && place "$tmp/ascot$EXE" "$BIN/ascot$EXE" && install_declarations "$tmp" ;;
    ast-grep) unpack "$file" "$tmp" && place "$tmp/ast-grep$EXE" "$BIN/ast-grep$EXE" ;;
    tree-sitter-objectscript)
      local dest="$DATA/grammars/tree-sitter-objectscript-$(pin "$t" version)"
      rm -rf "$dest" && mkdir -p "$dest" && unpack "$file" "$dest" ;;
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

# A Python for the MCP server's launcher (mcp.py) and the global map ($PY_REQ): uv takes one from
# the machine, or downloads its own once, here rather than when the MCP server first starts.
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
  echo "iris-legacy kit: tools ready in $BIN (${summary#, })."
  # The MCP server starts with the session, so on the first one it found none of this yet.
  case " $fresh " in *" uv "* | *" iris-interop-dev "* | *" python "*)
    echo "Installed in this session:$fresh. The kit's IRIS MCP server started before them: in /mcp, reconnect plugin:iris-legacy:iris (or start a new session)." ;;
  esac
fi
exit 0
