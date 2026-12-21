# Shared by iris-dev's hooks and scripts (sourced, not run): where the project, its runtime config
# and the pinned tools are.
#
#   ROOT   the project root: $CLAUDE_PROJECT_DIR, else the current directory (symlinks resolved)
#   CONF   the project's runtime config, .claude/iris-dev.json; a project without it is not an
#          iris-dev project, and the hooks leave it alone
#   KIT    the plugin root (this script's parent directory)
#   BIN    the tools installed by setup.sh, under $CLAUDE_PLUGIN_DATA; also last on the PATH, for
#          the pinned jq and uv on a machine that has none
#   EXE    the tools' file suffix: .exe on Windows, else empty
#
# Runtime config, written by bootstrap.sh write (all keys optional except sourceDirs):
#   {
#     "sourceDirs": ["src"],                       ObjectScript the edit loop checks and uploads
#     "environment": "docker" | "existing",        where IRIS runs
#     "container": "app-iris",                     docker: the IRIS container
#     "sourceControl": "client" | "server" | "none",   where source control lives (absent: client)
#     "provider": "CCR" | "<class>",               server: the namespace's source-control class
#     "sync": {"match": ["App*"], "exclude": ["App.Old.*"]}   which IRIS documents the local copy
#                                                  holds (server, none)
#     "packs": ["legacy", "interop"],              the skill packs this project uses
#     "toolset": "routines",                       the MCP server's profile; default from packs
#     "uploadOnSave": true,                        upload and compile each saved file (legacy pack)
#     "publish": [{"dir": "ui", "command": "scripts/ui.sh"}]   run after an edit under dir
#   }
#
# sourceControl, and what the hooks do with it:
#   client   git on the developer's machine; the files are the truth. With uploadOnSave, each save
#            is uploaded; on a shared instance the upload is checked, and a document someone
#            changed in IRIS since this copy last uploaded it is not overwritten (its IRIS version
#            goes to $CONFLICTS).
#   server   source-control hooks in IRIS (a %Studio.SourceControl class: CCR, an SVN class,
#            another); IRIS is the truth and the local copy stays out of git. Before an edit the
#            copy is refreshed from IRIS; a save never overwrites a version saved in IRIS since the
#            copy was taken.
#   none     no source control at all; IRIS is the truth, as server, and the copy is committed to
#            git as its history (the developer commits; nothing commits on its own).
# The value "ccr" of iris-legacy 0.9 reads as server with provider CCR, "files" as client.

# Windows: the hooks run in Git Bash (Git for Windows), where Claude Code's paths (C:/Users/...)
# become /c/Users/..., the form bash compares and globs. npath turns one back for a file that a
# native program reads. The tools are .exe files, and jq.exe ends its lines with CRLF unless -b.
WINDOWS="" EXE=""
case "${OSTYPE:-}" in
  msys* | cygwin*)
    WINDOWS=1 EXE=.exe
    jq() { command jq -b "$@"; }
    for _v in CLAUDE_PLUGIN_DATA CLAUDE_PROJECT_DIR; do
      [[ -n "${!_v:-}" ]] && printf -v "$_v" '%s' "$(cygpath -u "${!_v}")"
    done ;;
