#!/bin/zsh
# sing-run-plugin: Registration-based plugin framework
#
# Plugin format:
#   Directory plugin:  <search-path>/<name>/init.zsh
#   Single-file plugin: <search-path>/<name>.zsh
#
# API for plugins:
#   sing_plugin <name> <description>     Register plugin
#   sing_hook <hook_name> <func_name>    Register hook handler
#   sing_source_fetcher <source> <func>  Register default subscription fetcher
#
# Available hooks:
#   pre_command   First handler returning 0 consumes the command
#   post_config   Pipeline: each handler's output feeds the next
#   status        Broadcast: all handlers called
#   status_count  Sum: all returned counts are summed
#   stop_all      Broadcast: called on `sing-run stop` (no args)
#   help          Broadcast: all handlers called

# =============================================================================
# Registry
# =============================================================================

typeset -gA _sing_plugin_registry=()
typeset -gA _sing_plugin_sources=()
typeset -gA _sing_source_fetchers=()

typeset -ga _sing_hooks_pre_command=()
typeset -ga _sing_hooks_post_config=()
typeset -ga _sing_hooks_status=()
typeset -ga _sing_hooks_status_count=()
typeset -ga _sing_hooks_stop_all=()
typeset -ga _sing_hooks_help=()

typeset -gi _sing_plugin_cmd_handled=0
typeset -gi _sing_plugin_cmd_status=0

# =============================================================================
# Plugin Search Paths
# =============================================================================

if [[ -z "${SING_PLUGIN_PATH+x}" ]]; then
  SING_PLUGIN_PATH=(
    "$SING_RUN_SCRIPT_DIR/plugins"
    "$SING_RUN_SCRIPT_DIR/custom"
    "$SING_RUN_DIR/plugins"
  )
fi

# =============================================================================
# Registration API
# =============================================================================

sing_plugin() {
  local name=$1 desc=$2
  _sing_plugin_registry[$name]="$desc"
  if [[ -n "${_sing_loading_plugin_path:-}" ]]; then
    _sing_plugin_sources[$name]="$_sing_loading_plugin_path"
  fi
}

sing_source_fetcher() {
  local source=$1 handler=$2
  _sing_source_fetchers[$source]="$handler"
}

# Optional helper for pre_command handlers to consume a command while
# preserving its real exit code (legacy handlers returning 0 still work).
sing_command_result() {
  _sing_plugin_cmd_handled=1
  _sing_plugin_cmd_status="${1:-0}"
  return 0
}

_sing_hook_append_unique() {
  local hook_name="$1" func_name="$2"
  case "$hook_name" in
    pre_command)  (( ${_sing_hooks_pre_command[(Ie)$func_name]} ))  || _sing_hooks_pre_command+=("$func_name") ;;
    post_config)  (( ${_sing_hooks_post_config[(Ie)$func_name]} ))  || _sing_hooks_post_config+=("$func_name") ;;
    status)       (( ${_sing_hooks_status[(Ie)$func_name]} ))       || _sing_hooks_status+=("$func_name") ;;
    status_count) (( ${_sing_hooks_status_count[(Ie)$func_name]} )) || _sing_hooks_status_count+=("$func_name") ;;
    stop_all)     (( ${_sing_hooks_stop_all[(Ie)$func_name]} ))     || _sing_hooks_stop_all+=("$func_name") ;;
    help)         (( ${_sing_hooks_help[(Ie)$func_name]} ))         || _sing_hooks_help+=("$func_name") ;;
    *) return 1 ;;
  esac
}

sing_hook() {
  local hook_name="$1" func_name="$2"
  if [[ -z "$hook_name" || -z "$func_name" ]]; then
    echo "sing_hook: usage: sing_hook <hook_name> <func_name>" >&2
    return 1
  fi
  if ! _sing_hook_append_unique "$hook_name" "$func_name"; then
    echo "sing_hook: unknown hook '${hook_name}'" >&2
    return 1
  fi
}

# =============================================================================
# Hook Dispatchers
# =============================================================================

_sing_plugin_pre_command() {
  local handler rc
  _sing_plugin_cmd_handled=0
  _sing_plugin_cmd_status=0
  for handler in "${_sing_hooks_pre_command[@]}"; do
    if "$handler" "$@"; then
      rc=0
    else
      rc=$?
    fi
    if (( _sing_plugin_cmd_handled )); then
      return 0
    fi
    if (( rc == 0 )); then
      _sing_plugin_cmd_handled=1
      _sing_plugin_cmd_status=0
      return 0
    fi
  done
  return 1
}

