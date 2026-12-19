#!/bin/zsh
# Regression tests for manage_sources.py, `sing-run add-source`, and `sing-run remove-source`.

set -euo pipefail

REPO_DIR="${0:A:h:h}"
TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT

zsh -n "$REPO_DIR/sing-run-source.sh"
zsh -n "$REPO_DIR/sing-run.sh"
python3 -m py_compile "$REPO_DIR/scripts/manage_sources.py"

# 1. Direct manage_sources.py tests
python3 - "$REPO_DIR/scripts/manage_sources.py" "$TMP_ROOT" <<'PY'
import json
import os
import stat
import subprocess
import sys
from pathlib import Path

script = sys.argv[1]
root = Path(sys.argv[2])
sources = root / "sources-unit.sh"

def run(*args, expect=0):
    res = subprocess.run(["python3", script, *args], capture_output=True, text=True)
    if res.returncode != expect:
        raise AssertionError(f"args={args} rc={res.returncode} (expected {expect})\nstdout={res.stdout}\nstderr={res.stderr}")
    return res

# Create new sources.sh with special chars in URL
tricky_url = "https://example.com/sub?a=1&b=$USER&c=it's!#frag"
run("add", "--file", str(sources), "--code", "alpha", "--name", "Alpha Net", "--url", tricky_url)
mode = stat.S_IMODE(sources.stat().st_mode)
assert mode == 0o600, f"expected 0600, got {oct(mode)}"

items = json.loads(run("list", "--file", str(sources)).stdout)
assert items == [{"name": "Alpha Net", "code": "alpha", "url": tricky_url}], f"items={items}"

# Duplicate rejected without --replace
run("add", "--file", str(sources), "--code", "alpha", "--name", "Dup", "--url", "https://dup.test", expect=2)

# Replace updates in place
run("add", "--file", str(sources), "--code", "alpha", "--name", "Alpha V2", "--url", "https://v2.test", "--replace")
items = json.loads(run("list", "--file", str(sources)).stdout)
assert items == [{"name": "Alpha V2", "code": "alpha", "url": "https://v2.test"}], f"items={items}"

# Preserve comments & unrelated settings & remove single line
custom = root / "sources-comments.sh"
custom.write_text(
    '#!/bin/zsh\n'
    '# top comment\n'
    'SING_RUN_SOURCE_DEFS=(\n'
    '  "One | one | https://one.test"  # inline comment\n'
    '  # commented out\n'
    '  "Two | two | https://two.test"\n'
    ')\n'
    'SING_RUN_NODE_FILTER_PATTERN="keep-me"\n',
    encoding="utf-8",
)
os.chmod(custom, 0o640)
run("add", "--file", str(custom), "--code", "three", "--name", "Three", "--url", "")
run("remove", "--file", str(custom), "--code", "one")
text = custom.read_text(encoding="utf-8")
assert "# top comment" in text
assert "# commented out" in text
assert 'SING_RUN_NODE_FILTER_PATTERN="keep-me"' in text
assert "one.test" not in text
assert stat.S_IMODE(custom.stat().st_mode) == 0o640
items = json.loads(run("list", "--file", str(custom)).stdout)
assert [x["code"] for x in items] == ["two", "three"], f"items={items}"

# Empty array
empty = root / "sources-empty.sh"
empty.write_text("SING_RUN_SOURCE_DEFS=()\n", encoding="utf-8")
run("add", "--file", str(empty), "--code", "solo", "--name", "Solo", "--url", "https://solo.test")
run("remove", "--file", str(empty), "--code", "solo")
assert json.loads(run("list", "--file", str(empty)).stdout) == []

# Single-line array
single = root / "sources-single.sh"
single.write_text('SING_RUN_SOURCE_DEFS=("A | a | https://a.test" "B | b | https://b.test")\n', encoding="utf-8")
run("remove", "--file", str(single), "--code", "a")
assert [x["code"] for x in json.loads(run("list", "--file", str(single)).stdout)] == ["b"]

# Invalid inputs
run("add", "--file", str(empty), "--code", "all", "--name", "All", expect=2)
run("add", "--file", str(empty), "--code", "../bad", "--name", "Bad", expect=2)
run("add", "--file", str(empty), "--code", "ok", "--name", "Bad|Name", expect=2)
run("remove", "--file", str(empty), "--code", "missing", expect=1)

print("PASS: manage_sources.py")
PY

# 2. End-to-end zsh CLI tests (isolated from real user config and plugins)
zsh -f -c '
set -euo pipefail
REPO_DIR="$1"
TMP_ROOT="$2"

export SING_RUN_DIR="$TMP_ROOT/home"
export SING_RUN_SOURCES_FILE="$TMP_ROOT/sources.sh"
export SING_RUN_PROXIES_DIR="$TMP_ROOT/proxies"
export SING_RUN_INSTANCES_DIR="$TMP_ROOT/instances"
SING_PLUGIN_PATH=("$TMP_ROOT/no-plugins")
mkdir -p "$SING_RUN_DIR" "$SING_RUN_PROXIES_DIR" "$SING_RUN_INSTANCES_DIR" "$TMP_ROOT/no-plugins"

source "$REPO_DIR/sing-run.sh"

# Sample Clash YAML file for --file import
sample_yaml="$TMP_ROOT/sample.yaml"
cat > "$sample_yaml" <<YAML
proxies:
  - name: "日本 Test 1"
    type: ss
    server: 1.2.3.4
    port: 443
    cipher: aes-256-gcm
    password: secret
YAML

