#!/bin/zsh
# sing-run-node-check.sh: Real proxy health checks for nodes

_sing_node_check_find_free_port() {
  local start="${1:-19080}"
  local port

  for ((port=start; port<start+200; port++)); do
    if ! lsof -iTCP:"$port" -sTCP:LISTEN &>/dev/null 2>&1; then
      echo "$port"
      return 0
    fi
  done

  return 1
}

_sing_node_check_cache_file() {
  local source="$1"
  local region="$2"
  echo "$SING_RUN_DIR/node-checks/$source/$region.json"
}

_sing_node_check_name_hash() {
  local name="$1"
  NODE_NAME="$name" python3 - <<'PY'
import hashlib
import os

print(hashlib.sha256(os.environ["NODE_NAME"].encode("utf-8")).hexdigest())
PY
}

_sing_node_check_save_result() {
  local source="$1"
  local region="$2"
  local idx="$3"
  local node_name="$4"
  local probe_status="$5"
  local latency="$6"
  local reason="$7"
  local google_country="${8:-}"
  local checked_at
  checked_at=$(date "+%Y-%m-%d %H:%M:%S %z")

  local cache_file
  cache_file=$(_sing_node_check_cache_file "$source" "$region")
  mkdir -p "$(dirname "$cache_file")"

  CACHE_FILE="$cache_file" \
  SOURCE="$source" \
  REGION="$region" \
  NODE_INDEX="$idx" \
  NODE_HASH="$(_sing_node_check_name_hash "$node_name")" \
  PROBE_STATUS="$probe_status" \
  LATENCY="$latency" \
  REASON="$reason" \
  GOOGLE_COUNTRY="$google_country" \
  CHECKED_AT="$checked_at" \
  python3 - <<'PY'
import json
import os
from pathlib import Path

path = Path(os.environ["CACHE_FILE"])
if path.exists():
    try:
        data = json.loads(path.read_text())
    except Exception:
        data = {}
else:
    data = {}

data.setdefault("version", 1)
data["source"] = os.environ["SOURCE"]
data["region"] = os.environ["REGION"]
data["updated_at"] = os.environ["CHECKED_AT"]
nodes = data.setdefault("nodes", {})
entry = {
    "name_hash": os.environ["NODE_HASH"],
    "status": os.environ["PROBE_STATUS"],
    "latency": os.environ["LATENCY"],
    "result": os.environ["REASON"],
    "checked_at": os.environ["CHECKED_AT"],
}
google_country = os.environ.get("GOOGLE_COUNTRY", "").strip().upper()
if google_country:
    entry["google_country"] = google_country
nodes[os.environ["NODE_INDEX"]] = entry

path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
PY
}

_sing_node_check_summary() {
  local source="$1"
  local region="$2"
  local idx="$3"
  local node_name="$4"
  local cache_file node_hash
  cache_file=$(_sing_node_check_cache_file "$source" "$region")
  [[ ! -f "$cache_file" ]] && return
  node_hash=$(_sing_node_check_name_hash "$node_name")

  CACHE_FILE="$cache_file" NODE_INDEX="$idx" NODE_HASH="$node_hash" python3 - <<'PY'
import json
import os
import sys
from datetime import datetime

try:
    with open(os.environ["CACHE_FILE"], "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(0)

node = data.get("nodes", {}).get(os.environ["NODE_INDEX"])
if not node or node.get("name_hash") != os.environ["NODE_HASH"]:
    sys.exit(0)

checked_at = node.get("checked_at", "")
display_time = checked_at
try:
    display_time = datetime.strptime(checked_at, "%Y-%m-%d %H:%M:%S %z").strftime("%m-%d %H:%M")
except Exception:
    pass

status = node.get("status", "-")
latency = str(node.get("latency", "-"))
if latency.endswith("s") and not latency.endswith("ms"):
    try:
        ms = max(1, int(float(latency[:-1]) * 1000 + 0.5))
        latency = f"{ms}ms"
    except ValueError:
        pass

google_country = str(node.get("google_country") or "").strip().upper()
geo_tag = ""
if google_country == "CN":
    geo_tag = " \033[31m[CN 送中]\033[0m"
elif google_country:
    geo_tag = f" \033[36m[{google_country}]\033[0m"

if status in ("OK", "PARTIAL"):
    print(f"\033[32m✓\033[0m {latency}{geo_tag} \033[2m{display_time}\033[0m")
elif status == "FAIL":
    print(f"\033[31m✗\033[0m \033[2m{display_time}\033[0m")
else:
    print(f"{status} {latency}{geo_tag} {display_time}")
PY
}

_sing_node_check_format_latency() {
  LC_ALL=C awk '{
    sub(/s$/, "", $1)
    ms = int(($1 + 0) * 1000 + 0.5)
    if (ms < 1) ms = 1
    printf "%dms", ms
  }' <<< "$1"
}

