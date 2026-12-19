#!/bin/zsh
# sing-run-source.sh: Source management for sing-run
# This module handles proxy source selection and management
#
# All source definitions are loaded from sources.sh (user config).
# This module provides the logic for querying and managing sources.

# =============================================================================
# Source Definition Parser
# =============================================================================

# Parse SING_RUN_SOURCE_DEFS into individual arrays
# Format: "显示名 | 短名(=code) | 订阅URL"
# Called once after sources.sh is loaded
_sing_source_parse_defs() {
  typeset -gA SING_RUN_SOURCES
  typeset -gA SING_RUN_SOURCE_FILES
  typeset -gA SING_RUN_SOURCE_COLORS
  typeset -gA SING_RUN_SOURCE_UPDATE_URL
  typeset -ga SING_RUN_SOURCE_ORDER

  SING_RUN_SOURCES=()
  SING_RUN_SOURCE_FILES=()
  SING_RUN_SOURCE_COLORS=()
  SING_RUN_SOURCE_UPDATE_URL=()
  SING_RUN_SOURCE_ORDER=()

  local default_colors=(35 33 36 32 34 31)  # magenta yellow cyan green blue red
  local color_idx=1
  local proxies_dir="${SING_RUN_PROXIES_DIR:-$SING_RUN_DIR}"

  local def
  for def in "${SING_RUN_SOURCE_DEFS[@]}"; do
    # Split by | and trim whitespace
    local parts=(${(s:|:)def})
    local name="${${${parts[1]:-}## }% }"
    local code="${${parts[2]:-}// /}"
    local url="${${${parts[3]:-}## }% }"

    [[ -z "$code" ]] && continue

    SING_RUN_SOURCES[$code]="${name:-$code}"
    SING_RUN_SOURCE_FILES[$code]="$proxies_dir/proxies-$code.yaml"
    SING_RUN_SOURCE_COLORS[$code]="${default_colors[$color_idx]}"
    color_idx=$(( color_idx % ${#default_colors[@]} + 1 ))
    [[ -n "$url" ]] && SING_RUN_SOURCE_UPDATE_URL[$code]="$url"
    SING_RUN_SOURCE_ORDER+=("$code")
  done
}

# Run parser if SING_RUN_SOURCE_DEFS is set (new format)
# Otherwise fall back to legacy individual arrays (backward compat)
if (( ${#SING_RUN_SOURCE_DEFS[@]} > 0 )); then
  _sing_source_parse_defs
fi

# =============================================================================
# Source Query
# =============================================================================

# Get the ANSI color code for a source
_sing_source_get_color() {
  local source="$1"
  echo "${SING_RUN_SOURCE_COLORS[$source]:-33}"
}

# Get the YAML file path for a source
_sing_source_get_file() {
  local source="$1"
  local file="${SING_RUN_SOURCE_FILES[$source]}"
  if [[ -n "$file" ]]; then
    echo "$file"
  else
    echo "错误: 未知的源 '$1'" >&2
    echo "可用的源: ${(j:, :)SING_RUN_SOURCE_ORDER}" >&2
    return 1
  fi
}

# Check if a source file exists
_sing_source_file_exists() {
  local source="$1"
  local file=$(_sing_source_get_file "$source")
  [[ $? -eq 0 ]] && [[ -f "$file" ]]
}

# Get source display name
_sing_source_get_name() {
  local source="$1"
  echo "${SING_RUN_SOURCES[$source]:-$source}"
}

# Check if a source code is valid
_sing_source_is_valid() {
  local source="$1"
  [[ -n "${SING_RUN_SOURCES[$source]:-}" ]]
}

# =============================================================================
# Instance Source State Management
# =============================================================================

# Get source for a specific instance region
_sing_source_get_instance() {
  local region="$1"
  local instance_state_dir="$SING_RUN_INSTANCES_DIR/$region/state"
  local source_file="$instance_state_dir/source.txt"
  
  if [[ -f "$source_file" ]]; then
    local saved_source
    saved_source=$(cat "$source_file")
    # Validate saved source is still configured
    if _sing_source_is_valid "$saved_source"; then
      echo "$saved_source"
    else
      # Saved source no longer configured, fall back to first available
      echo "${SING_RUN_SOURCE_ORDER[1]}"
    fi
  else
    # Default to the first available source
    echo "${SING_RUN_SOURCE_ORDER[1]}"
  fi
}

# Set source for a specific instance region
_sing_source_set_instance() {
  local region="$1"
  local source="$2"
  
  # Validate source is configured
  if ! _sing_source_is_valid "$source"; then
    echo "错误: 未知的源 '$source'" >&2
    echo "可用的源: ${(j:, :)SING_RUN_SOURCE_ORDER}" >&2
    return 1
  fi
  
  # Validate source file exists
  if ! _sing_source_file_exists "$source"; then
    local file=$(_sing_source_get_file "$source" 2>/dev/null)
    echo "错误: 源文件不存在: ${file:-未知}" >&2
    echo "请先运行 'sing-run update-nodes $source' 更新节点数据" >&2
    return 1
  fi
  
  # Ensure directory exists
  local instance_state_dir="$SING_RUN_INSTANCES_DIR/$region/state"
  mkdir -p "$instance_state_dir"
  
  echo "$source" > "$instance_state_dir/source.txt"
  echo "已设置 $region 实例源为: $(_sing_source_get_name "$source") ($source)"
}

# =============================================================================
# Source Listing and Information
# =============================================================================

_sing_source_update_date() {
  local usage='用法: sing-run update-date <源> YYYY-MM-DD'
  if [[ $# -eq 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
    print -r -- "$usage"
    return 0
  fi
  if [[ $# -ne 2 ]]; then
    print -u2 -r -- "$usage"
    return 2
  fi
  if [[ -z "$1" || "$1" == */* || "$1" == "." || "$1" == ".." ]] ||
      ! _sing_source_is_valid "$1"; then
    print -u2 -r -- "错误: 未知的源 '$1'"
    return 2
  fi

  local cache_file="$SING_RUN_DIR/subscription-expiry/$1.date"
  python3 "$SING_RUN_SCRIPT_DIR/scripts/subscription_expiry.py" set "$cache_file" -- "$2" || return $?
  print -r -- "[$1] 到期日期已更新为 $2"
}

# List all available sources with their status and node details
_sing_source_list() {
  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "                        可用代理源"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  
  local info_pattern="${SING_RUN_NODE_FILTER_PATTERN:-剩余流量|下次重置|套餐到期|用户群|使用说明}"
  local display_name color file node_count all_names summary cache_file
  local region_name region_nodes active_node inst_source idx first cn_idx_line
  
  for source in "${SING_RUN_SOURCE_ORDER[@]}"; do
    display_name="${SING_RUN_SOURCES[$source]}"
    color="${SING_RUN_SOURCE_COLORS[$source]:-33}"
    file=$(_sing_source_get_file "$source")
    
    echo ""
    
    if [[ ! -f "$file" ]]; then
      echo -e "  \033[${color}m[${source}]\033[0m ${display_name}"
      echo "    ⚠️  文件不存在，请运行: sing-run update-nodes $source"
      continue
    fi
    
    node_count=$(yq e '.proxies | length' "$file" 2>/dev/null || echo "0")
    cache_file="$SING_RUN_DIR/subscription-expiry/$source.date"
    summary=""
    if [[ -f "$cache_file" ]]; then
      summary=$(python3 "$SING_RUN_SCRIPT_DIR/scripts/subscription_expiry.py" summary "$cache_file") || summary=""
    fi
    printf '  \033[%sm[%s]\033[0m \033[1m%s\033[0m · %s 个节点%s\n' \
      "$color" "$source" "$display_name" "$node_count" "$summary"
    echo ""
    
    # Filter valid node names via the centralized protocol registry
    local protocols_script="${SING_RUN_SCRIPT_DIR:-${0:A:h}}/scripts/protocols.py"
    all_names=$(python3 "$protocols_script" filter-names "$file" "$info_pattern" 2>/dev/null)
    
    if [[ -z "$all_names" ]]; then
      echo "    (无有效节点)"
      continue
    fi
    
    # Table header
    printf "    \033[2m%-12s  %4s  %s\033[0m\n" "区域" "数量" "节点"
    printf "    \033[2m────────────  ────  ─────────────────────────────────────────\033[0m\n"
    
    # Group by region and display as table rows
    for region_code in "${SING_RUN_REGION_ORDER[@]}"; do
      region_name="${SING_RUN_REGIONS[$region_code]}"
      
      # Filter nodes for this region
      region_nodes=()
      while IFS= read -r name; do
        [[ -z "$name" ]] && continue
        if [[ "$name" == *"$region_name"* ]]; then
          region_nodes+=("$name")
        fi
      done <<< "$all_names"
      
      [[ ${#region_nodes[@]} -eq 0 ]] && continue
      
      # Check if this region is running with this source
      active_node=-1
      if _sing_instance_is_running "$region_code"; then
        inst_source=$(_sing_source_get_instance "$region_code")
        if [[ "$inst_source" == "$source" ]]; then
          active_node=$(_sing_instance_get_node "$region_code")
        fi
      fi
      
      # Look up cached CN-flagged ("送中") indices for this (source, region) if available
      local check_cache_file="$SING_RUN_DIR/node-checks/$source/$region_code.json"
      local -A cn_indices=()
      local cn_total=0
      if [[ -f "$check_cache_file" ]]; then
        cn_idx_line=""
        while IFS= read -r cn_idx_line; do
          if [[ -n "$cn_idx_line" ]]; then
            cn_indices[$cn_idx_line]=1
            ((cn_total++))
          fi
        done < <(
          CHECK_CACHE="$check_cache_file" REGION_NODES="${(F)region_nodes}" python3 - <<'PY' 2>/dev/null
import hashlib, json, os, sys
try:
    data = json.loads(open(os.environ["CHECK_CACHE"], encoding="utf-8").read())
except Exception:
    sys.exit(0)
nodes = data.get("nodes") or {}
names = [line for line in os.environ.get("REGION_NODES", "").splitlines() if line]
for idx, nm in enumerate(names):
    entry = nodes.get(str(idx))
    if not entry:
        continue
    h = hashlib.sha256(nm.encode("utf-8")).hexdigest()
    if entry.get("name_hash") == h and str(entry.get("google_country") or "").upper() == "CN":
        print(idx)
PY
        )
      fi

      # Build compact node list (show up to 5, then +N)
      local node_list="" max_show=5
      idx=0
      first=1
      for name in "${region_nodes[@]}"; do
        if [[ $idx -ge $max_show ]]; then
          node_list+=" \033[2m(+$((${#region_nodes[@]} - max_show)))\033[0m"
          break
        fi
        if [[ $first -eq 1 ]]; then
          first=0
        else
          node_list+=" \033[2m·\033[0m "
        fi
        if [[ $idx -eq $active_node ]]; then
          node_list+="\033[32m${name}\033[0m"
        else
          node_list+="$name"
        fi
        if [[ -n "${cn_indices[$idx]:-}" ]]; then
          node_list+=" \033[31m[送中]\033[0m"
        fi
        ((idx++))
      done
      if (( cn_total > 0 && ${#region_nodes[@]} > max_show )); then
        node_list+=" \033[31m(送中 ${cn_total}/${#region_nodes[@]})\033[0m"
      fi
      
      # Region name with code: "台湾 tw"
      local region_label="${region_name} \033[2m${region_code}\033[0m"
      printf "    %-8s \033[2m%-3s\033[0m  %4d  " "$region_name" "$region_code" ${#region_nodes[@]}
      echo -e "$node_list"
    done
  done
  
  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  运行中的实例"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""
  
  # Check running instances
  local has_running=0 instance_source source_color node_idx
  for region in "${SING_RUN_REGION_ORDER[@]}"; do
    if _sing_instance_is_running "$region"; then
      has_running=1
      instance_source=$(_sing_source_get_instance "$region")
      region_name="${SING_RUN_REGIONS[$region]}"
      source_color=$(_sing_source_get_color "$instance_source")
      node_idx=$(_sing_instance_get_node "$region")
      printf "  %-6s %-8s \033[${source_color}m%s (%s)\033[0m · 节点 %d\n" "$region" "$region_name" "$(_sing_source_get_name "$instance_source")" "$instance_source" "$node_idx"
    fi
  done
  
  if [[ $has_running -eq 0 ]]; then
    echo "  无运行中的实例"
  fi
  
  echo ""
  echo "  切换源: sing-run <区域> --source <源名称>"
  echo "  查看节点详情: sing-run <区域> --nodes"
  echo ""
}

# =============================================================================
# Source Update (subscription download and parsing)
# =============================================================================

# Show help for update-nodes command
_sing_source_update_help() {
  cat << 'EOF'
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
                    sing-run update-nodes - 更新节点订阅
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

用法:
  sing-run update-nodes                  # 更新所有源
  sing-run update-nodes all              # 更新所有源（同无参数）
  sing-run update-nodes <源名称>         # 更新指定源
  sing-run update-nodes -h, --help       # 显示此帮助

源特定更新选项:
  sing-run update-nodes <源> --url <URL>       # 从 URL 更新
  sing-run update-nodes <源> --file <路径>     # 从本地文件更新
  sing-run update-nodes <源> --string <BASE64> # 从 base64 字符串更新

示例:
  sing-run update-nodes                  # 更新所有配置的源
  sing-run update-nodes mp               # 更新指定源
  sing-run update-nodes mp --url "https://example.com/sub"
  sing-run update-nodes mp --file ~/nodes.txt

说明:
  此命令从订阅链接、本地文件或 base64 字符串获取节点信息，
  并转换为 sing-box 可用的格式保存到 proxies-<源>.yaml。

  若未指定更新方式，将按以下顺序查找:
  1. 插件为该源注册的下载方式
  2. 源配置中定义的订阅 URL 或 Base64 内容
  3. data/<源> 文件

EOF
}

# Update a source's proxies YAML from subscription
# Usage: _sing_source_update <source> [--url URL | --file PATH | --string BASE64]
_sing_source_update() {
  local source="$1"
  shift
  
  # Validate source
  if ! _sing_source_is_valid "$source"; then
    echo "错误: 未知的源 '$source'" >&2
    echo "可用的源: ${(j:, :)SING_RUN_SOURCE_ORDER}" >&2
    return 1
  fi
  
  local display_name=$(_sing_source_get_name "$source")
  local target_file=$(_sing_source_get_file "$source")
  
  # Parse input method
  local input_type=""
  local input_value=""
  
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --url)
        input_type="url"
        input_value="$2"
        shift 2
        ;;
      --file)
        input_type="file"
        input_value="$2"
        shift 2
        ;;
      --string)
        input_type="string"
        input_value="$2"
        shift 2
        ;;
      *)
        shift
        ;;
    esac
  done
  
  # Explicit inputs take precedence over a plugin or the configured default.
  if [[ -z "$input_type" ]]; then
    local configured_url="${SING_RUN_SOURCE_UPDATE_URL[$source]:-}"
    if [[ -n "${_sing_source_fetchers[$source]:-}" ]]; then
      input_type="plugin"
      input_value="${_sing_source_fetchers[$source]}"
    elif [[ -n "$configured_url" ]]; then
      # Distinguish actual URLs from raw base64 strings
      if [[ "$configured_url" == http://* || "$configured_url" == https://* ]]; then
        input_type="url"
      else
        input_type="string"
      fi
      input_value="$configured_url"
    elif [[ -f "$SING_RUN_SCRIPT_DIR/data/$source" ]]; then
      input_type="file"
      input_value="$SING_RUN_SCRIPT_DIR/data/$source"
    else
      echo "错误: 未指定更新方式，且源 '$source' 未配置订阅 URL" >&2
      echo "也未找到本地数据文件: $SING_RUN_SCRIPT_DIR/data/$source" >&2
      echo "" >&2
      echo "用法:" >&2
      echo "  sing-run update-nodes $source --url <订阅URL>" >&2
      echo "  sing-run update-nodes $source --file <文件路径>" >&2
      echo "  sing-run update-nodes $source --string <base64内容>" >&2
      echo "  或将数据文件放入 data/$source" >&2
      return 1
    fi
  fi
  
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "更新源: $display_name ($source)"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""
  
  local temp_raw="/tmp/sing-run-update-raw-$$.tmp"
  local temp_yaml="/tmp/sing-run-update-yaml-$$.tmp"
  
  # Step 1: Get raw data
  case "$input_type" in
    plugin)
      temp_raw=$(mktemp "${TMPDIR:-/tmp}/sing-run-plugin-raw.XXXXXX") || return 1
      temp_yaml=$(mktemp "${TMPDIR:-/tmp}/sing-run-plugin-yaml.XXXXXX") || { rm -f "$temp_raw"; return 1; }
      if ! "$input_value" "$temp_raw"; then
        rm -f "$temp_raw" "$temp_yaml"
        return 1
      fi
      echo "已下载 $(wc -c < "$temp_raw" | tr -d ' ') 字节"
      ;;
    url)
      echo "从 URL 下载..."
      local http_code curl_rc
      http_code=$(curl -s -A "${SING_RUN_SUBSCRIPTION_UA:-sing-run}" -w '%{http_code}' -o "$temp_raw" -L "$input_value")
      curl_rc=$?
      if [[ $curl_rc -ne 0 ]] || [[ ! -s "$temp_raw" ]]; then
        echo "错误: 下载失败" >&2
        rm -f "$temp_raw"
        return 1
      fi
      if [[ "$http_code" =~ '^[0-9]{3}$' ]] && (( http_code >= 400 )); then
        echo "错误: 下载失败 (HTTP ${http_code})" >&2
        rm -f "$temp_raw"
        return 1
      fi
      echo "已下载 $(wc -c < "$temp_raw" | tr -d ' ') 字节"
      ;;
    file)
      if [[ ! -f "$input_value" ]]; then
        echo "错误: 文件不存在: $input_value" >&2
        return 1
      fi
      cp "$input_value" "$temp_raw"
      echo "从文件读取: $input_value ($(wc -c < "$temp_raw" | tr -d ' ') 字节)"
      ;;
    string)
      echo "$input_value" > "$temp_raw"
      echo "从字符串读取 ($(wc -c < "$temp_raw" | tr -d ' ') 字节)"
      ;;
  esac
  
  # Step 2: Detect format and parse
  if grep -qE "^proxies:" "$temp_raw" 2>/dev/null || head -c 500 "$temp_raw" 2>/dev/null | grep -q "port: "; then
    # Clash YAML format
    echo "检测到 Clash 配置格式，正在转换..."
    
    if ! command -v yq &> /dev/null; then
      echo "错误: 需要 yq 工具来处理 YAML" >&2
      rm -f "$temp_raw"
      return 1
    fi
    
    local protocols_script="${SING_RUN_SCRIPT_DIR:-${0:A:h}}/scripts/protocols.py"
    python3 "$protocols_script" normalize-clash "$temp_raw" "$temp_yaml"
    if [[ $? -ne 0 ]]; then
      rm -f "$temp_raw" "$temp_yaml"
      return 1
    fi
  else
    # URI subscription format (possibly base64 encoded); schemes live in scripts/protocols.py
    echo "检测到订阅格式，正在解析..."

    local protocols_script="${SING_RUN_SCRIPT_DIR:-${0:A:h}}/scripts/protocols.py"
    if [[ ! -f "$protocols_script" ]]; then
      echo "错误: 找不到协议注册脚本: $protocols_script" >&2
      rm -f "$temp_raw" "$temp_yaml"
      return 1
    fi

    PYTHONIOENCODING=utf-8 python3 "$protocols_script" parse-uri "$temp_raw" "$temp_yaml" 2>&1
    if [[ $? -ne 0 ]]; then
      echo "错误: URI 订阅解析失败" >&2
      rm -f "$temp_raw" "$temp_yaml"
      return 1
    fi
  fi
  
  # Step 3: Validate result
  if [[ ! -f "$temp_yaml" ]]; then
    echo "错误: 解析失败" >&2
    rm -f "$temp_raw"
    return 1
  fi
  
  local final_count=$(yq e '.proxies | length' "$temp_yaml" 2>/dev/null || echo "0")
  
  if [[ "$final_count" -eq 0 ]]; then
    echo "错误: 未解析到任何有效节点" >&2
    rm -f "$temp_raw" "$temp_yaml"
    return 1
  fi
  
  # Step 4: Save to target file
  local target_dir=$(dirname "$target_file")
  local staged_yaml=""
  # Stage beside the destination so the final rename stays on one filesystem.
  if ! mkdir -p "$target_dir" || [[ -d "$target_file" ]] ||
      ! staged_yaml=$(mktemp "$target_dir/.sing-run-proxies.XXXXXX") ||
      ! cp -p "$temp_yaml" "$staged_yaml" || ! mv "$staged_yaml" "$target_file"; then
    echo "错误: 无法保存节点文件: $target_file" >&2
    rm -f "$temp_raw" "$temp_yaml"
    [[ -z "$staged_yaml" ]] || rm -f "$staged_yaml"
    return 1
  fi
  rm -f "$temp_raw" "$temp_yaml"
  
  echo ""
  echo "已保存 $final_count 个节点到: $target_file"
  echo ""
  
  # Show region breakdown
  echo "各区域节点数:"
  for region in "${SING_RUN_REGION_ORDER[@]}"; do
    local region_name="${SING_RUN_REGIONS[$region]}"
    local count=$(yq e "[.proxies[] | select(.name | test(\"$region_name\"))] | length" "$target_file" 2>/dev/null || echo "0")
    if [[ "$count" -gt 0 ]]; then
      printf "  %-6s %-10s %d 个\n" "$region" "$region_name" "$count"
    fi
  done
  
  echo ""
  echo "更新完成"
}

# =============================================================================
# Add / Remove Source Commands
# =============================================================================

_sing_source_reload() {
  local sources_file="${SING_RUN_SOURCES_FILE:-$SING_RUN_SCRIPT_DIR/sources.sh}"
  SING_RUN_SOURCE_DEFS=()
  if [[ -f "$sources_file" ]]; then
    source "$sources_file"
  fi
  _sing_source_parse_defs
}

_sing_source_add_help() {
  cat << 'EOF'
用法:
  sing-run add-source                                       # 交互式添加
  sing-run add-source <命令标识> [备注名] [订阅URL] [选项]

选项:
  --name <备注名>       列表里给人看的备注名（默认同命令标识）
  --url <URL>           订阅链接（保存到 sources.sh）
  --file <文件>         立即从本地文件导入节点（URL 留空）
  --string <BASE64>     订阅 Base64 内容（保存到 sources.sh）
  --date YYYY-MM-DD     同时记录订阅到期日期
  --no-update           仅写入 sources.sh，不立即拉取节点
  --force               命令标识已存在时覆盖原配置
  -h, --help            显示此帮助

示例:
  sing-run add-source mp "MyProvider" --url "https://example.com/sub"
  sing-run add-source mp "MyProvider" "https://example.com/sub" --date 2027-01-31
  sing-run add-source mp --file ~/nodes.txt
  sing-run add-source mp "MyProvider" --no-update   # 例如配合登录下载插件使用
EOF
}

_sing_source_add() {
  local sources_file="${SING_RUN_SOURCES_FILE:-$SING_RUN_SCRIPT_DIR/sources.sh}"
  local manager="$SING_RUN_SCRIPT_DIR/scripts/manage_sources.py"
  local code="" display_name="" url_value="" file_value="" string_value=""
  local expiry_date="" do_update=1 force=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        _sing_source_add_help
        return 0
        ;;
      --name)
        [[ $# -ge 2 ]] || { echo "错误: --name 缺少参数" >&2; return 2; }
        display_name="$2"
        shift 2
        ;;
      --url)
        [[ $# -ge 2 ]] || { echo "错误: --url 缺少参数" >&2; return 2; }
        url_value="$2"
        shift 2
        ;;
      --file)
        [[ $# -ge 2 ]] || { echo "错误: --file 缺少参数" >&2; return 2; }
        file_value="$2"
        shift 2
        ;;
      --string)
        [[ $# -ge 2 ]] || { echo "错误: --string 缺少参数" >&2; return 2; }
        string_value="$2"
        shift 2
        ;;
      --date)
        [[ $# -ge 2 ]] || { echo "错误: --date 缺少参数" >&2; return 2; }
        expiry_date="$2"
        shift 2
        ;;
      --no-update)
        do_update=0
        shift
        ;;
      --force)
        force=1
        shift
        ;;
      --*)
        echo "错误: 未知选项 '$1'" >&2
        _sing_source_add_help >&2
        return 2
        ;;
      *)
        if [[ -z "$code" ]]; then
          code="$1"
        elif [[ -z "$display_name" ]]; then
          display_name="$1"
        elif [[ -z "$url_value" && -z "$file_value" && -z "$string_value" ]]; then
          url_value="$1"
        else
          echo "错误: 多余的参数 '$1'" >&2
          _sing_source_add_help >&2
          return 2
        fi
        shift
        ;;
    esac
  done

  if [[ -z "$code" ]]; then
    if [[ ! -t 0 ]]; then
      _sing_source_add_help >&2
      return 2
    fi
    printf "命令标识 (敲命令/文件名用，仅限字母/数字/_/-，如 mp): "
    IFS= read -r code
    [[ -n "$code" ]] || { echo "错误: 命令标识不能为空" >&2; return 2; }
    printf "备注名 (列表展示用) [%s]: " "$code"
    IFS= read -r display_name
    [[ -n "$display_name" ]] || display_name="$code"
    printf "订阅 URL / Base64 (可留空): "
    IFS= read -r url_value
    printf "到期日期 YYYY-MM-DD (可留空): "
    IFS= read -r expiry_date
  fi

  [[ -n "$display_name" ]] || display_name="$code"

  local stored_source="$url_value"
  if [[ -z "$stored_source" && -n "$string_value" ]]; then
    stored_source="$string_value"
  fi
  local input_modes=0
  [[ -n "$url_value" ]] && input_modes=$((input_modes + 1))
  [[ -n "$file_value" ]] && input_modes=$((input_modes + 1))
  [[ -n "$string_value" ]] && input_modes=$((input_modes + 1))
  if (( input_modes > 1 )); then
    echo "错误: --url、--file、--string 只能指定其中一个" >&2
    return 2
  fi

  if [[ -n "$expiry_date" ]]; then
    if ! python3 -c 'import datetime, sys; d = datetime.date.fromisoformat(sys.argv[1]); assert d.isoformat() == sys.argv[1]' "$expiry_date" 2>/dev/null; then
      echo "错误: 请使用 YYYY-MM-DD 格式的有效日期。" >&2
      return 2
    fi
  fi

  local -a py_args=(add --file "$sources_file" --code "$code" --name "$display_name" --url "$stored_source")
  (( force )) && py_args+=(--replace)
  python3 "$manager" "${py_args[@]}" || return $?

  _sing_source_reload

  if [[ -n "$expiry_date" ]]; then
    _sing_source_update_date "$code" "$expiry_date" || return $?
  fi

  echo "✓ 已添加订阅源: ${display_name} (${code})"

  if (( ! do_update )); then
    echo "提示: 可稍后运行 'sing-run update-nodes ${code}' 拉取节点"
    return 0
  fi

  local -a update_args=("$code")
  if [[ -n "$file_value" ]]; then
    update_args+=(--file "$file_value")
  elif [[ -n "$string_value" ]]; then
    update_args+=(--string "$string_value")
  elif [[ -z "$stored_source" && -z "${_sing_source_fetchers[$code]:-}" && ! -f "$SING_RUN_SCRIPT_DIR/data/$code" ]]; then
    echo "提示: 未提供订阅 URL，可稍后运行 'sing-run update-nodes ${code} --url <URL>' 导入节点"
    return 0
  fi

  if ! _sing_source_update "${update_args[@]}"; then
    echo "提示: 源 '${code}' 已写入 ${sources_file}，可稍后重试: sing-run update-nodes ${code}" >&2
    return 1
  fi
}

_sing_source_remove_help() {
  cat << 'EOF'
用法:
  sing-run remove-source <命令标识> [-y|--yes] [--force] [--keep-files]
  sing-run rm-source <命令标识> ...     # remove-source 的别名

选项:
  -y, --yes             跳过确认提示
  --force               即使有运行中的实例使用该源也强制清除
  --keep-files          仅从 sources.sh 移除，保留本地节点与缓存文件
  -h, --help            显示此帮助

清理范围:
  - sources.sh 中对应的 SING_RUN_SOURCE_DEFS 条目
  - proxies-<命令标识>.yaml
  - ~/.sing-run/subscription-expiry/<命令标识>.date
  - ~/.sing-run/node-checks/<命令标识>/
  - data/<命令标识>（若存在）
  - 各区域 state/source.txt 中对该源的引用
EOF
}

_sing_source_remove() {
  local sources_file="${SING_RUN_SOURCES_FILE:-$SING_RUN_SCRIPT_DIR/sources.sh}"
  local manager="$SING_RUN_SCRIPT_DIR/scripts/manage_sources.py"
  local code="" assume_yes=0 force=0 keep_files=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        _sing_source_remove_help
        return 0
        ;;
      -y|--yes)
        assume_yes=1
        shift
        ;;
      --force)
        force=1
        assume_yes=1
        shift
        ;;
      --keep-files)
        keep_files=1
        shift
        ;;
      --*)
        echo "错误: 未知选项 '$1'" >&2
        _sing_source_remove_help >&2
        return 2
        ;;
      *)
        if [[ -z "$code" ]]; then
          code="$1"
        else
          echo "错误: 多余的参数 '$1'" >&2
          _sing_source_remove_help >&2
          return 2
        fi
        shift
        ;;
    esac
  done

  if [[ -z "$code" ]]; then
    _sing_source_remove_help >&2
    return 2
  fi
  if [[ ! "$code" =~ '^[A-Za-z0-9][A-Za-z0-9_-]*$' || "$code" == "all" ]]; then
    echo "错误: 无效的命令标识 '$code'" >&2
    return 2
  fi

  local in_config=0
  if python3 "$manager" list --file "$sources_file" | python3 -c 'import json,sys; code=sys.argv[1]; sys.exit(0 if any(x["code"]==code for x in json.load(sys.stdin)) else 1)' "$code" 2>/dev/null; then
    in_config=1
  fi

  local proxies_dir="${SING_RUN_PROXIES_DIR:-$SING_RUN_DIR}"
  local proxies_file="$proxies_dir/proxies-$code.yaml"
  local expiry_file="$SING_RUN_DIR/subscription-expiry/$code.date"
  local checks_dir="$SING_RUN_DIR/node-checks/$code"
  local data_file="$SING_RUN_SCRIPT_DIR/data/$code"

  local -a targets=()
  (( in_config )) && targets+=("sources.sh 中的 '${code}' 配置")
  if (( ! keep_files )); then
    [[ -f "$proxies_file" ]] && targets+=("$proxies_file")
    [[ -f "$expiry_file" ]] && targets+=("$expiry_file")
    [[ -d "$checks_dir" ]] && targets+=("$checks_dir")
    [[ -f "$data_file" ]] && targets+=("$data_file")
  fi

  local -a running_regions=() stale_state_files=()
  local region state_file saved_source
  for region in "${SING_RUN_REGION_ORDER[@]}"; do
    state_file="$SING_RUN_INSTANCES_DIR/$region/state/source.txt"
    [[ -f "$state_file" ]] || continue
    saved_source="$(<"$state_file")"
    saved_source="${saved_source//$'\n'/}"
    saved_source="${saved_source//$'\r'/}"
    if [[ "$saved_source" == "$code" ]]; then
      stale_state_files+=("$state_file")
      if _sing_instance_is_running "$region"; then
        running_regions+=("$region")
      fi
    fi
  done

  if (( ! in_config && ${#targets[@]} == 0 && ${#stale_state_files[@]} == 0 )); then
    echo "错误: 未找到源 '${code}' 及其相关文件" >&2
    return 1
  fi

  if (( ${#running_regions[@]} > 0 && ! force )); then
    echo "错误: 以下运行中的实例正在使用源 '${code}': ${(j:, :)running_regions}" >&2
    echo "请先停止对应实例（sing-run stop ${running_regions[1]}），或加 --force 强制清除" >&2
    return 1
  fi

  if (( ! assume_yes )); then
    if [[ ! -t 0 ]]; then
      echo "错误: 非交互模式下请加 -y/--yes 确认清除源 '${code}'" >&2
      return 2
    fi
    echo "即将清除订阅源 '${code}':"
    local item
    for item in "${targets[@]}"; do
      echo "  - $item"
    done
    for item in "${stale_state_files[@]}"; do
      echo "  - $item"
    done
    printf "确认清除? [y/N] "
    local reply
    IFS= read -r reply
    if [[ "${reply:l}" != "y" && "${reply:l}" != "yes" ]]; then
      echo "已取消"
      return 0
    fi
  fi

  if (( in_config )); then
    python3 "$manager" remove --file "$sources_file" --code "$code" || return $?
  fi

  if (( ! keep_files )); then
    [[ -f "$proxies_file" ]] && rm -f "$proxies_file"
    [[ -f "$expiry_file" ]] && rm -f "$expiry_file"
    [[ -d "$checks_dir" ]] && rm -rf "$checks_dir"
    [[ -f "$data_file" ]] && rm -f "$data_file"
  fi

  for state_file in "${stale_state_files[@]}"; do
    rm -f "$state_file"
  done

  _sing_source_reload
  echo "✓ 已清除订阅源: ${code}"

  if (( ${#running_regions[@]} > 0 )); then
    echo "警告: 运行中的实例 (${(j:, :)running_regions}) 仍在内存中使用旧配置，请按需执行 sing-run stop/restart" >&2
  fi
}
