#!/usr/bin/env bash
# Bring the local copy in step with the namespace when IRIS holds the truth (sourceControl none,
# server or ccr), through `iris-interop-dev sync`: it writes the documents that have no copy yet
# (into the first source dir), refreshes a copy whose IRIS version moved, and deletes nothing. A
# copy that differs from IRIS (local edits not in IRIS) gets IRIS's version, and its text goes to
# .claude/iris-legacy-conflicts/yours/. Which
# documents: "sync" in the kit config (match and exclude patterns), else all of the namespace's own.
#
#   sync.sh            sync, and print the report (JSON)
#   sync.sh --check    what a sync would do; reads only the listings, writes nothing
#   sync.sh --hook     SessionStart: sync, then a line for the model when something moved
set -uo pipefail
source "$(dirname "$0")/common.sh"
MODE=${1:-}
case "$MODE" in "" | --check | --hook) ;; *) echo "usage: $0 [--check|--hook]" >&2; exit 64 ;; esac
quiet() { [[ "$MODE" == --hook ]] && exit 0; echo "sync: $*" >&2; exit 1; }

[[ -f "$CONF" ]] || quiet "not a kit project: $CONF is missing"
iris_truth || quiet "sourceControl is $(scm_mode): the files are the truth, so nothing is synced from IRIS"
IID="$BIN/iris-interop-dev$EXE"
[[ -x "$IID" ]] || quiet "the kit's tools are not installed: run /iris-legacy:setup"
[[ -f "$ROOT/.iris-agentic-dev.toml" ]] || quiet "no .iris-agentic-dev.toml in $ROOT says which IRIS to use"
dir=$(source_dirs | head -1)
[[ -n "$dir" ]] || quiet "no sourceDirs in $CONF"

args=(sync --sync-store "$SYNC_STORE" --dir "$dir")
while IFS= read -r m; do [[ -n "$m" ]] && args+=(--match "$m"); done < <(conf '.sync.match[]?')
while IFS= read -r m; do [[ -n "$m" ]] && args+=(--exclude "$m"); done < <(conf '.sync.exclude[]?')
[[ "$MODE" == --check ]] && args+=(--check)

out=$(cd "$ROOT" && "$IID" "${args[@]}" 2>"$ROOT/.claude/.sync.err"); rc=$?
err=$(cat "$ROOT/.claude/.sync.err" 2>/dev/null); rm -f "$ROOT/.claude/.sync.err"
if [[ "$MODE" != --hook ]]; then
  [[ -n "$out" ]] && echo "$out"
  [[ -n "$err" ]] && echo "$err" >&2
  exit $rc
fi

# The hook: what the model needs before its first edit, and nothing when nothing moved.
if [[ $rc != 0 ]]; then
  echo "iris-legacy kit: the local copy in $dir/ could not be brought in step with IRIS ($(tail -1 <<<"$err")). It may be stale; the edit hooks still check each file against IRIS before and after an edit."
  exit 0
fi
jq -r --arg d "$dir" --arg c "$CONFLICTS" '
  def names: if length > 5 then (.[:5] | join(", ")) + " and \(length - 5) more" else join(", ") end;
  [ (if (.written | length) > 0 then "\(.written | length) new from IRIS (\(.written | names))" else empty end),
    (if (.updated | length) > 0 then "\(.updated | length) refreshed (\(.updated | names))" else empty end),
    (if (.set_aside | length) > 0 then "\(.set_aside | length) differed from IRIS (\(.set_aside | names)): the files now hold IRIS'\''s version and the local text is in \($c)/yours/, re-apply what is still wanted (ask the user)" else empty end),
    (if (.deleted_in_iris | length) > 0 then "\(.deleted_in_iris | length) no longer in IRIS, local copy kept (\(.deleted_in_iris | names)): ask the user before recreating or deleting them" else empty end)
  ] | select(length > 0) | "iris-legacy kit: local copy in \($d)/ synced from IRIS: " + join("; ") + "."' <<<"$out" 2>/dev/null
exit 0
