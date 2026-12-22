#!/usr/bin/env bash
# Bring the local copy in step with the namespace when IRIS holds the truth (sourceControl server
# or none), through `iris-interop-dev sync`: it writes the documents that have no copy yet
# (into the first source dir), refreshes a copy whose IRIS version moved, and deletes nothing. A
# copy that differs from IRIS (local edits not in IRIS) gets IRIS's version, and its text goes to
# .claude/iris-dev-conflicts/yours/. Which documents: "sync" in the runtime config (match and
# exclude patterns), else all of the namespace's own.
#
#   sync.sh            sync, and print the report (JSON)
#   sync.sh --check    what a sync would do; reads only the listings, writes nothing
#   sync.sh --hook     SessionStart: sync, then a line for the model when something moved
#
# With several IRIS instances, each instance whose code IRIS holds is synced into its own first
# source dir, with its own sync store and its own "sync" patterns; an instance whose files are the
# truth (client) is left alone. Without --hook the report is one JSON line per instance, with its
# name in "instance".
set -uo pipefail
source "$(dirname "$0")/common.sh"
MODE=${1:-}
case "$MODE" in "" | --check | --hook) ;; *) echo "usage: $0 [--check|--hook]" >&2; exit 64 ;; esac
quiet() { [[ "$MODE" == --hook ]] && exit 0; echo "sync: $*" >&2; exit 1; }

[[ -f "$CONF" ]] || quiet "not an iris-dev project: $CONF is missing"
has_instances || iris_truth || quiet "sourceControl is $(scm_mode): the files are the truth, so nothing is synced from IRIS"
IID="$BIN/iris-interop-dev$EXE"
[[ -x "$IID" ]] || quiet "iris-dev's tools are not installed: run /iris-dev:setup"
[[ -f "$ROOT/.iris-agentic-dev.toml" ]] || quiet "no .iris-agentic-dev.toml in $ROOT says which IRIS to use"

# sync_one: sync the current instance (INST; none in a project with one connection). Prints what
# the caller shows and returns the sync's exit code; 3 when there is nothing to sync.
sync_one() {
  local who=${INST:+instance $INST: }
  if ! iris_truth; then echo "${who}sourceControl is $(scm_mode): the files are the truth, so nothing is synced from IRIS" >&2; return 3; fi
  local dir
  if [[ -n "$INST" ]]; then dir=$(instance_dirs "$INST" | head -1); else dir=$(source_dirs | head -1); fi
  [[ -n "$dir" ]] || { echo "${who}no sourceDirs in $CONF" >&2; return 1; }
  local args=(sync --sync-store "$SYNC_STORE" --dir "$dir") m
  while IFS= read -r m; do [[ -n "$m" ]] && args+=(--match "$m"); done < <(iconf '.sync.match[]?')
  while IFS= read -r m; do [[ -n "$m" ]] && args+=(--exclude "$m"); done < <(iconf '.sync.exclude[]?')
  [[ "$MODE" == --check ]] && args+=(--check)

  local out err rc
  out=$(cd "$ROOT" && "$IID" "${args[@]}" 2>"$ROOT/.claude/.sync.err"); rc=$?
  err=$(cat "$ROOT/.claude/.sync.err" 2>/dev/null); rm -f "$ROOT/.claude/.sync.err"
  if [[ "$MODE" != --hook ]]; then
    if [[ -n "$out" && -n "$INST" ]]; then jq -c --arg i "$INST" '{instance: $i} + .' <<<"$out" 2>/dev/null || echo "$out"
    elif [[ -n "$out" ]]; then echo "$out"; fi
    [[ -n "$err" ]] && echo "$err" >&2
    # The test package was guessed from the namespace before any code was local: say how to
    # replace it now that the copy is here.
    if [[ $rc == 0 && "$MODE" != --check ]] && jq -e '.tests.guessed == true' "$CONF" >/dev/null 2>&1; then
      echo "sync: the test package $(jq -r .tests.package "$CONF") was a guess made before any code was local; run bootstrap.sh write again with the same arguments: it takes the package of the test classes the copy brought (or pass --test-package)" >&2
    fi
    return $rc
  fi

  # The hook: what the model needs before its first edit, and nothing when nothing moved.
  if [[ $rc != 0 ]]; then
    echo "iris-dev: ${who}the local copy in $dir/ could not be brought in step with IRIS ($(tail -1 <<<"$err")). It may be stale; the edit hooks still check each file against IRIS before and after an edit."
    return 0
  fi
  jq -r --arg d "$dir" --arg c "$CONFLICTS" --arg w "$who" '
    def names: if length > 5 then (.[:5] | join(", ")) + " and \(length - 5) more" else join(", ") end;
    [ (if (.written | length) > 0 then "\(.written | length) new from IRIS (\(.written | names))" else empty end),
      (if (.updated | length) > 0 then "\(.updated | length) refreshed (\(.updated | names))" else empty end),
      (if (.set_aside | length) > 0 then "\(.set_aside | length) differed from IRIS (\(.set_aside | names)): the files now hold IRIS'\''s version and the local text is in \($c)/yours/, re-apply what is still wanted (ask the user)" else empty end),
      (if (.deleted_in_iris | length) > 0 then "\(.deleted_in_iris | length) no longer in IRIS, local copy kept (\(.deleted_in_iris | names)): ask the user before recreating or deleting them" else empty end)
    ] | select(length > 0) | "iris-dev: \($w)local copy in \($d)/ synced from IRIS: " + join("; ") + "."' <<<"$out" 2>/dev/null
  return 0
}

if ! has_instances; then
  sync_one; rc=$?
  [[ "$MODE" == --hook ]] && exit 0
  exit $rc
fi

iid_serves_instances "$IID" || quiet "this project has several IRIS instances and the installed iris-interop-dev ($("$IID" --version 2>&1 | head -1)) cannot tell them apart: run /iris-dev:setup"
worst=0 synced=0
while IFS= read -r i; do
  [[ -n "$i" ]] || continue
  ( use_instance "$i"; sync_one ); rc=$?
  case $rc in
    0) synced=$((synced + 1)) ;;
    3) ;;
    *) worst=$rc ;;
  esac
done < <(instances)
[[ "$MODE" == --hook ]] && exit 0
((synced + worst)) || { echo "sync: no instance keeps its code in IRIS (sourceControl server or none), so nothing is synced" >&2; exit 1; }
exit $worst
