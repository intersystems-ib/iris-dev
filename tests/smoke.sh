#!/usr/bin/env bash
# Smoke test: manifests validate, setup installs every pinned tool into an empty data directory,
# also on a machine without jq, a second run downloads nothing, --check and --hook report
# correctly, and a wrong checksum is refused. Prints PASS/FAIL per check.
#
# No network: the install starts from the downloads kept in .test-data/dl (made once by
# `CLAUDE_PLUGIN_DATA="$PWD/.test-data" plugins/iris-dev/scripts/setup.sh`), and a curl
# stand-in on PATH refuses anything but file:// URLs, so a download attempt fails the test, and uv
# may not download a Python (setup.sh then finds the machine's).
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN="$KIT/plugins/iris-dev"
CACHE="${IRIS_DEV_TEST_DATA:-$KIT/.test-data}/dl"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/iris-dev-smoke.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
fails=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
# The versions come from versions.json, so a pin bump needs no change here.
want() { jq -r --arg t "$1" '.[$t] | (.reports // (.version | ltrimstr("v")))' "$PLUGIN/versions.json"; }
runs() { [[ "$("$CLAUDE_PLUGIN_DATA/bin/$1" --version 2>/dev/null | tr -d '\r' | awk 'NR == 1 {print $2}' | sed 's/^jq-//')" == "$(want "$1")" ]]; }
# jq reports "jq-1.8.2", the others "name 1.2.3"
runs_jq() { [[ "$("$CLAUDE_PLUGIN_DATA/bin/jq" --version 2>/dev/null | tr -d '\r')" == "jq-$(want jq)" ]]; }
TOOLS=$(jq length "$PLUGIN/versions.json")
listing() { ls -l "$CLAUDE_PLUGIN_DATA/dl" | if command -v md5sum >/dev/null; then md5sum; else md5; fi; }

if [[ $(find "$CACHE" -maxdepth 1 -type f ! -name '*.part' 2>/dev/null | wc -l) -lt $TOOLS ]]; then
  echo "FAIL no kept downloads in $CACHE. Make them once with:"
  echo "  CLAUDE_PLUGIN_DATA=\"${CACHE%/dl}\" $PLUGIN/scripts/setup.sh"
  exit 1
fi
REAL_CURL=$(command -v curl)
mkdir -p "$WORK/nonet"
cat >"$WORK/nonet/curl" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do case "\$a" in file://*) exec "$REAL_CURL" "\$@" ;; esac; done
echo "smoke.sh: blocked a network download: \$*" >&2
exit 99
EOF
chmod +x "$WORK/nonet/curl"
export PATH="$WORK/nonet:$PATH" UV_PYTHON_DOWNLOADS=never

if command -v claude >/dev/null; then
  check "marketplace validates (strict)" 'claude plugin validate --strict "$KIT" >"$WORK/v1" 2>&1'
  check "plugin validates (strict)" 'claude plugin validate --strict "$PLUGIN" >"$WORK/v2" 2>&1'
  [[ $fails -eq 0 ]] || cat "$WORK/v1" "$WORK/v2"
else
  echo "SKIP manifest validation: the claude CLI is not installed (CI)"
fi

export CLAUDE_PLUGIN_DATA="$WORK/data"
check "--check on an empty data dir exits 1" '! "$PLUGIN/scripts/setup.sh" --check >"$WORK/c0" 2>&1'
mkdir -p "$CLAUDE_PLUGIN_DATA/dl" && find "$CACHE" -maxdepth 1 -type f ! -name '*.part' -exec cp {} "$CLAUDE_PLUGIN_DATA/dl/" \;
check "install succeeds" '"$PLUGIN/scripts/setup.sh" >"$WORK/i1" 2>&1'
cat "$WORK/i1"
check "every tool installed" '[[ $(grep "^installed" "$WORK/i1" | grep -vc " python ") -eq $TOOLS ]]'
check "a Python for the MCP server's launcher" 'grep -Eq "^(ok|installed) +python " "$WORK/i1"'
check "no network download attempted" '! grep -q "blocked a network download" "$WORK/i1"'
check "iris-interop-dev runs, at the pinned version" 'runs iris-interop-dev'
check "jq runs, at the pinned version" 'runs_jq'
check "uv runs, at the pinned version" 'runs uv'

before=$(listing)
check "second run reports ok for all" '"$PLUGIN/scripts/setup.sh" >"$WORK/i2" 2>&1 && [[ $(grep -c "^ok" "$WORK/i2") -eq $((TOOLS + 1)) ]]'
check "second run downloaded nothing" '[[ "$(listing)" == "$before" ]]'
check "--check exits 0 when installed" '"$PLUGIN/scripts/setup.sh" --check >/dev/null 2>&1'
check "--hook prints one ready line" '[[ "$("$PLUGIN/scripts/setup.sh" --hook)" == "iris-dev: tools ready in "* ]]'