esac
# upath PATH: a path from Claude Code or a native program, as bash handles it
upath() { if [[ -n "$WINDOWS" ]]; then cygpath -u "$1"; else printf '%s\n' "$1"; fi; }
# npath PATH: a path as a native program reads it from a file (C:/Users/... on Windows)
npath() { if [[ -n "$WINDOWS" ]]; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
# rpath PATH: an absolute path as Claude Code's permission rules match it, to follow // in a rule.
# On Windows Claude Code turns C:\Users\a into /c/Users/a before matching (permissions docs, "How
# path patterns match"), so a rule written //C:/Users/a/** never matches anything.
rpath() {
  if [[ -n "$WINDOWS" ]]; then
    local m; m=$(cygpath -m "$1")
    printf '/%s%s\n' "$(printf '%s' "${m:0:1}" | tr 'A-Z' 'a-z')" "${m:2}"
  else printf '%s\n' "$1"; fi
}
# The Python uv runs the MCP launcher (mcp.py) on.
PY_REQ='>=3.9'

ROOT="$(cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null && pwd -P)"
CONF="$ROOT/.claude/iris-dev.json"
# iris-legacy 0.x kept the runtime settings in its own config; bootstrap.sh migrate splits it.
LEGACY_CONF="$ROOT/.claude/iris-legacy.json"
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BIN="${CLAUDE_PLUGIN_DATA:-/nonexistent}/bin"
PATH="$PATH:$BIN"

# conf JQ_FILTER: read the runtime config; empty output when the key or the file is missing
conf() { [[ -f "$CONF" ]] && jq -r "$1 // empty" "$CONF" 2>/dev/null; }

# source_dirs: the configured source directories, one per line, relative to ROOT
source_dirs() { conf '.sourceDirs[]?'; }

# The sync store (what IRIS version each local copy came from) and where an IRIS version that
# could not be applied goes. Both are per developer and gitignored.
SYNC_STORE=.claude/iris-dev-sync.json
CONFLICTS=.claude/iris-dev-conflicts

# Several IRIS instances (S5). .iris-agentic-dev.toml names them ([instance.<name>] blocks, with
# mode = "operate"), and "instances" in the runtime config gives each its source dirs and its
# source-control mode: {"lab": {"sourceDirs": ["src/lab"], "sourceControl": "server", ...}}. The
# top-level sourceDirs lists every instance's dirs. A file belongs to the instance whose dirs hold
# it, and the hooks send it there (IRIS_SERVER for iris-interop-dev), with that instance's sync
# store. INST is that instance; empty in a project with one connection. A stray IRIS_SERVER from
# the environment never chooses: iris-interop-dev refuses one with a single connection.
unset IRIS_SERVER
INST=""
instances() { conf '.instances // {} | keys[]'; }
has_instances() { [[ -n "$(instances)" ]]; }

# instance_dirs NAME: an instance's source dirs, one per line
instance_dirs() { [[ -f "$CONF" ]] && jq -r --arg i "$1" '.instances[$i].sourceDirs[]? // empty' "$CONF" 2>/dev/null; }

# instance_of DIR: the instance whose source dirs hold DIR (absolute, resolved); 1 when none does
instance_of() {
  local i
  while IFS= read -r i; do
    [[ -n "$i" ]] && in_dirs "$1" "$(instance_dirs "$i")" && { echo "$i"; return 0; }
  done < <(instances)
  return 1
}

# use_instance NAME: work on that instance from here on
use_instance() {
  INST=$1
  SYNC_STORE=".claude/iris-dev-sync.$1.json"
  export IRIS_SERVER=$1
}

# pick_instance DIR: in a project with several instances, use the one DIR belongs to; 1 when it
# belongs to none. A project with one connection: nothing to choose, 0.
pick_instance() {
  has_instances || return 0
  local i; i=$(instance_of "$1") || return 1
  use_instance "$i"
}

# iconf JQ_PATH: a setting of the current instance (INST), else the project's
iconf() {
  [[ -f "$CONF" ]] || return 0
  if [[ -n "$INST" ]]; then jq -r --arg i "$INST" "(.instances[\$i]$1) // ($1) // empty" "$CONF" 2>/dev/null
  else jq -r "$1 // empty" "$CONF" 2>/dev/null; fi
}

# iid_serves_instances EXE: 0 when that iris-interop-dev serves [instance.<name>] blocks. An older
# one reads such a file as one connection without a host and falls back to the environment
# (IRIS_HOST, then a localhost scan), which is another instance: refuse rather than use it.
IID_INSTANCES_MIN=0.34.0
iid_serves_instances() {
  local v; v=$("$1" --version 2>/dev/null | awk '{ print $2; exit }'); v=${v%%-*}
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  [[ "$(printf '%s\n%s\n' "$IID_INSTANCES_MIN" "$v" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" == "$IID_INSTANCES_MIN" ]]
}

# scm_mode: client, server or none, of the current instance when there are several. An old value
# keeps its meaning (ccr: server, files: client); anything else is client, the mode in which the
# hooks never take a version from IRIS over a file.
scm_mode() {
  case "$(iconf .sourceControl)" in
    server | ccr) echo server ;;
    none) echo none ;;
    *) echo client ;;
  esac
}

# scm_provider: the namespace's source-control provider in server mode ("CCR" for the old ccr)
scm_provider() {
  local p; p=$(iconf .provider)
  [[ -z "$p" && "$(iconf .sourceControl)" == ccr ]] && p=CCR
  echo "$p"
}

# iris_truth: 0 when IRIS holds the truth (server, none)
iris_truth() { [[ "$(scm_mode)" != client ]]; }

# upload_on_save: 0 when each saved file is uploaded and compiled (the legacy pack's edit loop)
upload_on_save() { [[ "$(conf .uploadOnSave)" == true ]]; }

# sync_flags: the arguments `iris-interop-dev hook post-edit` takes for this project, one per line.
# Docker (one developer, client) needs none: the upload overwrites, as it always has.
sync_flags() {
  if iris_truth; then
    printf '%s\n' --sync-store "$SYNC_STORE" --truth iris
  elif [[ "$(conf .environment)" != docker ]]; then
    printf '%s\n' --sync-store "$SYNC_STORE" --truth files
  fi
}

# in_dirs DIR LIST: 0 when DIR (absolute, resolved) is inside one of LIST (relative to ROOT)
in_dirs() {
  local d
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    case "$1/" in "$ROOT/${d%/}/"*) return 0 ;; esac
  done <<<"$2"
  return 1
}

# jq_pin PLATFORM: "URL SHA256" of the platform's pinned jq, read from versions.json without jq,
# for setup.sh to install jq where there is none. versions.json is written by jq: two-space indent,
# one key per line (LF or CRLF).
jq_pin() {
  awk -v p="$1" '
    function val(s) { sub(/^[^:]*: *"/, "", s); sub(/",? *$/, "", s); return s }
    { sub(/\r$/, "") }
    /^  "/ { split($0, a, "\""); tool = a[2]; plat = ""; next }
    tool != "jq" { next }
    /^    "version":/ { v = val($0) }
    /^    "url":/ { u = val($0) }
    /^      "/ { split($0, a, "\""); plat = a[2] }
    plat == p && /^        "name":/ { n = val($0) }
    plat == p && /^        "sha256":/ { s = val($0) }
    END { if (n != "" && s != "") { gsub(/\{version\}/, v, u); gsub(/\{asset\}/, n, u); print u " " s } }' "$KIT/versions.json"
}