_sing_node_check_detect_google_country() {
  local socks_port="$1"
  local timeout="$2"
  local geo_timeout=$(( timeout < 5 ? timeout : 5 ))
  local headers country body

  headers=$(LC_ALL=C curl --disable --noproxy '' -sI \
    --connect-timeout "$geo_timeout" \
    --max-time "$geo_timeout" \
    -x "socks5h://127.0.0.1:$socks_port" \
    --url "https://clientservices.googleapis.com/chrome-variations/seed" 2>/dev/null) || headers=""

  country=$(printf '%s\n' "$headers" | awk '
    tolower($1) == "x-country:" {
      gsub(/\r/, "", $2)
      print toupper($2)
      exit
    }
  ')

  if [[ ! "$country" =~ ^[A-Z]{2}$ ]]; then
    body=$(LC_ALL=C curl --disable --noproxy '' -s \
      --connect-timeout "$geo_timeout" \
      --max-time "$geo_timeout" \
      --max-filesize 8192 \
      -x "socks5h://127.0.0.1:$socks_port" \
      --url "https://www.youtube.com/sw.js_data" 2>/dev/null) || body=""
    country=$(printf '%s' "$body" | sed -nE 's/.*\[\[\["[^"]+","([A-Z]{2})".*/\1/p' | head -n 1)
  fi

  [[ "$country" =~ ^[A-Z]{2}$ ]] && print -r -- "$country"
}

_sing_node_check_probe() (
  local node_line="$1"
  local test_url="$2"
  local timeout="$3"
  local tmp_dir config_file log_file probe_pid="" socks_port="" attempt

  tmp_dir=$(mktemp -d) || { echo "FAIL|-|无法创建检测目录"; return 1; }
  trap 'if [[ -n "$probe_pid" ]]; then
    kill "$probe_pid" 2>/dev/null
    wait "$probe_pid" 2>/dev/null
  fi
  rm -rf "$tmp_dir"' EXIT
  config_file="$tmp_dir/config.json"
  log_file="$tmp_dir/sing-box.log"

  # Use a single outbound and let the kernel assign the loopback port.
  if ! _sing_template_generate_outbound "$node_line" > "$tmp_dir/outbound.json" 2>"$log_file" ||
     ! _sing_template_load proxy-template | jq -e --slurpfile outbound "$tmp_dir/outbound.json" '
       {
         log: {level: "error"},
         dns: {servers: [.dns.servers[] | select(.tag == "direct-dns")]},
         inbounds: [{type: "socks", listen: "127.0.0.1", listen_port: 0}],
         outbounds: $outbound,
         route: {final: "proxy", auto_detect_interface: .route.auto_detect_interface}
       }
     ' > "$config_file" 2>"$log_file"; then
    echo "FAIL|-|检测配置生成失败"
    return 1
  fi

  sing-box run -c "$config_file" > "$log_file" 2>&1 &
  probe_pid=$!
  for attempt in {1..50}; do
    if ! kill -0 "$probe_pid" 2>/dev/null; then
      echo "FAIL|-|sing-box 检测进程启动失败"
      return 1
    fi
    socks_port=$(lsof -nP -a -p "$probe_pid" -iTCP -sTCP:LISTEN -Fn 2>/dev/null |
      awk '/^n127\.0\.0\.1:[0-9]+$/ { sub(/^n127\.0\.0\.1:/, ""); print; exit }')
    [[ "$socks_port" == <1-65535> ]] && break
    sleep 0.2
  done

  if [[ "$socks_port" != <1-65535> ]]; then
    echo "FAIL|-|SOCKS 端口未就绪"
    return 1
  fi

  local curl_output http_code time_total
  if ! curl_output=$(LC_ALL=C curl --disable --noproxy '' -sS -o /dev/null \
    -w "%{http_code} %{time_total}" \
    --connect-timeout "$timeout" \
    --max-time "$timeout" \
    -x "socks5h://127.0.0.1:$socks_port" \
    --url "$test_url" 2>"$tmp_dir/curl.err"); then
    local err
    err=$(tr '\n' ' ' < "$tmp_dir/curl.err" | sed 's/[[:space:]]\+/ /g')
    echo "FAIL|-|${err:-curl 失败}"
    return 1
  fi

  read -r http_code time_total <<< "$curl_output"
  if [[ "$http_code" == 2* || "$http_code" == 3* ]]; then
    local google_country=""
    if [[ "$test_url" == "https://www.google.com/generate_204" ]]; then
      google_country=$(_sing_node_check_detect_google_country "$socks_port" "$timeout")
    fi
    if [[ -n "$google_country" ]]; then
      echo "OK|$(_sing_node_check_format_latency "$time_total")|HTTP $http_code|$google_country"
    else
      echo "OK|$(_sing_node_check_format_latency "$time_total")|HTTP $http_code"
    fi
    return 0
  fi
  echo "FAIL|-|HTTP $http_code"
  return 1
)

_sing_node_check_needs_retest() {
  case "$1" in
    FAIL\|*\|curl:*|FAIL\|*\|HTTP\ 429|FAIL\|*\|HTTP\ 5[0-9][0-9]) return 0 ;;
    *) return 1 ;;
  esac
}

