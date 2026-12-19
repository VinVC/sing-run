#!/bin/zsh
# CLI and template entry points for the shared on-disk rule sets.
SING_RUN_RULESET_DIR="$SING_RUN_DIR/rulesets"

_sing_ruleset_command() {
  local rc
  python3 -B "$SING_RUN_SCRIPT_DIR/scripts/ruleset.py" --directory "$SING_RUN_RULESET_DIR" "$@"
  rc=$?
  if [[ "${1:-}" == "update" ]]; then
    _sing_core_check_update
  fi
  return $rc
}

_sing_ruleset_ensure() {
  local file
  local timeout=30
  if [[ "${1:-}" == --timeout ]]; then
    timeout=$2
    shift 2
  fi
  for file in "$@"; do
    if [[ ! -s "$SING_RUN_RULESET_DIR/$file" ]]; then
      _sing_ruleset_command ensure --timeout "$timeout" "$@"
      return $?
    fi
  done
  return 0
}