_sing_plugin_post_config() {
  local config="$1"; shift
  local handler next rc
  for handler in "${_sing_hooks_post_config[@]}"; do
    if next=$("$handler" "$config" "$@"); then
      rc=0
    else
      rc=$?
    fi
    if (( rc != 0 )); then
      echo "⚠️  插件钩子 $handler 执行失败 (exit $rc)，保留上一份配置" >&2
      continue
    fi
    if [[ -z "$next" ]]; then
      echo "⚠️  插件钩子 $handler 输出为空，保留上一份配置" >&2
      continue
    fi
    if command -v jq >/dev/null 2>&1 && ! printf "%s" "$next" | jq -e 'type == "object"' >/dev/null 2>&1; then
      echo "⚠️  插件钩子 $handler 输出不是合法 JSON 对象，保留上一份配置" >&2
      continue
    fi
    config="$next"
  done
  printf "%s\n" "$config"
}

_sing_plugin_status() {
  for handler in "${_sing_hooks_status[@]}"; do
    "$handler"
  done
}

_sing_plugin_status_count() {
  local total=0
  for handler in "${_sing_hooks_status_count[@]}"; do
    local count=$("$handler")
    if [[ -n "$count" && "$count" -gt 0 ]] 2>/dev/null; then
      total=$((total + count))
    fi
  done
  echo $total
}

_sing_plugin_stop_all() {
  for handler in "${_sing_hooks_stop_all[@]}"; do
    "$handler"
  done
}

_sing_plugin_help() {
  for handler in "${_sing_hooks_help[@]}"; do
    "$handler"
  done
}

# =============================================================================
# Plugin Loader
# =============================================================================

_sing_plugin_reset() {
  _sing_plugin_registry=()
  _sing_plugin_sources=()
  _sing_source_fetchers=()
  _sing_hooks_pre_command=()
  _sing_hooks_post_config=()
  _sing_hooks_status=()
  _sing_hooks_status_count=()
  _sing_hooks_stop_all=()
  _sing_hooks_help=()
  _sing_plugin_cmd_handled=0
  _sing_plugin_cmd_status=0
}

_sing_plugin_load_all() {
  _sing_plugin_reset
  local dir plugin_path plugin_name _sing_loading_plugin_path=""
  local -A loaded=()

  for dir in "${SING_PLUGIN_PATH[@]}"; do
    [[ -d "$dir" ]] || continue

    # Directory plugins: <dir>/<name>/init.zsh
    for plugin_path in "$dir"/*/init.zsh(N); do
      plugin_name="${${plugin_path:h}:t}"
      [[ -n "${loaded[$plugin_name]:-}" ]] && continue
      loaded[$plugin_name]="$plugin_path"
      SING_PLUGIN_DIR="${plugin_path:h}"
      _sing_loading_plugin_path="$plugin_path"
      source "$plugin_path"
    done

    # Single-file plugins: <dir>/<name>.zsh (skip init.zsh in subdirs)
    for plugin_path in "$dir"/*.zsh(N); do
      plugin_name="${${plugin_path:t}%.zsh}"
      [[ -n "${loaded[$plugin_name]:-}" ]] && continue
      loaded[$plugin_name]="$plugin_path"
      SING_PLUGIN_DIR="${plugin_path:h}"
      _sing_loading_plugin_path="$plugin_path"
      source "$plugin_path"
    done
  done

  unset SING_PLUGIN_DIR
}

_sing_plugin_short_path() {
  local p="$1"
  if [[ -n "${HOME:-}" && "$p" == "$HOME/"* ]]; then
    print -r -- "~/${p#$HOME/}"
  else
    print -r -- "$p"
  fi
}

# =============================================================================
# Plugin Management
# =============================================================================

_sing_plugin_list() {
  if [[ ${#_sing_plugin_registry} -eq 0 ]]; then
    echo "  没有已加载的插件"
    return
  fi

  local name desc src logical_path real_path pad=""
  local -i width=12
  for name in "${(@ok)_sing_plugin_registry}"; do
    (( ${#name} > width )) && width=${#name}
  done
  printf -v pad "%*s" "$width" ""

  for name in "${(@ok)_sing_plugin_registry}"; do
    desc="${_sing_plugin_registry[$name]}"
    printf "  \033[1m%-${width}s\033[0m  %s\n" "$name" "$desc"
    src="${_sing_plugin_sources[$name]:-}"
    if [[ -n "$src" ]]; then
      logical_path="${src:a}"
      real_path="${src:A}"
      if [[ "$real_path" != "$logical_path" ]]; then
        printf "  %s  \033[2m来源: %s -> %s\033[0m\n" \
          "$pad" \
          "$(_sing_plugin_short_path "$logical_path")" \
          "$(_sing_plugin_short_path "$real_path")"
      else
        printf "  %s  \033[2m来源: %s\033[0m\n" \
          "$pad" \
          "$(_sing_plugin_short_path "$logical_path")"
      fi
    fi
  done
}