# Repeat transient failures serially after a concurrent batch to avoid false negatives.
_sing_node_check_retest() {
  local result="$1" node="$2" test_url="$3" timeout="$4"
  if ! _sing_node_check_needs_retest "$result"; then
    print -r -- "$result"
    return
  fi
  local retry
  if retry=$(_sing_node_check_probe "$node" "$test_url" "$timeout"); then
    print -r -- "$retry"
  else
    print -r -- "${retry:-$result}"
  fi
}

_sing_node_check_help() {
  cat << 'EOF'
用法:
  sing-run <区域> --check-nodes [选项]

选项:
  --source <源>       只检测指定源，默认检测所有源
  --url <URL>         指定测速 URL，默认 https://www.google.com/generate_204（默认同时识别 Google 地区/送中）
  --timeout <秒>      单次测试请求超时，默认 8
  --limit <数量>      只检测前 N 个节点，默认检测全部
  --concurrency <数>  并发检测数量，默认 4
EOF
}

_sing_node_check_validate_args() {
  local region="$1" timeout="$2" limit="$3" concurrency="$4"

  if [[ -z "${SING_RUN_REGIONS[$region]:-}" ]]; then
    echo "错误: 未知的地区代码 '$region'" >&2
    return 1
  fi

  if [[ ! "$timeout" =~ ^[0-9]+$ || "$timeout" -lt 1 ]]; then
    echo "错误: --timeout 必须是正整数" >&2
    return 1
  fi

  if [[ ! "$limit" =~ ^[0-9]+$ ]]; then
    echo "错误: --limit 必须是非负整数" >&2
    return 1
  fi

  if [[ ! "$concurrency" =~ ^[0-9]+$ || "$concurrency" -lt 1 ]]; then
    echo "错误: --concurrency 必须是正整数" >&2
    return 1
  fi
}