# Invalid date fails before creating sources.sh
set +e
sing-run add-source demo "Demo" --file "$sample_yaml" --date 2027-99-99 2>/dev/null
rc=$?
set -e
[[ "$rc" == "2" && ! -f "$SING_RUN_SOURCES_FILE" ]] || { echo "FAIL: bad date should fail fast"; exit 1; }

# add-source with --file and --date
sing-run add-source demo "Demo Provider" --file "$sample_yaml" --date 2027-01-31 >/dev/null
[[ -f "$SING_RUN_SOURCES_FILE" ]] || { echo "FAIL: sources.sh not created"; exit 1; }
[[ -f "$SING_RUN_PROXIES_DIR/proxies-demo.yaml" ]] || { echo "FAIL: proxies-demo.yaml not created"; exit 1; }
[[ -f "$SING_RUN_DIR/subscription-expiry/demo.date" ]] || { echo "FAIL: expiry file not created"; exit 1; }
_sing_source_is_valid "demo" || { echo "FAIL: demo not loaded in memory"; exit 1; }

# add-source duplicate rejected without --force
set +e
sing-run add-source demo "Demo Dup" --no-update 2>/dev/null
rc=$?
set -e
[[ "$rc" == "2" ]] || { echo "FAIL: duplicate should return 2, got $rc"; exit 1; }

# add-source --force replaces display name
sing-run add-source demo "Demo V2" --no-update --force >/dev/null
[[ "$(_sing_source_get_name demo)" == "Demo V2" ]] || { echo "FAIL: expected Demo V2"; exit 1; }

# Add a second source to ensure selective removal leaves it untouched
sing-run add-source keep "Keep Me" --no-update >/dev/null

# Prepare node-check cache and stale instance source.txt
mkdir -p "$SING_RUN_DIR/node-checks/demo" "$SING_RUN_INSTANCES_DIR/jp/state"
echo "{}" > "$SING_RUN_DIR/node-checks/demo/jp.json"
echo "demo" > "$SING_RUN_INSTANCES_DIR/jp/state/source.txt"

# Mock no running instances by default so host sing-box processes do not affect tests
_sing_instance_is_running() { return 1; }

# remove-source without -y refuses in non-TTY
set +e
sing-run remove-source demo </dev/null 2>/dev/null
rc=$?
set -e
[[ "$rc" == "2" ]] || { echo "FAIL: non-TTY remove without -y should return 2, got $rc"; exit 1; }
[[ -f "$SING_RUN_PROXIES_DIR/proxies-demo.yaml" ]] || { echo "FAIL: file deleted despite refusal"; exit 1; }

# remove-source refuses when running instance uses the source
_sing_instance_is_running() { [[ "$1" == "jp" ]]; }
set +e
sing-run remove-source demo -y 2>/dev/null
rc=$?
set -e
[[ "$rc" == "1" ]] || { echo "FAIL: remove while running should return 1, got $rc"; exit 1; }

# remove-source --keep-files keeps proxies yaml
_sing_instance_is_running() { return 1; }
sing-run remove-source demo -y --keep-files >/dev/null
[[ -f "$SING_RUN_PROXIES_DIR/proxies-demo.yaml" ]] || { echo "FAIL: --keep-files deleted yaml"; exit 1; }
[[ ! -f "$SING_RUN_INSTANCES_DIR/jp/state/source.txt" ]] || { echo "FAIL: stale source.txt not removed"; exit 1; }
_sing_source_is_valid "demo" && { echo "FAIL: demo should be removed from memory"; exit 1; }
_sing_source_is_valid "keep" || { echo "FAIL: keep should remain"; exit 1; }

# rm-source alias cleans leftover files even after entry is already gone from sources.sh
sing-run rm-source demo -y >/dev/null
[[ ! -f "$SING_RUN_PROXIES_DIR/proxies-demo.yaml" ]] || { echo "FAIL: leftover yaml not deleted"; exit 1; }
[[ ! -f "$SING_RUN_DIR/subscription-expiry/demo.date" ]] || { echo "FAIL: expiry file not deleted"; exit 1; }
[[ ! -d "$SING_RUN_DIR/node-checks/demo" ]] || { echo "FAIL: node-checks dir not deleted"; exit 1; }
_sing_source_is_valid "keep" || { echo "FAIL: keep should still remain"; exit 1; }

# remove-source --force succeeds even while mocked running instance uses it
sing-run add-source live "Live" --no-update >/dev/null
echo "live" > "$SING_RUN_INSTANCES_DIR/tw/state/source.txt" 2>/dev/null || { mkdir -p "$SING_RUN_INSTANCES_DIR/tw/state"; echo "live" > "$SING_RUN_INSTANCES_DIR/tw/state/source.txt"; }
_sing_instance_is_running() { [[ "$1" == "tw" ]]; }
sing-run remove-source live --force 2>/dev/null >/dev/null
! _sing_source_is_valid "live" || { echo "FAIL: live should be removed"; exit 1; }

# Special URL characters stay intact when sourced back by zsh
sing-run add-source spec "Special" "https://example.com/sub?a=1&b=\$DOLLAR&c=it'\''s" --no-update >/dev/null
[[ "${SING_RUN_SOURCE_UPDATE_URL[spec]}" == "https://example.com/sub?a=1&b=\$DOLLAR&c=it'\''s" ]] || {
  echo "FAIL: URL round-trip mismatch: ${SING_RUN_SOURCE_UPDATE_URL[spec]}"
  exit 1
}

echo "PASS: add-source / remove-source CLI"
' _ "$REPO_DIR" "$TMP_ROOT"

echo "ALL SOURCE MANAGEMENT TESTS PASSED"
