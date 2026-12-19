#!/bin/zsh
# sing-run: Independent sing-box TUN manager
# Native implementation without external dependencies

# =============================================================================
# Configuration
# =============================================================================

SING_RUN_DIR="$HOME/.sing-run"

# =============================================================================
# Load Modules
# =============================================================================

# Get the directory where this script is located
# Use %x to get sourced script path in zsh
SING_RUN_SCRIPT_DIR="${${(%):-%x}:A:h}"

# Load user source configuration (must be before other modules)
if [[ -f "$SING_RUN_SCRIPT_DIR/sources.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sources.sh"
else
  echo "警告: 未找到源配置文件 $SING_RUN_SCRIPT_DIR/sources.sh" >&2
  echo "请复制 sources.sh.example 为 sources.sh 并配置:" >&2
  echo "  cp $SING_RUN_SCRIPT_DIR/sources.sh.example $SING_RUN_SCRIPT_DIR/sources.sh" >&2
fi

# Source the system utilities module
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-system.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-system.sh"
else
  echo "错误: 无法加载 sing-run-system.sh 模块" >&2
fi

# Source the rules management module
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-rules.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-rules.sh"
else
  echo "错误: 无法加载 sing-run-rules.sh 模块" >&2
fi

source "$SING_RUN_SCRIPT_DIR/sing-run-ruleset.sh"

# Source the template processing module
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-template.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-template.sh"
else
  echo "错误: 无法加载 sing-run-template.sh 模块" >&2
fi

# Source the region management module
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-region.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-region.sh"
else
  echo "错误: 无法加载 sing-run-region.sh 模块" >&2
fi

# Source the instance management module
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-instance.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-instance.sh"
else
  echo "错误: 无法加载 sing-run-instance.sh 模块" >&2
fi

# Source the source management module (load after instance to access state dirs)
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-source.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-source.sh"
else
  echo "错误: 无法加载 sing-run-source.sh 模块" >&2
fi

# Source node health check module
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-node-check.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-node-check.sh"
else
  echo "错误: 无法加载 sing-run-node-check.sh 模块" >&2
fi

# Load plugin framework and discover plugins from SING_PLUGIN_PATH
if [[ -f "$SING_RUN_SCRIPT_DIR/sing-run-plugin.sh" ]]; then
  source "$SING_RUN_SCRIPT_DIR/sing-run-plugin.sh"
  _sing_plugin_load_all
else
  echo "错误: 无法加载 sing-run-plugin.sh 模块" >&2
fi

# =============================================================================
# Help
# =============================================================================

_sing_run_show_help() {
  cat << 'EOF'
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
                    sing-run - sing-box TUN Manager                       
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

核心概念:
  每个实例 = (区域, 源, 节点索引)
  一个区域只能运行一个实例
  所有操作都基于区域

基础命令:
  sing-run                          # 交互式选择区域
  sing-run <区域>                   # 启动/重启指定区域
  sing-run <区域> [选项]            # 启动并设置源/节点
  sing-run stop [区域]              # 停止实例
  sing-run restart [区域]           # 重启实例（保持当前模式）
  sing-run restore                  # 恢复上次运行的区域和节点
  sing-run status                   # 查看所有实例

启动实例:
  sing-run jp                       # 启动日本（使用保存的源和节点）
  sing-run jp --source <源>         # 日本使用指定源
  sing-run jp --node 2              # 日本使用节点 2
  sing-run jp --tun                 # 启用 TUN 透明代理（全局路由）
  sing-run jp --source <源> --node 2 # 完整指定

节点操作（必须指定区域）:
  sing-run jp --node next           # 日本切换下一个节点
  sing-run jp --node prev           # 日本切换上一个节点
  sing-run jp --node 5              # 日本切换到节点 5
  sing-run jp --nodes               # 列出日本的所有节点
  sing-run jp --check-nodes         # 检测所有源的日本节点可用性与延迟

源操作（必须指定区域）:
  sing-run jp --source <源>         # 日本切换指定源
  sing-run sources                  # 查看可用源

停止实例:
  sing-run stop jp                  # 停止日本实例
  sing-run stop                     # 停止所有实例
  sing-run -x                       # 停止所有实例（兼容 sing-tun）
  sing-run untun                    # 关闭 TUN 透明代理（自动重启）

重启实例:
  sing-run restart jp               # 重启日本实例（保持 TUN/代理模式）
  sing-run restart                  # 重启所有运行中的实例

恢复上次运行:
  sing-run restore                  # 拉起上次一起运行的区域，并恢复源、节点和 TUN

查看信息:
  sing-run status                   # 查看所有运行的实例
                                    # 🌐 符号表示启用了透明代理
  sing-run regions                  # 列出所有可用区域
  sing-run sources                  # 列出所有可用源

应用:
  sing-run chatgpt [区域] [-r]      # 用该区域的 HTTP 代理启动 ChatGPT，默认 jp
                                    # 已挂同代理时直接唤出窗口；-r/--restart 重启
  sing-run t3 [区域] [-r]           # 用该区域的 HTTP 代理启动 T3 Code，默认 jp
                                    # 已挂同代理时直接唤出窗口；-r/--restart 重启
  sing-run antigravity [区域] [-r]  # 用该区域的 HTTP 代理启动 Antigravity，默认 jp
                                    # 已挂同代理时直接唤出窗口；-r/--restart 重启
  sing-run codex [区域]             # 用该区域的 HTTP 代理单独启动 Codex
                                    # 默认 tw，只作用于 Codex 进程

维护:
  sing-run add-source [命令标识] [备注名] [URL]  # 一键添加订阅源并拉取节点
  sing-run remove-source <命令标识> [-y]        # 一键清除订阅源及相关缓存
  sing-run update-nodes              # 更新所有源的节点列表
  sing-run update-nodes <源>        # 更新指定源的节点列表
  sing-run update-nodes <源> --url <URL>  # 从指定 URL 更新
  sing-run update-nodes <源> --file <文件> # 从本地文件更新
  sing-run update-date <源> YYYY-MM-DD   # 手动记录订阅到期日期

域名规则管理:
  sing-run --rules                  # 显示自定义域名规则
  sing-run --add-proxy <domain>     # 添加域名到代理列表
  sing-run --add-direct <domain>    # 添加域名到直连列表（本地 DNS + 直连）
  sing-run --del-rule <domain>      # 删除域名规则
  sing-run ruleset [status]         # 查看本地库和定时状态
  sing-run ruleset update           # 一键更新域名库和 IP 库
  sing-run ruleset auto on [--at HH:MM] | off
  sing-run ruleset match <域名或IP> # 离线列出所有命中的库

插件:
  sing-run plugin                   # 查看已加载的插件
EOF
  local has_plugins=${#_sing_plugin_registry}
  if [[ $has_plugins -gt 0 ]]; then
    echo ""
    echo "  已加载的插件命令 (sing-run <命令> -h 查看详情):"
    _sing_plugin_help
  fi
  cat << 'EOF'

可用地区:
  tw    台湾      hk    香港      jp    日本
  sg    新加坡    usa   美国      in    印度
  kr    韩国      uk    英国      de    德国
  ca    加拿大    au    澳大利亚  fr    法国
  ru    俄罗斯    tr    土耳其    ar    阿根廷
  ua    乌克兰

示例工作流:
  1. sing-run                       # 交互式选择并启动
  2. sing-run jp                    # 启动日本实例
  3. sing-run usa                   # 同时启动美国实例
  4. sing-run jp --node next        # 日本切换节点
  5. sing-run status                # 查看所有实例状态
  6. sing-run stop usa              # 停止美国，保留日本
  7. sing-run stop                  # 停止全部，保留上次运行记录
  8. sing-run restore               # 一键恢复上次的区域和节点

说明:
  • 每个区域有独立的 TUN 接口、IP 和端口
  • 每个区域可以配置不同的源
  • 域名规则对所有实例生效
  • 一个区域同时只能运行一个实例
  
重要提示:
  • 首次启动需等待 10-30 秒下载路由规则集
  • 使用 --tun 会自动重启实例
  • 查看日志: tail -f ~/.sing-run/instances/<region>/logs/sing-box.log

资源分配:
  • TUN 接口: 动态分配 (从 utun6 开始，自动查找可用接口)
  • IP 地址:   172.19.X.1/30 (X 根据区域编号计算)
  • 端口分配:
    usa → SOCKS: 7800, HTTP: 7801
    jp  → SOCKS: 7810, HTTP: 7811
    hk  → SOCKS: 7820, HTTP: 7821
    tw  → SOCKS: 7830, HTTP: 7831
    sg  → SOCKS: 7840, HTTP: 7841
    ... (其他区域以此类推，每区域间隔 10)

EOF
}

# =============================================================================
# Helper Functions
# =============================================================================

# Handle region-specific commands
_sing_run_handle_region() {
  local region="$1"
  shift
  
  # Parse region-specific arguments
  local source_arg=""
  local node_arg=""
  local auto_route_arg=""
  local check_url=""
  local check_timeout=8
  local check_limit=0
  local check_concurrency=4
  local check_help=""
  local action="start"
  
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --source)
        source_arg="$2"
        shift 2
        ;;
      --node)
        node_arg="$2"
        shift 2
        ;;
      --tun)
        auto_route_arg="true"
        shift
        ;;
      nodes|--nodes)
        action="list_nodes"
        shift
        ;;
      check-nodes|--check-nodes)
        action="check_nodes"
        shift
        ;;
      --url)
        check_url="$2"
        shift 2
        ;;
      --timeout)
        check_timeout="$2"
        shift 2
        ;;
      --limit)
        check_limit="$2"
        shift 2
        ;;
      --concurrency)
        check_concurrency="$2"
        shift 2
        ;;
      -h|--help)
        check_help="true"
        shift
        ;;
      *)
        shift
        ;;
    esac
  done
  
  case "$action" in
    start)
      # Set source if specified
      if [[ -n "$source_arg" ]]; then
        _sing_source_set_instance "$region" "$source_arg"
        if [[ $? -ne 0 ]]; then
          return 1
        fi
      fi
      
      # Set node if specified
      if [[ -n "$node_arg" ]]; then
        _sing_instance_set_node "$region" "$node_arg"
        if [[ $? -ne 0 ]]; then
          return 1
        fi
      fi
      
      # If node or source changed on a running instance, restart it
      local need_restart=""
      if _sing_instance_is_running "$region"; then
        if [[ -n "$node_arg" || -n "$source_arg" ]]; then
          need_restart="true"
        fi
      fi
      
      if [[ -n "$need_restart" ]]; then
        # Preserve existing auto_route state if not explicitly set
        if [[ -z "$auto_route_arg" ]]; then
          local auto_route_file="$SING_RUN_INSTANCES_DIR/$region/state/auto_route.txt"
          if [[ -f "$auto_route_file" ]] && [[ "$(cat "$auto_route_file")" == "true" ]]; then
            auto_route_arg="true"
          fi
        fi
        
        echo "🔄 重启 $region 实例..."
        _sing_instance_stop "$region"
      fi
      
      # Start the instance
      _sing_instance_start "$region" "" "$auto_route_arg"
      ;;
    list_nodes)
      _sing_run_list_nodes "$region"
      ;;
    check_nodes)
      if [[ "$check_help" == "true" ]]; then
        _sing_node_check_help
      else
        _sing_node_check_run "$region" "$source_arg" "$check_url" "$check_timeout" "$check_limit" "$check_concurrency"
      fi
      ;;
  esac
}

