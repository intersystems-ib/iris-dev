# Shared by the kit's hooks and scripts (sourced, not run): where the project, its kit config and
# the pinned tools are.
#
#   ROOT   the project root: $CLAUDE_PROJECT_DIR, else the current directory (symlinks resolved)
#   CONF   the project's kit config, .claude/iris-legacy.json; a project without it is not a
#          kit project, and the hooks leave it alone
#   KIT    the plugin root (this script's parent directory)
#   BIN    the tools installed by setup.sh, under $CLAUDE_PLUGIN_DATA; also last on the PATH, for
#          the pinned jq and uv on a machine that has none
#   EXE    the tools' file suffix: .exe on Windows, else empty
#
# Kit config, written by bootstrap.sh write (all keys optional except sourceDirs):
#   {
#     "sourceDirs": ["src"],                                  ObjectScript the hooks upload and lint
#     "environment": "docker" | "existing",                   where IRIS runs (bootstrap step 3)
#     "tests": {"package": "App.Test"},                       the project's %UnitTest package
#     "errors": {"trap": "ERR^APPUTL", "log": "^ERRORS"},     the error trap the code uses, its log
#     "container": "app-iris",                                docker: the IRIS container
#     "publish": [{"dir": "ui", "command": "scripts/ui.sh"}], run after an edit under dir
#     "lint": {"ascot": true, "smells": true, "ascotCodes": ["A6851", ...],
#              "ascotIris": ["decl/app.d.json"]},                   declarations asked first
#     "toolset": "routines",                                  the MCP server's profile (mcp.py)
#     "sourceControl": "client" | "none" | "server" | "ccr",  where source control lives
#                                                             (bootstrap step 3; absent: client)
#     "sync": {"match": ["App*"], "exclude": ["App.Old.*"]}   which IRIS documents the local copy
#                                                             holds (none, server, ccr)
#   }
#
# sourceControl, and what the hooks do with it:
#   client   git on the developer's machine; the files are the truth. On a shared instance an
#            upload is checked: a document someone changed in IRIS since this copy last uploaded
#            it is not overwritten (its IRIS version goes to $CONFLICTS).
#   none     no source control at all; IRIS holds the truth, the files are a copy committed to git
#            as its history. Before an edit the copy is refreshed from IRIS; a save never
#            overwrites a version saved in IRIS since the copy was taken.
#   server   source-control hooks in IRIS (a %Studio.SourceControl class); as none, and the copy
#            stays out of git.
#   ccr      InterSystems CCR (%Studio.SourceControl.ISC): as server, plus IRIS_INTEROP_SCM=ccr for
#            the MCP server and the iris-interop-skills hooks.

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
# The Python uv runs the global map on: its one dependency, tree-sitter 0.26.0, has wheels for 3.10
# to 3.14 only, and building it from source needs a C compiler. setup.sh makes sure there is one.
PY_REQ='>=3.10,<3.15'
# The grammar wheel's library, which ast-grep loads: a .pyd (a DLL) in the Windows wheel.
GRAMMAR_LIB=_binding.abi3.so
[[ -n "$WINDOWS" ]] && GRAMMAR_LIB=_binding.pyd

ROOT="$(cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null && pwd -P)"
CONF="$ROOT/.claude/iris-legacy.json"
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BIN="${CLAUDE_PLUGIN_DATA:-/nonexistent}/bin"
PATH="$PATH:$BIN"

# conf JQ_FILTER: read the kit config; empty output when the key or the file is missing
conf() { [[ -f "$CONF" ]] && jq -r "$1 // empty" "$CONF" 2>/dev/null; }

# source_dirs: the configured source directories, one per line, relative to ROOT
source_dirs() { conf '.sourceDirs[]?'; }

# The sync store (what IRIS version each local copy came from) and where an IRIS version that
# could not be applied goes. Both are per developer and gitignored.
SYNC_STORE=.claude/iris-legacy-sync.json
CONFLICTS=.claude/iris-legacy-conflicts

# scm_mode: the project's sourceControl, client when unset
scm_mode() { local m; m=$(conf .sourceControl); echo "${m:-client}"; }

# iris_truth: 0 when IRIS holds the truth (none, server, ccr)
iris_truth() { case "$(scm_mode)" in none | server | ccr) return 0 ;; *) return 1 ;; esac; }

# sync_flags: the arguments `iris-interop-dev hook post-edit` takes for this project, one per line.
# Docker (one developer, client) needs none: the upload overwrites, as it always has.
sync_flags() {
  if iris_truth; then
    printf '%s
' --sync-store "$SYNC_STORE" --truth iris
  elif [[ "$(conf .environment)" != docker ]]; then
    printf '%s
' --sync-store "$SYNC_STORE" --truth files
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

# grammar_dir: where setup.sh unpacked the pinned tree-sitter-objectscript wheel
grammar_dir() {
  echo "${CLAUDE_PLUGIN_DATA:-/nonexistent}/grammars/tree-sitter-objectscript-$(jq -r '."tree-sitter-objectscript".version' "$KIT/versions.json")"
}

# sg_config: write the ast-grep project config for the kit's rules and grammars, print its path.
# Written on every call because the plugin root moves when the plugin updates.
sg_config() {
  local g k cfg dir
  g=$(npath "$(grammar_dir)"); k=$(npath "$KIT")
  dir="${CLAUDE_PLUGIN_DATA:?}/ast-grep"
  mkdir -p "$dir"
  cfg="$dir/sgconfig.yml"
  cat >"$cfg.$$" <<EOF
ruleDirs:
  - $k/lint/ast-grep/rules
testConfigs:
  - testDir: $k/lint/ast-grep/rule-tests
customLanguages:
  cosroutine:
    libraryPath: $g/tree_sitter_objectscript_routine/$GRAMMAR_LIB
    languageSymbol: tree_sitter_objectscript_routine
    extensions: [mac, int, inc, rtn]
    expandoChar: "%"
  cosudl:
    libraryPath: $g/tree_sitter_objectscript_udl/$GRAMMAR_LIB
    languageSymbol: tree_sitter_objectscript_udl
    extensions: [cls]
    expandoChar: "%"
EOF
  mv "$cfg.$$" "$cfg"
  echo "$cfg"
}
