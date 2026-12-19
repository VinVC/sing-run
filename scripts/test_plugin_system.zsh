#!/bin/zsh
# Regression tests for sing-run-plugin.sh and plugin exit-code / config safety.

set -euo pipefail

REPO_DIR="${0:A:h:h}"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [[ "$expected" != "$actual" ]]; then
    fail "$msg (expected='$expected', actual='$actual')"
  fi
}

# 1. Core plugin framework tests
zsh -f -c '
set -euo pipefail
REPO_DIR="$1"
TMP_ROOT="$2"

mkdir -p "$TMP_ROOT/p1/dup" "$TMP_ROOT/p2/dup" "$TMP_ROOT/p1/chain"
cat > "$TMP_ROOT/p1/dup/init.zsh" <<EOF
sing_plugin "dup" "First wins"
_dup_count() { echo 1; }
sing_hook status_count _dup_count
sing_hook status_count _dup_count
EOF
cat > "$TMP_ROOT/p2/dup/init.zsh" <<EOF
sing_plugin "dup" "Should be shadowed"
_dup_shadow_count() { echo 9; }
sing_hook status_count _dup_shadow_count
EOF
cat > "$TMP_ROOT/p1/chain/init.zsh" <<EOF
sing_plugin "chain" "Synthetic hooks"
_chain_cmd_legacy() {
  [[ "\$1" == "legacy" ]] || return 1
  echo "legacy-ok"
  return 0
}
_chain_cmd_fail() {
  [[ "\$1" == "boom" ]] || return 1
  echo "boom-ran"
  sing_command_result 42
  return 0
}
_chain_cmd_ok() {
  [[ "\$1" == "ok" ]] || return 1
  sing_command_result 0
  return 0
}
_chain_post_fail() {
  echo "ignored stdout"
  echo "handler failed" >&2
  return 1
}
_chain_post_empty() {
  return 0
}
_chain_post_bad_json() {
  echo "not json"
}
_chain_post_array() {
  echo "[]"
}
_chain_post_ok() {
  printf "%s" "\$1" | jq ". + {chained: true}"
}
sing_hook pre_command _chain_cmd_legacy
sing_hook pre_command _chain_cmd_fail
sing_hook pre_command _chain_cmd_ok
sing_hook post_config _chain_post_fail
sing_hook post_config _chain_post_empty
sing_hook post_config _chain_post_bad_json
sing_hook post_config _chain_post_array
sing_hook post_config _chain_post_ok
EOF

SING_RUN_SCRIPT_DIR="$REPO_DIR"
SING_RUN_DIR="$TMP_ROOT/data"
SING_PLUGIN_PATH=("$TMP_ROOT/p1" "$TMP_ROOT/p2")
source "$REPO_DIR/sing-run-plugin.sh"
_sing_plugin_load_all

# Duplicate registration & reload safety
[[ "${_sing_plugin_registry[dup]}" == "First wins" ]] || { echo "FAIL: plugin precedence"; exit 1; }
[[ "$(_sing_plugin_status_count)" == "1" ]] || { echo "FAIL: duplicate hook / shadow plugin count=$(_sing_plugin_status_count)"; exit 1; }
_sing_plugin_load_all
[[ "$(_sing_plugin_status_count)" == "1" ]] || { echo "FAIL: reload duplicated hooks"; exit 1; }

# Unknown / empty hook validation (no eval)
sing_hook unknown_hook foo 2>/dev/null && { echo "FAIL: unknown hook should fail"; exit 1; }
sing_hook "" foo 2>/dev/null && { echo "FAIL: empty hook should fail"; exit 1; }
sing_hook status "" 2>/dev/null && { echo "FAIL: empty func should fail"; exit 1; }

# pre_command exit code propagation (do not use $(...) which forks a subshell)
_sing_plugin_pre_command legacy > "$TMP_ROOT/legacy.out"
[[ "$(cat "$TMP_ROOT/legacy.out")" == "legacy-ok" && "$_sing_plugin_cmd_status" == "0" ]] || { echo "FAIL: legacy pre_command"; exit 1; }