# Disable auto-route on whichever instance has it, restart without
_sing_run_disable_auto_route() {
  local found=0
  
  for region in "${(k)SING_RUN_REGIONS[@]}"; do
    local auto_route_file="$SING_RUN_INSTANCES_DIR/$region/state/auto_route.txt"
    if [[ -f "$auto_route_file" ]] && [[ "$(cat "$auto_route_file")" == "true" ]] && _sing_instance_is_running "$region"; then
      found=1
      echo "🔄 关闭 $region 的 TUN 代理，重启中..."
      _sing_instance_stop "$region"
      echo "false" > "$auto_route_file"
      _sing_instance_start "$region" "" ""
    fi
  done
  
  if [[ $found -eq 0 ]]; then
    if type _sing_instance_any_tun_running >/dev/null 2>&1 &&
       ! _sing_instance_any_tun_running &&
       type _sing_system_restore_tun_dns >/dev/null 2>&1; then
      _sing_system_restore_tun_dns
    fi
    echo "当前没有实例启用 TUN 代理"
  fi
}

# Prompt user to restart running instances after rule changes
_sing_run_prompt_restart() {
  # Check if any instances are running
  local running_regions=()
  for region in "${(k)SING_RUN_REGIONS[@]}"; do
    if _sing_instance_is_running "$region"; then
      running_regions+=("$region")
    fi
  done
  
  if [[ ${#running_regions[@]} -eq 0 ]]; then
    return 0
  fi
  
  echo ""
  echo "当前有 ${#running_regions[@]} 个运行中的实例: ${running_regions[*]}"
  echo -n "是否重启使规则生效? [y/N] "
  
  local answer
  read -r answer
  
  if [[ "$answer" == "y" || "$answer" == "Y" ]]; then
    echo ""
    _sing_instance_restart_all
  fi
}

# Handle domain rule commands
_sing_run_handle_rules() {
  local cmd="$1"
  shift
  
  local result=0
  case "$cmd" in
    --rules)
      _sing_rules_list
      return
      ;;
    --add-proxy)
      _sing_rules_add_proxy "$1"
      result=$?
      ;;
    --add-direct)
      _sing_rules_add_direct "$1"
      result=$?
      ;;
    --del-rule)
      _sing_rules_delete "$1"
      result=$?
      ;;
    *)
      echo "错误: 未知的规则命令 '$cmd'"
      return 1
      ;;
  esac
  
  # If rule change succeeded, offer to restart running instances
  if [[ $result -eq 0 ]]; then
    _sing_run_prompt_restart
  fi
  
  return $result
}