# No jq on the machine: setup.sh reads the jq pin without jq (jq_pin), installs that jq first,
# then the rest. jq_pin must read what jq reads, for every platform.
# jq_pin and jq, for every platform (CRs dropped: jq.exe ends its lines with CRLF without -b).
jq_pin_vs_jq() (
  for p in $(jq -r ".jq.assets | keys[]" "$PLUGIN/versions.json" | tr -d '\r'); do
    a=$(source "$PLUGIN/scripts/common.sh" && jq_pin "$p")
    b=$(jq -r --arg p "$p" '.jq as $x | $x.assets[$p] as $a | ($x.url | sub("[{]version[}]"; $x.version) | sub("[{]asset[}]"; $a.name)) + " " + $a.sha256' "$PLUGIN/versions.json" | tr -d '\r')
    [[ "$a" == "$b" ]] || { echo "    $p: jq_pin '$a', jq '$b'"; exit 1; }
  done
)
check "jq_pin reads the jq pin as jq does, for every platform" 'jq_pin_vs_jq'
# The PATH without jq: directories that hold one are left out, except the system's own, which are
# replaced by a copy made of links to everything in them but jq.
nojq=""
IFS=: read -ra dirs <<<"$PATH"
for d in "${dirs[@]}"; do
  if [[ ! -e "$d/jq" && ! -e "$d/jq.exe" ]]; then nojq="$nojq:$d"
  elif [[ "$d" == /usr/bin || "$d" == /bin ]]; then
    mkdir -p "$WORK/shadow$d" && for f in "$d"/*; do [[ "${f##*/}" == jq ]] || ln -s "$f" "$WORK/shadow$d/" 2>/dev/null; done
    nojq="$nojq:$WORK/shadow$d"
  fi
done
cp -R "$PLUGIN" "$WORK/nojq-plugin"
jq --arg c "$CACHE" '.jq.url = "file://\($c)/{asset}"' "$PLUGIN/versions.json" | tr -d '\r' >"$WORK/nojq-plugin/versions.json"
export CLAUDE_PLUGIN_DATA="$WORK/data-nojq"
mkdir -p "$CLAUDE_PLUGIN_DATA/dl" && find "$CACHE" -maxdepth 1 -type f ! -name '*.part' ! -name 'jq-*' -exec cp {} "$CLAUDE_PLUGIN_DATA/dl/" \;
check "the test PATH has no jq" '! PATH="${nojq#:}" "$BASH" -c "command -v jq" >/dev/null'
check "no jq: setup installs the pinned jq, then the rest" 'PATH="${nojq#:}" "$WORK/nojq-plugin/scripts/setup.sh" >"$WORK/n1" 2>&1 && runs_jq'
grep -v "^ok" "$WORK/n1"

# A wrong pinned checksum must be refused, and the hook must still exit 0. The "download" is a
# file:// copy of the kept archive, so the checksum check runs on real bytes without network.
cp -R "$PLUGIN" "$WORK/tampered"
jq --arg c "$CACHE" '.["iris-interop-dev"].url = "file://\($c)/{asset}" | .["iris-interop-dev"].assets |= with_entries(.value.sha256 = ("0" * 64))' \
  "$PLUGIN/versions.json" >"$WORK/tampered/versions.json"
export CLAUDE_PLUGIN_DATA="$WORK/data2"
mkdir -p "$CLAUDE_PLUGIN_DATA/dl" && find "$CACHE" -maxdepth 1 -type f ! -name '*.part' -exec cp {} "$CLAUDE_PLUGIN_DATA/dl/" \;
check "wrong checksum refused" '! "$WORK/tampered/scripts/setup.sh" >"$WORK/t1" 2>&1 && grep -q "checksum mismatch" "$WORK/t1"'
check "wrong checksum leaves no iris-interop-dev" '[[ ! -e "$CLAUDE_PLUGIN_DATA/bin/iris-interop-dev" ]]'
check "--hook exits 0 and says not ready" 'out=$("$WORK/tampered/scripts/setup.sh" --hook); [[ $? -eq 0 && "$out" == *"tools not ready"* ]]'


# The first session starts the MCP server before uv is there; Claude Code records the failure and
# would skip the server in the next sessions. Once uv is installed, setup drops that one record.
export CLAUDE_CONFIG_DIR="$WORK/config"
mkdir -p "$CLAUDE_CONFIG_DIR" "$WORK/first/dl"
cp "$CACHE"/* "$WORK/first/dl/"
CACHEFILE="$CLAUDE_CONFIG_DIR/mcp-needs-auth-cache.json"
RECORD='{"plugin:iris-dev:iris":{"timestamp":1,"id":"a"},"other":{"timestamp":2}}'
echo "$RECORD" >"$CACHEFILE"
CLAUDE_PLUGIN_DATA="$WORK/first" "$PLUGIN/scripts/setup.sh" --hook >"$WORK/f1" 2>&1
check "a first install forgets the failed start" '[[ "$(tr -d "\r" <"$CACHEFILE")" == "{\"other\":{\"timestamp\":2}}" ]]'
echo "$RECORD" >"$CACHEFILE"
CLAUDE_PLUGIN_DATA="$WORK/first" "$PLUGIN/scripts/setup.sh" --hook >"$WORK/f2" 2>&1
check "with uv already there, the record stays" '[[ "$(cat "$CACHEFILE")" == "$RECORD" ]]'

echo "TESTS: $fails failed"
exit $((fails > 0))
