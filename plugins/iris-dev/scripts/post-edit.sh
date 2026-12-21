#!/usr/bin/env bash
# Claude Code PostToolUse hook (Write|Edit|MultiEdit): put what was just edited live, and tell the
# agent. Acts only in an iris-dev project (one with .claude/iris-dev.json).
#
#   ObjectScript file in a source dir,     upload and compile it in IRIS through
#   with uploadOnSave (the legacy pack)
#                                          `iris-interop-dev hook post-edit` (checked against the
#                                          version the copy came from, except in Docker):
#     compile errors, or no answer from IRIS   exit 2, message on stderr (the channel the model reads)
#     IRIS holds a newer version               exit 2. Files as the truth (client): the edit stays
#                                              in the file, IRIS's version goes to
#                                              .claude/iris-dev-conflicts/. IRIS as the truth:
#                                              the file gets IRIS's version, the edit goes to
#                                              .claude/iris-dev-conflicts/yours/
#     a source-control hook refused the save   exit 2, with the hook's reason
#     clean compile                            exit 0, one line of JSON additionalContext
#   file in a publish dir                  run that dir's publish command
#   ObjectScript file outside the source dirs  exit 0, a note that it was not uploaded
#   without uploadOnSave (interop only)    exit 0, silent: the agent saves to IRIS with iris_doc
#   anything else, or not an iris-dev project  exit 0, silent
#
# The connection and namespace come from the project's .iris-agentic-dev.toml, the file the MCP
# server reads, so the hook and the agent's tools talk to the same instance and namespace. With
# several instances, the file goes to the instance whose source dirs hold it (common.sh).
set -uo pipefail
source "$(dirname "$0")/common.sh"

note() { jq -nc --arg m "$1" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $m}}'; }

payload=$(cat)
[[ -f "$CONF" ]] || exit 0
file=$(jq -r '.tool_input.file_path // empty' <<<"$payload" 2>/dev/null)
[[ -n "$file" ]] || exit 0
file=$(upath "$file")
dir=$(cd "$(dirname "$file")" 2>/dev/null && pwd -P) || exit 0

# Publish dirs: run the configured command from the project root.
n=$(conf '.publish | length')
for ((i = 0; i < ${n:-0}; i++)); do
  pdir=$(conf ".publish[$i].dir")
  cmd=$(conf ".publish[$i].command")
  [[ -n "$pdir" && -n "$cmd" ]] || continue
  if in_dirs "$dir" "$pdir"; then
    if out=$(cd "$ROOT" && bash -c "$cmd" 2>&1); then note "${out:-$pdir published}"; exit 0; fi
    echo "Edit under $pdir/ NOT published ($cmd): $out" >&2
    exit 2
  fi
done

case "$file" in
  *.cls|*.mac|*.int|*.inc) ;;
  *) exit 0 ;;
esac
upload_on_save || exit 0
# Only the configured source dirs are loaded into IRIS: a scratch file or another checkout's file
# must not reach the namespace (iris-interop-dev uploads whatever path it is given).
if ! in_dirs "$dir" "$(source_dirs)"; then
  note "$file is outside this project's source dirs ($(source_dirs | paste -sd, -)), so it was NOT uploaded or compiled."
  exit 0
fi
if ! pick_instance "$dir"; then
  note "$file is in none of the IRIS instances' source dirs (\"instances\" in .claude/iris-dev.json), so it was NOT uploaded or compiled."
  exit 0
fi

IID="$BIN/iris-interop-dev$EXE"
if [[ ! -x "$IID" ]]; then
  echo "$file was NOT compile-checked: iris-dev's tools are not installed. Run /iris-dev:setup." >&2
  exit 2
fi
if [[ ! -f "$ROOT/.iris-agentic-dev.toml" ]]; then
  echo "$file was NOT compile-checked: no .iris-agentic-dev.toml in $ROOT says which IRIS to use." >&2
  exit 2
fi
if [[ -n "$INST" ]] && ! iid_serves_instances "$IID"; then
  echo "$file was NOT compile-checked: this project has several IRIS instances and the installed iris-interop-dev ($("$IID" --version 2>&1 | head -1)) cannot tell them apart. Run /iris-dev:setup." >&2
  exit 2
fi
# The source-control mode decides how the save is made (common.sh, sync_flags): checked against
# the version the copy came from, and with IRIS as the truth, the file gets back what IRIS stored.
flags=()
while IFS= read -r f; do [[ -n "$f" ]] && flags+=("$f"); done < <(sync_flags)
cd "$ROOT" && exec "$IID" hook post-edit ${flags[@]+"${flags[@]}"} <<<"$payload"