# Launch Codex with one instance's HTTP proxy.
# The proxy is applied only to that process. System proxy, launchd
# environment, and other sing-run instances are left unchanged.
_sing_run_codex() {
  _sing_run_proxy_app codex tw true "$@"
}

_sing_run_chatgpt() {
  _sing_run_proxy_app chatgpt jp false "$@"
}

_sing_run_t3() {
  _sing_run_proxy_app t3 jp false "$@"
}

_sing_run_antigravity() {
  _sing_run_proxy_app antigravity jp false "$@"
}

_sing_run_proxy_app_binary() {
  if [[ "$1" == "t3" ]]; then
    local app
    for app in "/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)" \
               "/Applications/T3 Code.app/Contents/MacOS/T3 Code"; do
      if [[ -x "$app" ]]; then
        print -r -- "$app"
        return 0
      fi
    done
    return 1
  elif [[ "$1" == "antigravity" ]]; then
    print -r -- "/Applications/Antigravity.app/Contents/MacOS/Antigravity"
  else
    print -r -- "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
  fi
}

_sing_run_proxy_app_cmdline() {
  ps -p "$1" -o command= 2>/dev/null
}

_sing_run_proxy_app_is_pid_alive() {
  ps -p "$1" >/dev/null 2>&1
}

_sing_run_proxy_app_activate() {
  local app="$1"
  local app_bundle="${app%/Contents/MacOS/*}"
  if [[ "$app_bundle" != "$app" && -d "$app_bundle" ]]; then
    open -a "$app_bundle"
  else
    open "$app"
  fi
}

