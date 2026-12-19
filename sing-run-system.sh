#!/bin/zsh
# sing-run-system.sh: System utilities for sing-run
# Provides system integration functions (DNS, network interfaces, etc.)

# =============================================================================
# DNS Detection
# =============================================================================

# Get primary system DNS server
_sing_system_get_dns() {
  local servers=($(_sing_system_get_all_dns))
  if [[ ${#servers[@]} -gt 0 ]]; then
    echo "${servers[1]}"
  else
    echo "223.5.5.5"
  fi
}

# Get all unique system DNS servers (one per line)
_sing_system_get_all_dns() {
  local -a servers=()

  if [[ "$OSTYPE" == "darwin"* ]]; then
    servers=($(scutil --dns 2>/dev/null | grep "nameserver" | awk '{print $3}' | sort -u))
  elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
    servers=($(grep "^nameserver" /etc/resolv.conf 2>/dev/null | awk '{print $2}' | sort -u))
  fi

  if [[ ${#servers[@]} -eq 0 ]]; then
    echo "223.5.5.5"
    return
  fi

  for s in "${servers[@]}"; do
    echo "$s"
  done
}

_sing_system_is_tun_dns_ip() {
  local ip="$1"
  [[ "$ip" =~ '^172\.19\.([0-9]{1,3}\.)[0-9]{1,3}$' ]] && return 0
  [[ "$ip" =~ '^198\.1[89]\.([0-9]{1,3}\.)[0-9]{1,3}$' ]] && return 0
  [[ "${ip:l}" == fd21:3b74:9c5a:* ]] && return 0
  return 1
}

_sing_system_is_private_ipv4() {
  local ip="$1"
  [[ "$ip" == *:* ]] && return 1
  _sing_system_is_tun_dns_ip "$ip" && return 1
  [[ "$ip" =~ '^10\.([0-9]{1,3}\.){2}[0-9]{1,3}$' ]] && return 0
  [[ "$ip" =~ '^192\.168\.([0-9]{1,3}\.)[0-9]{1,3}$' ]] && return 0
  if [[ "$ip" =~ '^172\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$' ]]; then
    local second="${match[1]}"
    (( second >= 16 && second <= 31 )) && return 0
  fi
  return 1
}

# Read raw DHCP-assigned DNS servers on macOS physical interfaces.
# Unlike scutil --dns, ipconfig getpacket still reports the router/corporate
# DHCP DNS server while TUN has overridden the active service's DNS settings.
_sing_system_get_dhcp_dns() {
  [[ "$OSTYPE" == darwin* ]] || return 0
  command -v ipconfig >/dev/null 2>&1 || return 0

  local -a devs=()
  local default_dev="" dev="" packet="" ip=""
  default_dev=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2; exit}')
  if [[ "$default_dev" == en[0-9]* ]]; then
    devs+=("$default_dev")
  fi

  if command -v networksetup >/dev/null 2>&1; then
    while IFS= read -r dev; do
      [[ -n "$dev" ]] && (( ! ${devs[(Ie)$dev]} )) && devs+=("$dev")
    done < <(
      networksetup -listnetworkserviceorder 2>/dev/null |
        sed -nE 's/.*Device: (en[0-9]+)\)$/\1/p'
    )
  fi

  (( ${#devs[@]} == 0 )) && devs=(en0)

  for dev in "${devs[@]}"; do
    packet=$(ipconfig getpacket "$dev" 2>/dev/null) || continue
    [[ -z "$packet" ]] && continue
    while IFS= read -r ip; do
      [[ -n "$ip" ]] && echo "$ip"
    done < <(
      printf '%s\n' "$packet" |
        awk '/domain_name_server/ {print}' |
        grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}'
    )
  done
}

# Return the private resolver supplied by the current LAN / corporate network.
_sing_system_corp_dns() {
  if [[ -n "${SING_RUN_TUN_CORP_DNS:-}" ]]; then
    echo "${SING_RUN_TUN_CORP_DNS%% *}"
    return 0
  fi

  local server saw_tun_dns=0
  for server in $(_sing_system_get_all_dns); do
    if _sing_system_is_tun_dns_ip "$server"; then
      saw_tun_dns=1
      continue
    fi
    if _sing_system_is_private_ipv4 "$server"; then
      echo "$server"
      return 0
    fi
  done

  if (( saw_tun_dns == 1 )); then
    for server in $(_sing_system_get_dhcp_dns); do
      if _sing_system_is_private_ipv4 "$server"; then
        echo "$server"
        return 0
      fi
    done
  fi
  return 1
}

# Use the corporate resolver explicitly for direct traffic, including when
# a separate TUN instance is handling the system resolver's traffic.
_sing_system_apply_corp_dns() {
  local config="$1"
  local corp_dns
  corp_dns=$(_sing_system_corp_dns) || true
  [[ -z "$corp_dns" ]] && { printf '%s' "$config"; return 0; }

  printf '%s' "$config" | jq --arg server "$corp_dns" '
    .dns.servers = [
      .dns.servers[] |
      if .tag == "internal-dns" then
        {type: "udp", tag: "internal-dns", server: $server}
      else . end
    ]
  '
}

# Resolve proxy bootstrap hostnames before sing-box starts. This avoids a
# circular dependency when the DNS answer contains a CNAME and proxy-dns
# itself depends on the proxy outbound.
_sing_system_resolve_ipv4() {
  local host="$1"

  # TUN may currently have a broken proxy bootstrap path, so query a direct
  # mainland resolver first. `+short` can contain CNAME lines; keep the A row.
  if command -v dig >/dev/null 2>&1; then
    local -a bootstrap_dns
    bootstrap_dns=(${=${SING_RUN_BOOTSTRAP_DNS:-"223.5.5.5 119.29.29.29"}})
    local dns answer
    for dns in "${bootstrap_dns[@]}"; do
      answer=$(dig "@$dns" +time=2 +tries=1 +short "$host" A 2>/dev/null | \
        awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { value=$0 } END { print value }')
      if [[ -n "$answer" ]]; then
        echo "$answer"
        return 0
      fi
    done
  fi

  # Portable fallback for systems without dig.
  python3 - "$host" <<'PY' 2>/dev/null
import signal
import socket
import sys


def timeout(_signum, _frame):
    raise TimeoutError


signal.signal(signal.SIGALRM, timeout)
signal.alarm(5)
try:
    addresses = socket.getaddrinfo(
        sys.argv[1],
        None,
        socket.AF_INET,
        socket.SOCK_STREAM,
    )
except (OSError, TimeoutError):
    raise SystemExit(1)
finally:
    signal.alarm(0)

for address in addresses:
    ip = address[4][0]
    if ip:
        print(ip)
        raise SystemExit(0)
raise SystemExit(1)
PY
}

# Flush stale resolver answers after TUN routing changes. This intentionally
# does not alter DNS servers configured by DHCP or the user.
_sing_system_flush_dns_cache() {
  [[ "$OSTYPE" == darwin* ]] || return 0

  dscacheutil -flushcache >/dev/null 2>&1 || \
    sudo -n dscacheutil -flushcache >/dev/null 2>&1 || true
  sudo -n killall -HUP mDNSResponder >/dev/null 2>&1 || \
    killall -HUP mDNSResponder >/dev/null 2>&1 || true
}

# Throttled sing-box stable update check (writes local cache, never fails callers).
_sing_core_check_update() {
  [[ "${SING_RUN_SKIP_CORE_CHECK:-}" == "1" ]] && return 0
  local script="${SING_RUN_SCRIPT_DIR:-}/scripts/sing_box_update.py"
  local cache="${SING_RUN_DIR:-}/state/sing-box-update.json"
  local interval="${SING_RUN_CORE_CHECK_INTERVAL_HOURS:-24}"
  [[ -f "$script" && -n "${SING_RUN_DIR:-}" ]] || return 0
  python3 "$script" check --cache "$cache" --interval-hours "$interval" "$@" >/dev/null 2>&1 || true
}

# Offline-only reminder shown at the end of `sing-run status`.
_sing_core_print_update_notice() {
  [[ "${SING_RUN_SKIP_CORE_CHECK:-}" == "1" ]] && return 0
  local script="${SING_RUN_SCRIPT_DIR:-}/scripts/sing_box_update.py"
  local cache="${SING_RUN_DIR:-}/state/sing-box-update.json"
  [[ -f "$script" && -f "$cache" ]] || return 0
  python3 "$script" status --cache "$cache" 2>/dev/null || true
}

_sing_system_run_networksetup() {
  if typeset -f networksetup >/dev/null 2>&1 || [[ $(id -u) -eq 0 ]]; then
    networksetup "$@"
  elif sudo -n true 2>/dev/null; then
    sudo -n networksetup "$@"
  else
    networksetup "$@" 2>/dev/null || sudo networksetup "$@"
  fi
}

# Emit enabled macOS Ethernet/Wi-Fi services as "Service Name<TAB>enX".
_sing_system_list_network_services() {
  [[ "$OSTYPE" == darwin* ]] || return 0
  command -v networksetup >/dev/null 2>&1 || return 0

  networksetup -listnetworkserviceorder 2>/dev/null | awk '
    /^\([0-9]+\) / {
      svc = $0
      sub(/^\([0-9]+\) /, "", svc)
      next
    }
    /^\(\*\) / {
      svc = ""
      next
    }
    svc != "" && match($0, /Device: en[0-9]+\)$/) {
      dev = substr($0, RSTART + 8, RLENGTH - 9)
      printf "%s\t%s\n", svc, dev
      svc = ""
    }
  '
}

# Emit enabled macOS services whose physical en* interface currently holds IPv4.
_sing_system_list_active_services() {
  local svc dev
  while IFS=$'\t' read -r svc dev; do
    [[ -z "$svc" || -z "$dev" ]] && continue
    if ifconfig "$dev" 2>/dev/null | grep -qE '(^|[[:space:]])inet [0-9]+\.'; then
      echo "$svc"
    fi
  done < <(_sing_system_list_network_services)
}

_sing_system_tun_dns_backup_file() {
  echo "${SING_RUN_DIR}/state/tun-dns-backup.json"
}

# Point active macOS network services at the TUN peer DNS addresses so queries
# do not leak out of same-subnet LAN gateways (e.g. 192.168.1.1 / fe80::1%en0),
# while sing-box forwards intranet domains to the DHCP-discovered internal-dns.
_sing_system_activate_tun_dns() {
  [[ "$OSTYPE" == darwin* ]] || return 0
  [[ "${SING_RUN_MANAGE_TUN_DNS:-true}" != "false" ]] || return 0
  command -v networksetup >/dev/null 2>&1 || return 0

  local ip_cidr="$1"
  [[ -n "$ip_cidr" ]] || return 0

  # Require an explicit LAN/corp upstream so internal-dns is UDP, never local.
  local corp_dns
  corp_dns=$(_sing_system_corp_dns 2>/dev/null) || true
  [[ -n "$corp_dns" ]] || return 0

  local base_v4="${ip_cidr%%/*}"
  local tun_dns_v4="${base_v4%.*}.2"
  local tun_dns_v6="fd21:3b74:9c5a::2"
  local backup_file
  backup_file=$(_sing_system_tun_dns_backup_file)
  mkdir -p "${backup_file:h}"

  local -a services=()
  local svc
  while IFS= read -r svc; do
    [[ -n "$svc" ]] && services+=("$svc")
  done < <(_sing_system_list_active_services)
  (( ${#services[@]} > 0 )) || return 0

  local raw line
  for svc in "${services[@]}"; do
    raw=$(networksetup -getdnsservers "$svc" 2>/dev/null) || raw=""
    local -a orig=()
    if [[ "$raw" != *"There aren't any DNS Servers"* ]]; then
      while IFS= read -r line; do
        line="${${line## }%% }"
        [[ -z "$line" ]] && continue
        _sing_system_is_tun_dns_ip "$line" && continue
        orig+=("$line")
      done <<< "$raw"
    fi

    BACKUP_FILE="$backup_file" SERVICE_NAME="$svc" ORIG_SERVERS="${(F)orig}" python3 - <<'PY'
import json
import os
from pathlib import Path

path = Path(os.environ["BACKUP_FILE"])
try:
    data = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
except Exception:
    data = {}

services = data.setdefault("services", {})
svc = os.environ["SERVICE_NAME"]
if svc not in services:
    services[svc] = [s for s in os.environ.get("ORIG_SERVERS", "").splitlines() if s]
path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY

    _sing_system_run_networksetup -setdnsservers "$svc" "$tun_dns_v4" "$tun_dns_v6" >/dev/null 2>&1 || true
  done
}

# Restore original DNS settings (DHCP Empty or prior manual servers) on TUN stop.
_sing_system_restore_tun_dns() {
  [[ "$OSTYPE" == darwin* ]] || return 0
  command -v networksetup >/dev/null 2>&1 || return 0

  local backup_file restored=0
  backup_file=$(_sing_system_tun_dns_backup_file)

  if [[ -f "$backup_file" ]]; then
    local entry svc servers_joined
    while IFS=$'\t' read -r svc servers_joined; do
      [[ -z "$svc" ]] && continue
      if [[ -z "$servers_joined" ]]; then
        _sing_system_run_networksetup -setdnsservers "$svc" Empty >/dev/null 2>&1 || true
      else
        local -a srv_list=(${(s:,:)servers_joined})
        _sing_system_run_networksetup -setdnsservers "$svc" "${srv_list[@]}" >/dev/null 2>&1 || true
      fi
      restored=1
    done < <(
      BACKUP_FILE="$backup_file" python3 - <<'PY' 2>/dev/null
import json
import os
from pathlib import Path

path = Path(os.environ["BACKUP_FILE"])
try:
    data = json.loads(path.read_text(encoding="utf-8"))
except Exception:
    raise SystemExit(0)

for svc, srvs in (data.get("services") or {}).items():
    if isinstance(srvs, list):
        print(f"{svc}\t{','.join(str(x) for x in srvs if x)}")
PY
    )
    rm -f "$backup_file"
  fi

  # Self-heal any service left pointing solely at sing-run TUN DNS after a crash.
  local dev="" raw="" line="" has_tun=0 has_other=0
  svc=""
  while IFS=$'\t' read -r svc dev; do
    [[ -z "$svc" ]] && continue
    raw=$(networksetup -getdnsservers "$svc" 2>/dev/null) || continue
    [[ "$raw" == *"There aren't any DNS Servers"* ]] && continue
    has_tun=0
    has_other=0
    while IFS= read -r line; do
      line="${${line## }%% }"
      [[ -z "$line" ]] && continue
      if _sing_system_is_tun_dns_ip "$line"; then
        has_tun=1
      else
        has_other=1
      fi
    done <<< "$raw"
    if (( has_tun == 1 && has_other == 0 )); then
      _sing_system_run_networksetup -setdnsservers "$svc" Empty >/dev/null 2>&1 || true
      restored=1
    fi
  done < <(_sing_system_list_network_services)

  if (( restored == 1 )); then
    _sing_system_flush_dns_cache
  fi
}

# =============================================================================
# System Information
# =============================================================================

# Get OS type in human-readable format
_sing_system_get_os_type() {
  case "$OSTYPE" in
    darwin*)
      echo "macOS"
      ;;
    linux-gnu*)
      if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        echo "$NAME"
      else
        echo "Linux"
      fi
      ;;
    *)
      echo "$OSTYPE"
      ;;
  esac
}

# Check if running with root privileges
_sing_system_is_root() {
  [[ $(id -u) -eq 0 ]]
}

# Check if sudo is available and configured
_sing_system_check_sudo() {
  if ! command -v sudo &> /dev/null; then
    return 1
  fi
  
  # Test if sudo is configured (without actually running as root)
  sudo -n true 2>/dev/null
  return $?
}

# =============================================================================
# Dependency Check
# =============================================================================

# Check if sing-box is installed
_sing_system_check_sing_box() {
  if ! command -v sing-box &> /dev/null; then
    echo "错误: sing-box 未安装" >&2
    echo "" >&2
    echo "安装方法:" >&2
    
    if [[ "$OSTYPE" == "darwin"* ]]; then
      echo "  macOS (Homebrew):" >&2
      echo "    brew install sing-box" >&2
    elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
      echo "  Debian/Ubuntu:" >&2
      echo "    curl -fsSL https://sing-box.app/gpg.key | sudo gpg --dearmor -o /usr/share/keyrings/sagernet.gpg" >&2
      echo "    echo 'deb [signed-by=/usr/share/keyrings/sagernet.gpg] https://deb.sagernet.org/ * *' | sudo tee /etc/apt/sources.list.d/sagernet.list" >&2
      echo "    sudo apt update && sudo apt install sing-box" >&2
    fi
    
    echo "" >&2
    echo "  或访问: https://github.com/SagerNet/sing-box/releases" >&2
    return 1
  fi
  
  return 0
}

# Check if required tools are installed
_sing_system_check_dependencies() {
  local missing_tools=()
  
  # Check sing-box
  if ! command -v sing-box &> /dev/null; then
    missing_tools+=("sing-box")
  fi
  
  # Check yq (for YAML parsing)
  if ! command -v yq &> /dev/null; then
    missing_tools+=("yq")
  fi
  
  # Check jq (for JSON processing)
  if ! command -v jq &> /dev/null; then
    missing_tools+=("jq")
  fi
  
  if [[ ${#missing_tools[@]} -gt 0 ]]; then
    echo "错误: 缺少必要的工具" >&2
    echo "" >&2
    for tool in "${missing_tools[@]}"; do
      echo "  - $tool" >&2
    done
    echo "" >&2
    return 1
  fi
  
  return 0
}

# =============================================================================
# Network Testing
# =============================================================================

# Test local TCP reachability rather than inspecting process ownership.
# On macOS, unprivileged lsof cannot see root-owned TUN listeners.
_sing_system_is_port_listening() {
  local port="$1"
  python3 - "$port" <<'PY'
import socket
import sys

try:
    with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=2):
        pass
except (OSError, ValueError, OverflowError):
    sys.exit(1)
PY
}

# Inspect whether the current user can bind 127.0.0.1:<port> with SO_REUSEADDR.
# Prints:
#   FREE      (exit 0) - bind succeeded
#   LISTENING (exit 1) - an active listener accepts TCP connections on the port
#   TIME_WAIT (exit 2) - no listener, but kernel PCB (e.g. root-owned TIME_WAIT
#                        after stopping a TUN instance) blocks non-root bind
_sing_system_port_bind_state() {
  local port="$1"
  python3 - "$port" <<'PY' 2>/dev/null
import socket
import sys

port = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    s.bind(("127.0.0.1", port))
    print("FREE")
    sys.exit(0)
except OSError:
    pass
finally:
    try:
        s.close()
    except Exception:
        pass

c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
c.settimeout(0.5)
try:
    if c.connect_ex(("127.0.0.1", port)) == 0:
        print("LISTENING")
        sys.exit(1)
finally:
    try:
        c.close()
    except Exception:
        pass

print("TIME_WAIT")
sys.exit(2)
PY
}

# Wait until all given 127.0.0.1 ports can be bound by the current user.
# Handles macOS cross-UID TIME_WAIT drain (up to 2*MSL = 30s) when downgrading
# an instance from root TUN mode to unprivileged proxy mode.
_sing_system_wait_ports_bindable() {
  local max_time_wait="${SING_RUN_PORT_TIME_WAIT_SECS:-35}"
  local max_listen="${SING_RUN_PORT_LISTEN_WAIT_SECS:-10}"
  local -a ports=("$@")
  local waited=0 printed=0 is_tty=0
  [[ -t 1 ]] && is_tty=1

  local p state blocked_port="" blocked_state=""
  while true; do
    blocked_port=""
    blocked_state=""
    for p in "${ports[@]}"; do
      [[ -z "$p" ]] && continue
      state=$(_sing_system_port_bind_state "$p")
      if [[ "$state" != "FREE" ]]; then
        blocked_port="$p"
        blocked_state="$state"
        break
      fi
    done

    if [[ -z "$blocked_port" ]]; then
      if (( printed == 1 )); then
        if (( is_tty == 1 )); then
          printf "\r\033[K"
        else
          echo ""
        fi
      fi
      return 0
    fi

    if [[ "$blocked_state" == "LISTENING" ]] && (( waited >= max_listen )); then
      (( printed == 1 )) && echo ""
      return 1
    fi
    if (( waited >= max_time_wait )); then
      (( printed == 1 )) && echo ""
      return 1
    fi

    ((waited++))
    if (( is_tty == 1 )); then
      printf "\r\033[K⏳ 等待系统释放端口 127.0.0.1:%s (%ds)..." "$blocked_port" "$waited"
      printed=1
    elif (( printed == 0 )); then
      printf "⏳ 等待系统释放端口 127.0.0.1:%s..." "$blocked_port"
      printed=1
    fi
    sleep 1
  done
}

# Wait until no active listener is accepting connections on the given ports.
# Used before starting root TUN sing-box (which can bind over TIME_WAIT).
_sing_system_wait_ports_not_listening() {
  local max_listen="${SING_RUN_PORT_LISTEN_WAIT_SECS:-10}"
  local -a ports=("$@")
  local waited=0 p blocked=""

  while true; do
    blocked=""
    for p in "${ports[@]}"; do
      [[ -n "$p" ]] && _sing_system_is_port_listening "$p" && { blocked="$p"; break; }
    done
    [[ -z "$blocked" ]] && return 0
    (( waited >= max_listen )) && return 1
    ((waited++))
    sleep 1
  done
}

# =============================================================================
# Utility Functions
# =============================================================================

# Cleanup function for interrupted operations
_sing_system_cleanup() {
  # Cleanup logic if needed
  # Silent cleanup - don't print messages
}

# Register cleanup on script exit (only for INT and TERM, not EXIT)
trap _sing_system_cleanup INT TERM