_sing_plugin_pre_command boom > "$TMP_ROOT/boom.out"
[[ "$(cat "$TMP_ROOT/boom.out")" == "boom-ran" && "$_sing_plugin_cmd_status" == "42" ]] || { echo "FAIL: consumed+failed pre_command status=$_sing_plugin_cmd_status"; exit 1; }

_sing_plugin_pre_command ok
[[ "$_sing_plugin_cmd_status" == "0" ]] || { echo "FAIL: consumed+ok pre_command"; exit 1; }

_sing_plugin_pre_command unhandled && { echo "FAIL: unhandled should return 1"; exit 1; }

# post_config validation and fallback
err_file="$TMP_ROOT/post.err"
cfg_out="$(_sing_plugin_post_config "{\"base\":1}" "tun" "true" 2>"$err_file")"
printf "%s" "$cfg_out" | jq -e ".base == 1 and .chained == true" >/dev/null || { echo "FAIL: post_config output=$cfg_out"; exit 1; }
[[ "$(grep -c "保留上一份配置" "$err_file")" == "4" ]] || { echo "FAIL: expected 4 warnings, got: $(cat "$err_file")"; exit 1; }

# Plugin source path display (regular and symlinked plugin)
_sing_plugin_load_all
[[ "${_sing_plugin_sources[dup]}" == "$TMP_ROOT/p1/dup/init.zsh" ]] || { echo "FAIL: dup source=${_sing_plugin_sources[dup]:-}"; exit 1; }
[[ "${_sing_plugin_sources[chain]}" == "$TMP_ROOT/p1/chain/init.zsh" ]] || { echo "FAIL: chain source=${_sing_plugin_sources[chain]:-}"; exit 1; }
list_out="$(_sing_plugin_list)"
[[ "$list_out" == *"来源:"*"p1/dup/init.zsh"* ]] || { echo "FAIL: _sing_plugin_list missing dup source: $list_out"; exit 1; }
mkdir -p "$TMP_ROOT/link-target/sym"
cat > "$TMP_ROOT/link-target/sym/init.zsh" <<EOF
sing_plugin "sym" "Symlink test"
EOF
ln -s "$TMP_ROOT/link-target/sym" "$TMP_ROOT/p1/sym"
_sing_plugin_load_all
sym_out="$(_sing_plugin_list)"
[[ "$sym_out" == *"p1/sym/init.zsh -> "*"link-target/sym/init.zsh"* ]] || { echo "FAIL: symlink source arrow missing: $sym_out"; exit 1; }
rm -rf "$TMP_ROOT/p1/sym" "$TMP_ROOT/link-target"

echo "PASS: plugin framework"
' _ "$REPO_DIR" "$TMP_ROOT"

# 2. sing-run() passes through real plugin failure exit code
zsh -f -c '
set -euo pipefail
REPO_DIR="$1"
TMP_ROOT="$2"
mkdir -p "$TMP_ROOT/plugins/failcmd"
cat > "$TMP_ROOT/plugins/failcmd/init.zsh" <<EOF
sing_plugin "failcmd" "Exit code test"
_failcmd_pre() {
  [[ "\$1" == "failcmd" ]] || return 1
  sing_command_result 7
  return 0
}
sing_hook pre_command _failcmd_pre
EOF

SING_PLUGIN_PATH=("$TMP_ROOT/plugins")
source "$REPO_DIR/sing-run.sh"
set +e
sing-run failcmd >/dev/null
rc=$?
set -e
[[ "$rc" == "7" ]] || { echo "FAIL: sing-run should return 7, got $rc"; exit 1; }
echo "PASS: sing-run exit code passthrough"
' _ "$REPO_DIR" "$TMP_ROOT"

echo "ALL PLUGIN SYSTEM TESTS PASSED"