_sing_run_proxy_app_quit() {
  local _app="$1" pid="$2"
  kill -TERM "$pid" 2>/dev/null || true
}

_sing_run_proxy_app() {
  local app_command="$1" default_region="$2" allow_quit="$3"
  shift 3
  local app_label="ChatGPT"
  [[ "$app_command" == "codex" ]] && app_label="Codex"
  [[ "$app_command" == "t3" ]] && app_label="T3 Code"
  [[ "$app_command" == "antigravity" ]] && app_label="Antigravity"

  local region="" force_restart="false" show_help="false" arg=""
  local -a pos_args=()
  for arg in "$@"; do
    case "$arg" in
      -h|--help)
        show_help="true"
        ;;
      -r|--restart)
        force_restart="true"
        ;;
      -*)
        echo "错误: 未知选项 '$arg'。用法: sing-run $app_command [区域] [--restart]"
        return 1
        ;;
      *)
        pos_args+=("$arg")
        ;;
    esac
  done

  if [[ "$show_help" == "true" ]]; then
    cat << EOF
用法: sing-run $app_command [区域] [-r|--restart]

用指定区域正在监听的 HTTP 代理启动 $app_label。
默认区域是 $default_region。为客户端设置 HTTP_PROXY / HTTPS_PROXY，
并用 --proxy-server 覆盖界面层的 HTTPS / WebSocket 代理。
不修改系统代理、登录会话环境变量，也不启动、停止或重启任何代理实例。

