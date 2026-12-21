#!/usr/bin/env bash
# Claude Code PreToolUse hook (Write|Edit|MultiEdit), when IRIS holds the truth (sourceControl
# server or none): make sure the edit starts from the version IRIS holds. Acts only in an iris-dev
# project, on an ObjectScript file in a source dir; silent everywhere else. It runs whatever the
# skill packs: an edit that starts from a stale copy is wrong for legacy and interop work alike.
#
#   the copy is IRIS's current version, or a new document        exit 0, the edit goes ahead
#   IRIS has a newer version and the copy has no local edits     the file now holds IRIS's
#                                                                version; exit 2 (blocked once):
#                                                                read it again and redo the edit
#   both changed                                                 the file now holds IRIS's
#                                                                version, the local edits are in
#                                                                .claude/iris-dev-conflicts/yours/;
#                                                                exit 2
#   IRIS does not answer                                         exit 2: an edit must not start
#                                                                from a copy that may be stale
set -uo pipefail
source "$(dirname "$0")/common.sh"

payload=$(cat)
[[ -f "$CONF" ]] || exit 0
file=$(jq -r '.tool_input.file_path // empty' <<<"$payload" 2>/dev/null)
[[ -n "$file" ]] || exit 0
case "$file" in
  *.cls|*.mac|*.int|*.inc) ;;
  *) exit 0 ;;
esac
file=$(upath "$file")
# The folder, not the file: a Write may create the file.
dir=$(cd "$(dirname "$file")" 2>/dev/null && pwd -P) || exit 0
in_dirs "$dir" "$(source_dirs)" || exit 0
# With several instances, the mode and the copy are those of the instance the file belongs to.
pick_instance "$dir" || exit 0
iris_truth || exit 0

IID="$BIN/iris-interop-dev$EXE"
if [[ ! -x "$IID" ]]; then
  echo "$file cannot be checked against IRIS: iris-dev's tools are not installed. Run /iris-dev:setup." >&2
  exit 2
fi
[[ -f "$ROOT/.iris-agentic-dev.toml" ]] || exit 0
if [[ -n "$INST" ]] && ! iid_serves_instances "$IID"; then
  echo "$file cannot be checked against IRIS: this project has several IRIS instances and the installed iris-interop-dev ($("$IID" --version 2>&1 | head -1)) cannot tell them apart. Run /iris-dev:setup." >&2
  exit 2
fi
cd "$ROOT" && exec "$IID" hook pre-edit --sync-store "$SYNC_STORE" <<<"$payload"