_sing_node_check_run_source() {
  setopt local_options local_traps no_monitor no_notify

  local region="$1"
  local source="$2"
  local test_url="${3:-https://www.google.com/generate_204}"
  local timeout="${4:-8}"
  local limit="${5:-0}"
  local concurrency="${6:-4}"
  local node_data="${7:-}"

  _sing_node_check_validate_args "$region" "$timeout" "$limit" "$concurrency" || return 1
  local region_name="${SING_RUN_REGIONS[$region]}"

  if ! _sing_source_is_valid "$source"; then
    echo "错误: 未知的源 '$source'" >&2
    echo "可用的源: ${(j:, :)SING_RUN_SOURCE_ORDER}" >&2
    return 1
  fi

  if [[ -z "$node_data" ]]; then
    node_data=$(_sing_region_get_nodes "$region" "$source")
    if [[ $? -ne 0 ]] || [[ -z "$node_data" ]]; then
      echo "错误: 无法获取 $region_name ($region) 的节点信息" >&2
      return 1
    fi
  fi

  local -a nodes=()
  local line
  while IFS= read -r line; do
    [[ -n "$line" ]] && nodes+=("$line")
  done <<< "$node_data"

  local active_source="" active_node_idx=-1 is_running=0
  if typeset -f _sing_instance_is_running >/dev/null 2>&1 && _sing_instance_is_running "$region"; then
    is_running=1
    active_source=$(_sing_source_get_instance "$region")
    active_node_idx=$(_sing_instance_get_node "$region")
  fi

  local source_name source_color="33" active_tag="" count_label
  source_name=$(_sing_source_get_name "$source")
  if typeset -f _sing_source_get_color >/dev/null 2>&1; then
    source_color=$(_sing_source_get_color "$source")
  fi
  if [[ $is_running -eq 1 && "$source" == "$active_source" ]]; then
    active_tag=" \033[32m[当前]\033[0m"
  fi

  local total_nodes=${#nodes[@]}
  local target_count=$total_nodes
  if [[ "$limit" -gt 0 && "$limit" -lt "$total_nodes" ]]; then
    target_count=$limit
    count_label="${target_count}/${total_nodes} 个节点"
  else
    count_label="${total_nodes} 个节点"
  fi

  echo ""
  echo -e "  \033[${source_color}m${source_name} (${source})\033[0m · ${count_label}${active_tag}"
  echo ""

  local result_dir
  result_dir=$(mktemp -d) || return 1
  local idx=0 ok_count=0 cn_count=0 fail_count=0 checked=0 running=0 is_tty=0
  [[ -t 1 ]] && is_tty=1
  local -a batch_pids=() batch_indices=()
  local node_name result probe_status latency reason google_country rest result_file pid batch_idx marker

  trap '
    [[ $is_tty -eq 1 ]] && printf "\r\033[K"
    for pid in "${batch_pids[@]}"; do
      kill "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
    done
    rm -rf "$result_dir"
    return 130
  ' INT TERM

  while [[ $idx -lt ${#nodes[@]} ]]; do
    if [[ "$limit" -gt 0 && "$checked" -ge "$limit" ]]; then
      break
    fi

    line="${nodes[$((idx + 1))]}"
    result_file="$result_dir/$idx.result"
    (
      _sing_node_check_probe "$line" "$test_url" "$timeout" > "$result_file"
    ) &

    batch_indices+=("$idx")
    batch_pids+=("$!")
    ((running++))
    ((checked++))
    ((idx++))

    if [[ $running -ge $concurrency || $idx -ge ${#nodes[@]} || ( "$limit" -gt 0 && "$checked" -ge "$limit" ) ]]; then
      [[ $is_tty -eq 1 ]] && printf "\r\033[K    \033[2m⏳ 检测中 (%d/%d)...\033[0m" "$checked" "$target_count"
      for pid in "${batch_pids[@]}"; do
        wait "$pid" 2>/dev/null
      done

      for batch_idx in "${batch_indices[@]}"; do
        line="${nodes[$((batch_idx + 1))]}"
        node_name="${line%%::::*}"
        result=$(cat "$result_dir/$batch_idx.result" 2>/dev/null)
        [[ -z "$result" ]] && result="FAIL|-|检测进程无输出"
        if (( ${#batch_indices[@]} > 1 )) && _sing_node_check_needs_retest "$result"; then
          [[ $is_tty -eq 1 ]] && printf "\r\033[K    \033[2m⏳ 检测节点 #%d...\033[0m" "$batch_idx"
          result=$(_sing_node_check_retest "$result" "$line" "$test_url" "$timeout")
        fi

        probe_status="${result%%|*}"
        rest="${result#*|}"
        latency="${rest%%|*}"
        rest="${rest#*|}"
        if [[ "$rest" == *\|* ]]; then
          reason="${rest%%|*}"
          google_country="${rest#*|}"
        else
          reason="$rest"
          google_country=""
        fi

        marker="  "
        if [[ $is_running -eq 1 && "$source" == "$active_source" && $batch_idx -eq $active_node_idx ]]; then
          marker="\033[32m→\033[0m "
        fi

        _sing_node_check_save_result "$source" "$region" "$batch_idx" "$node_name" "$probe_status" "$latency" "$reason" "$google_country"
        [[ $is_tty -eq 1 ]] && printf "\r\033[K"
        if [[ "$probe_status" == "OK" ]]; then
          ((ok_count++))
          if [[ "$google_country" == "CN" ]]; then
            ((cn_count++))
            printf "  ${marker}\033[2m%2d\033[0m  \033[32m✓\033[0m  %-7s  \033[31m[CN 送中]\033[0m  %s\n" "$batch_idx" "$latency" "$node_name"
          elif [[ -n "$google_country" ]]; then
            printf "  ${marker}\033[2m%2d\033[0m  \033[32m✓\033[0m  %-7s  \033[36m[%-2s]\033[0m       %s\n" "$batch_idx" "$latency" "$google_country" "$node_name"
          else
            printf "  ${marker}\033[2m%2d\033[0m  \033[32m✓\033[0m  %-7s  %s\n" "$batch_idx" "$latency" "$node_name"
          fi
        else
          ((fail_count++))
          printf "  ${marker}\033[2m%2d\033[0m  \033[31m✗\033[0m  \033[2m%-7s\033[0m  %s\n" "$batch_idx" "-" "$node_name"
        fi
      done

      batch_indices=()
      batch_pids=()
      running=0
    fi
  done

  rm -rf "$result_dir"
  typeset -gi _sing_node_check_last_ok=$ok_count
  typeset -gi _sing_node_check_last_cn=$cn_count
  typeset -gi _sing_node_check_last_checked=$checked

  (( ok_count > 0 ))
}

_sing_node_check_run() {
  local region="$1"
  local source="${2:-}"
  local test_url="${3:-}"
  [[ -z "$test_url" ]] && test_url="https://www.google.com/generate_204"
  local timeout="${4:-8}"
  local limit="${5:-0}"
  local concurrency="${6:-4}"

  _sing_node_check_validate_args "$region" "$timeout" "$limit" "$concurrency" || return 1
  local region_name="${SING_RUN_REGIONS[$region]}"

  local -a target_sources=()
  local -A source_nodes=()
  local src node_data existing_files=0

  if [[ -n "$source" ]]; then
    if ! _sing_source_is_valid "$source"; then
      echo "错误: 未知的源 '$source'" >&2
      echo "可用的源: ${(j:, :)SING_RUN_SOURCE_ORDER}" >&2
      return 1
    fi
    if ! _sing_source_file_exists "$source"; then
      local file
      file=$(_sing_source_get_file "$source" 2>/dev/null)
      echo "错误: 源文件不存在: ${file:-未知}" >&2
      echo "请先运行 'sing-run update-nodes $source' 更新节点数据" >&2
      return 1
    fi
    node_data=$(_sing_region_get_nodes "$region" "$source")
    if [[ $? -ne 0 || -z "$node_data" ]]; then
      echo "错误: $(_sing_source_get_name "$source") ($source) 没有 $region_name ($region) 节点" >&2
      return 1
    fi
    target_sources+=("$source")
    source_nodes[$source]="$node_data"
  else
    for src in "${SING_RUN_SOURCE_ORDER[@]}"; do
      if _sing_source_file_exists "$src"; then
        ((existing_files++))
        node_data=$(_sing_region_get_nodes "$region" "$src" 2>/dev/null)
        if [[ -n "$node_data" ]]; then
          target_sources+=("$src")
          source_nodes[$src]="$node_data"
        fi
      fi
    done
    if [[ $existing_files -eq 0 ]]; then
      echo "错误: 未找到任何源节点文件，请先运行: sing-run update-nodes" >&2
      return 1
    fi
    if [[ ${#target_sources[@]} -eq 0 ]]; then
      echo "错误: 未找到 $region_name ($region) 节点" >&2
      return 1
    fi
  fi

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "                      $region_name ($region) 节点检测"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  local total_ok=0 total_cn=0 total_checked=0 rc=0
  local -a source_stats=()

  for src in "${target_sources[@]}"; do
    _sing_node_check_run_source "$region" "$src" "$test_url" "$timeout" "$limit" "$concurrency" "${source_nodes[$src]}"
    rc=$?
    (( rc >= 128 )) && return $rc
    ((total_ok += _sing_node_check_last_ok))
    ((total_cn += _sing_node_check_last_cn))
    ((total_checked += _sing_node_check_last_checked))
    source_stats+=("${src} ${_sing_node_check_last_ok}/${_sing_node_check_last_checked}")
  done

  local cn_suffix=""
  if (( total_cn > 0 )); then
    cn_suffix=" · \033[31m送中 ${total_cn}\033[0m"
  fi

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  if (( ${#target_sources[@]} > 1 )); then
    echo -e "  可用 ${total_ok}/${total_checked}${cn_suffix} (${(j: · :)source_stats})"
    echo "  切换节点: sing-run $region --source <源> --node <编号>"
  else
    echo -e "  可用 ${total_ok}/${total_checked}${cn_suffix}"
    echo "  切换节点: sing-run $region --source ${target_sources[1]} --node <编号>"
  fi
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""

  (( total_ok > 0 ))
}