选项:
  -r, --restart   若 $app_label 已在运行，自动退出并用指定区域代理重新启动

示例:
  sing-run $app_command
  sing-run $app_command usa
  sing-run $app_command usa --restart
EOF
    if [[ "$allow_quit" == "false" ]]; then
      echo "若 $app_label 已在使用相同代理后台运行，将直接唤出窗口；若代理不同，请先退出或加 --restart。"
    fi
    return 0
  fi

  if [[ ${#pos_args[@]} -gt 1 ]]; then
    echo "错误: 参数过多。用法: sing-run $app_command [区域] [--restart]"
    return 1
  fi
  region="${pos_args[1]:-$default_region}"

  local region_name="${SING_RUN_REGIONS[$region]}"
  if [[ -z "$region_name" ]]; then
    echo "错误: 未知的地区代码 '$region'"
    echo "使用 'sing-run regions' 查看可用区域"
    return 1
  fi

  if ! _sing_instance_is_running "$region"; then
    echo "错误: $region_name ($region) 实例未运行"
    echo "先启动: sing-run $region"
    return 1
  fi

  local http_port
  read _ _ _ http_port _ <<< "$(_sing_instance_get_config "$region")"
  local proxy="http://127.0.0.1:${http_port}"
  if ! _sing_system_is_port_listening "$http_port"; then
    echo "错误: 无法连接 $region_name HTTP 代理 $proxy"
    return 1
  fi

  local app
  app=$(_sing_run_proxy_app_binary "$app_command")
  if [[ -z "$app" || ! -x "$app" ]]; then
    echo "错误: 未找到 $app_label 应用"
    return 1
  fi

  local old_pid process_pattern
  process_pattern=$(python3 - "$app" <<'PY'
import re
import sys
print("^" + re.escape(sys.argv[1]) + "( |$)")
PY
  )
  old_pid=$(pgrep -f "$process_pattern" | head -1)
  if [[ -n "$old_pid" ]]; then
    local old_cmd="" current_proxy="" tok=""
    old_cmd=$(_sing_run_proxy_app_cmdline "$old_pid") || old_cmd=""
    for tok in ${(z)old_cmd}; do
      tok="${${tok#\"}%\"}"
      tok="${${tok#\'}%\'}"
      if [[ "$tok" == --proxy-server=* ]]; then
        current_proxy="${tok#--proxy-server=}"
        break
      fi
    done

    if [[ "$force_restart" != "true" && "$allow_quit" == "false" ]]; then
      if [[ "$current_proxy" == "$proxy" ]]; then
        _sing_run_proxy_app_activate "$app"
        echo "✓ $app_label 已在运行并使用 $region_name ($region) 的 HTTP 代理 ($proxy)，已唤出窗口"
        echo "  如需重新启动: sing-run $app_command $region --restart"
        return 0
      fi
      if [[ -n "$current_proxy" ]]; then
        echo "错误: $app_label 正在运行（当前代理: $current_proxy），请先手动退出后再执行 sing-run $app_command $region（或加 --restart 重启）"
      else
        echo "错误: $app_label 正在运行，请先手动退出后再执行 sing-run $app_command $region（或加 --restart 重启）"
      fi
      return 1
    fi

    _sing_run_proxy_app_quit "$app" "$old_pid"
    local i=0
    while [[ $i -lt 20 ]] && _sing_run_proxy_app_is_pid_alive "$old_pid"; do
      sleep 0.5
      i=$((i + 1))
    done
    if _sing_run_proxy_app_is_pid_alive "$old_pid"; then
      echo "错误: $app_label 仍在运行，请先手动退出后再执行 sing-run $app_command $region"
      return 1
    fi
  fi

  _sing_run_proxy_app_launch "$app" "$proxy"

  echo "✓ 已用 $region_name ($region) 的 HTTP 代理启动 $app_label"
  echo "  $proxy"
  echo "  仅此进程使用该代理，未修改系统代理或其他实例"
}

_sing_run_proxy_app_launch() {
  local app="$1" proxy="$2"
  # Chromium does not use these environment variables for its network
  # service, so pass its proxy switch as well as the native client env.
  nohup env \
    -u ELECTRON_RUN_AS_NODE \
    -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u NO_PROXY \
    -u http_proxy -u https_proxy -u all_proxy -u no_proxy \
    HTTP_PROXY="$proxy" \
    HTTPS_PROXY="$proxy" \
    http_proxy="$proxy" \
    https_proxy="$proxy" \
    NO_PROXY="localhost,127.0.0.1,::1" \
    no_proxy="localhost,127.0.0.1,::1" \
    "$app" "--proxy-server=$proxy" >/dev/null 2>&1 &
  disown
}

# List nodes for a specific region
_sing_run_list_nodes() {
  local region="$1"
  local region_name="${SING_RUN_REGIONS[$region]}"
  
  if [[ -z "$region_name" ]]; then
    echo "错误: 未知的地区代码 '$region'"
    return 1
  fi
  
  # Get active source and node for this region
  local active_source active_node_idx
  active_source=$(_sing_source_get_instance "$region")
  active_node_idx=$(_sing_instance_get_node "$region")
  local is_running=0
  _sing_instance_is_running "$region" && is_running=1
  
  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "                    $region_name ($region) 节点列表"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  
  local total_nodes=0
  local source name type server port uuid password cipher alterId
  local node_data idx marker color check_summary
  
  for source in "${SING_RUN_SOURCE_ORDER[@]}"; do
    local source_name=$(_sing_source_get_name "$source")
    local source_color=$(_sing_source_get_color "$source")
    local source_file=$(_sing_source_get_file "$source")
    
    [[ ! -f "$source_file" ]] && continue
    
    # Get nodes for this region from this source
    node_data=$(_sing_region_get_nodes "$region" "$source" 2>/dev/null)
    [[ -z "$node_data" ]] && continue
    
    # Count nodes
    local count=0
    while IFS= read -r _line; do
      [[ -n "$_line" ]] && ((count++))
    done <<< "$node_data"
    
    total_nodes=$((total_nodes + count))
    
    # Source header
    local active_tag=""
    if [[ $is_running -eq 1 ]] && [[ "$source" == "$active_source" ]]; then
      active_tag=" \033[32m[当前]\033[0m"
    fi
    echo ""
    echo -e "  \033[${source_color}m${source_name} (${source})\033[0m · ${count} 个节点${active_tag}"
    echo ""
    
    # Table header
    printf "    \033[2m%-4s  %-40s  %-8s  %s\033[0m\n" "#" "名称" "类型" "上次检测"
    printf "    \033[2m%-4s  %-40s  %-8s  %s\033[0m\n" "──" "────────────────────────────────────────" "────" "────────"
    
    # Parse and display each node
    idx=0
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      
      # Parse ::::  delimited fields
      name="${line%%::::*}"
      local rest="${line#*::::}"
      type="${rest%%::::*}"
      
      # Determine marker for active node
      marker="  "
      if [[ $is_running -eq 1 ]] && [[ "$source" == "$active_source" ]] && [[ $idx -eq $active_node_idx ]]; then
        marker="\033[32m→\033[0m "
      fi
      check_summary=$(_sing_node_check_summary "$source" "$region" "$idx" "$name")
      [[ -z "$check_summary" ]] && check_summary="-"
      
      printf "  ${marker}\033[2m%2d\033[0m  %-40s  \033[2m%-8s\033[0m  %s\n" $idx "$name" "$type" "$check_summary"
      ((idx++))
    done <<< "$node_data"
  done
  
  if [[ $total_nodes -eq 0 ]]; then
    echo ""
    echo "  未找到 $region_name 节点"
  fi
  
  echo ""
}

# =============================================================================
# Main Entry Point
# =============================================================================

sing-run() {
  local first_arg="$1"
  
  # No arguments: interactive region selection
  if [[ -z "$first_arg" ]]; then
    _sing_region_select_interactive
    return
  fi
  
  # Plugin pre-command hook: let plugins intercept commands
  if _sing_plugin_pre_command "$@"; then
    return "${_sing_plugin_cmd_status:-0}"
  fi
  
  # Parse first argument
  case "$first_arg" in
    # Global commands
    stop|-x)
      if [[ -n "$2" ]]; then
        if _sing_instance_is_running "$2"; then
          if _sing_instance_stop "$2"; then
            _sing_session_remove "$2" || true
          fi
        else
          _sing_instance_stop "$2"
        fi
      else
        # Keep the running set. Per-region removal would wipe it during stop-all.
        _sing_session_snapshot_running || true
        _sing_plugin_stop_all
        _sing_instance_stop_all
      fi
      ;;
    restore)
      _sing_session_restore
      ;;
    plugin)
      echo ""
      echo "已加载的插件:"
      _sing_plugin_list
      echo ""
      ;;
    status)
      # Show all running instances
      _sing_instance_status
      ;;
    codex)
      shift
      _sing_run_codex "$@"
      ;;
    chatgpt)
      shift
      _sing_run_chatgpt "$@"
      ;;
    t3)
      shift
      _sing_run_t3 "$@"
      ;;
    antigravity)
      shift
      _sing_run_antigravity "$@"
      ;;
    restart)
      # Restart instances
      if [[ -n "$2" ]]; then
        # Restart specific region
        _sing_instance_restart "$2"
      else
        # Restart all running instances
        _sing_instance_restart_all
      fi
      ;;
    regions)
      # List all available regions
      _sing_region_list
      ;;
    sources)
      # List all available sources
      _sing_source_list
      ;;
    untun)
      # Disable TUN transparent proxy on whichever instance has it
      _sing_run_disable_auto_route
      ;;
    ruleset)
      shift
      _sing_ruleset_command "$@"
      ;;
    update-nodes)
      # Update source node subscription
      shift
      # Check for help flag first
      if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        _sing_source_update_help
      elif [[ $# -eq 0 || "$1" == "all" ]]; then
        [[ $# -eq 0 ]] || shift
        local s update_status=0
        for s in "${SING_RUN_SOURCE_ORDER[@]}"; do
          _sing_source_update "$s" "$@" || update_status=1
          echo ""
        done
        _sing_core_check_update
        _sing_core_print_update_notice
        return "$update_status"
      else
        local update_status=0
        _sing_source_update "$@" || update_status=$?
        _sing_core_check_update
        _sing_core_print_update_notice
        return "$update_status"
      fi
      ;;
    update-date)
      shift
      _sing_source_update_date "$@"
      ;;
    add-source)
      shift
      _sing_source_add "$@"
      ;;
    remove-source|rm-source)
      shift
      _sing_source_remove "$@"
      ;;
    --help|-h)
      # Show help
      _sing_run_show_help
      ;;
    --rules|--add-proxy|--add-direct|--del-rule)
      # Domain rule management
      _sing_run_handle_rules "$@"
      ;;
    
    # Region-specific commands
    *)
      # Check if it's a valid region code
      if [[ -n "${SING_RUN_REGIONS[$first_arg]}" ]]; then
        local region="$first_arg"
        shift
        _sing_run_handle_region "$region" "$@"
      else
        echo "错误: 未知命令或区域 '$first_arg'"
        echo "使用 'sing-run --help' 查看帮助"
        echo ""
        echo "提示:"
        echo "  sing-run regions     # 查看所有可用区域"
        echo "  sing-run --help      # 查看完整帮助"
        return 1
      fi
      ;;
  esac
}
