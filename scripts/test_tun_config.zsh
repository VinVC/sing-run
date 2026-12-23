#!/bin/zsh
set -uo pipefail

repo_dir="${0:A:h:h}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

source "$repo_dir/sing-run.sh"

mkdir -p "$tmp_dir/state" "$tmp_dir/logs" "$tmp_dir/cache"

if ! (
  calls=()
  dscacheutil() { calls+=("dscacheutil $*"); }
  killall() { calls+=("killall $*"); }
  sudo() { calls+=("sudo $*"); }
  networksetup() { calls+=("networksetup $*"); return 1; }
  OSTYPE="darwin-test"

  _sing_system_flush_dns_cache
  joined="${(j:|:)calls}"
  [[ "$joined" == *"dscacheutil -flushcache"* ]]
  [[ "$joined" == *"sudo -n killall -HUP mDNSResponder"* ]]
  [[ "$joined" != *"networksetup"* ]]
); then
  echo "macOS DNS cache refresh must not change configured DNS servers" >&2
  exit 1
fi

printf 'fakeip' > "$tmp_dir/cache/cache.db"
if ! _sing_instance_clear_dns_cache "$tmp_dir" || [[ "$(cat "$tmp_dir/cache/cache.db")" != "fakeip" ]]; then
  echo "FakeIP cache must survive a TUN restart" >&2
  exit 1
fi

if ! (
  dig() {
    echo "bootstrap.example.test."
    echo "203.0.113.9"
  }
  python3() { return 1; }
  [[ "$(_sing_system_resolve_ipv4 node.example.test)" == "203.0.113.9" ]]
); then
  echo "bootstrap resolver did not follow a direct-DNS CNAME answer" >&2
  exit 1
fi

SING_RUN_RULES_DIR="$tmp_dir/rules"
SING_RUN_PROXY_RULES="$SING_RUN_RULES_DIR/proxy-domains.txt"
SING_RUN_DIRECT_RULES="$SING_RUN_RULES_DIR/direct-domains.txt"
mkdir -p "$SING_RUN_RULES_DIR"
_sing_rules_add_proxy "*.proxy.example.test" >/dev/null
_sing_rules_add_proxy "192.0.2.27/32" >/dev/null
_sing_rules_add_direct ".direct.example.test" >/dev/null
_sing_rules_add_direct "198.51.100.27" >/dev/null

node_line="test::::vmess::::node.example.test::::21870::::00000000-0000-0000-0000-000000000000::::password::::aes-256-gcm::::0"
config_file="$tmp_dir/config.json"
export SING_RUN_TUN_CORP_DNS="203.0.113.53"

if ! (
  _sing_system_resolve_ipv4() { echo "203.0.113.8"; }
  outbound=$(_sing_template_generate_outbound "$node_line")
  [[ "$(printf '%s' "$outbound" | jq -r '.server')" == "203.0.113.8" ]]
); then
  echo "proxy node hostname was not replaced by its bootstrap IPv4" >&2
  exit 1
fi

if ! (
  _sing_system_resolve_ipv4() { return 1; }
  outbound=$(_sing_template_generate_outbound "$node_line")
  [[ "$(printf '%s' "$outbound" | jq -r '.server')" == "node.example.test" ]]
); then
  echo "proxy node hostname was not preserved after bootstrap lookup failure" >&2
  exit 1
fi

if ! (
  called=false
  _sing_system_resolve_ipv4() { called=true; return 1; }
  ip_node_line="test::::vmess::::192.0.2.9::::21870::::00000000-0000-0000-0000-000000000000::::password::::aes-256-gcm::::0"
  outbound=$(_sing_template_generate_outbound "$ip_node_line")
  [[ "$(printf '%s' "$outbound" | jq -r '.server')" == "192.0.2.9" && "$called" == "false" ]]
); then
  echo "literal proxy node IPv4 must bypass bootstrap lookup" >&2
  exit 1
fi

_sing_system_resolve_ipv4() { return 1; }

SING_RUN_RULESET_DIR="$tmp_dir/rulesets"
mkdir -p "$SING_RUN_RULESET_DIR"
domain_fixture="$tmp_dir/domain-rules.json"
ip_fixture="$tmp_dir/ip-rules.json"
printf '%s\n' '{"version":1,"rules":[{"domain":["builtin.example.test"]}]}' > "$domain_fixture"
printf '%s\n' '{"version":1,"rules":[{"ip_cidr":["192.0.2.0/24"]}]}' > "$ip_fixture"
for filename in "${(@f)$(_sing_ruleset_files_for_template tun-template)}"; do
  fixture="$domain_fixture"
  [[ "$filename" == geoip-* ]] && fixture="$ip_fixture"
  sing-box rule-set compile -o "$SING_RUN_RULESET_DIR/$filename" "$fixture" || exit 1
done

if ! (
  mkdir -p "$tmp_dir/bin"
  printf '#!/bin/sh\nexit 22\n' > "$tmp_dir/bin/curl"
  chmod +x "$tmp_dir/bin/curl"
  export PATH="$tmp_dir/bin:$PATH"
  _sing_template_generate_config "" "utun99" "172.19.99.1/30" 7890 7891 "$node_line" "$tmp_dir" true > "$config_file" &&
    jq -e 'any(.dns.rules[]; .rule_set == "cn" and .server == "direct-dns")
      and any(.route.rules[]; .rule_set == "cn" and .outbound == "cn-direct")
      and all(.route.rule_set[]; .tag != "cn-supplement")' "$config_file" >/dev/null &&
    sing-box check -c "$config_file" >/dev/null
) 2> "$tmp_dir/fallback.log"; then
  cat "$tmp_dir/fallback.log" >&2
  echo "the original CN rule must remain usable when the supplement cannot be downloaded" >&2
  exit 1
fi

supplement_fixture="$tmp_dir/supplement.srs"
printf '%s\n' '{"version":1,"rules":[{"domain":["supplement.example.test"]}]}' > "$domain_fixture"
sing-box rule-set compile -o "$supplement_fixture" "$domain_fixture" || exit 1

if ! (
  cat > "$tmp_dir/bin/curl" <<'MOCK'
#!/bin/sh
while [ "$1" != "-o" ]; do shift; done
cp "$download_response" "$2"
MOCK
  export PATH="$tmp_dir/bin:$PATH"
  export download_response="$supplement_fixture"
  _sing_template_generate_config "" "utun99" "172.19.99.1/30" 7890 7891 "$node_line" "$tmp_dir" true > "$config_file" || exit 1

  download_response="$domain_fixture"
  if _sing_ruleset_command update > /dev/null; then
    exit 1
  fi
  cmp -s "$supplement_fixture" "$SING_RUN_RULESET_DIR/geosite-cn-supplement.srs"
); then
  echo "the supplement must download on demand and survive a malformed update" >&2
  exit 1
fi

if ! python3 - "$config_file" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path) as f:
    config = json.load(f)

inbounds = config.get("inbounds", [])
routes = config.get("route", {}).get("rules", [])
tun_inbound = next((inbound for inbound in inbounds if inbound.get("type") == "tun"), None)

assert not any(inbound.get("tag") == "dns-in" for inbound in inbounds), "TUN config must not depend on /etc/resolver -> dns-in"
assert not any(rule.get("inbound") == "dns-in" for rule in routes), "dns-in route rule must not be present"
assert config.get("route", {}).get("auto_detect_interface") is True, "direct/bootstrap traffic must keep auto_detect_interface"
cache_file = config.get("experimental", {}).get("cache_file", {})
assert cache_file.get("store_fakeip") is True, "FakeIP mappings must persist across TUN restarts"
assert not cache_file.get("store_dns"), "real DNS answers must not persist across home and corp networks"
assert tun_inbound is not None, "TUN inbound must exist"
assert tun_inbound.get("address") == ["172.19.99.1/30", "fd21:3b74:9c5a::1/126"], "TUN must capture both IPv4 and IPv6"
assert tun_inbound.get("auto_route") is True, "TUN must install routes for both address families"
assert "sniff" not in tun_inbound, "legacy inbound sniff was removed in sing-box 1.13"
assert "sniff_override_destination" not in tun_inbound, "legacy inbound sniff_override_destination was removed in sing-box 1.13"
assert any(rule.get("action") == "sniff" for rule in routes), "protocol sniff must be a route action"
assert "geoip-cn" in tun_inbound.get("route_exclude_address_set", []), "CN IPs must bypass TUN routes at system routing layer"

internal = next((s for s in config.get("dns", {}).get("servers", []) if s.get("tag") == "internal-dns"), None)
assert internal is not None, "internal-dns server must exist"
assert internal.get("type") == "udp", "TUN corp DNS must replace local internal-dns with udp"
assert internal.get("server") == "203.0.113.53", "TUN corp DNS must use the discovered corp resolver"

direct = next((o for o in config.get("outbounds", []) if o.get("tag") == "direct"), None)
assert direct is not None, "direct outbound must exist"
assert direct.get("domain_resolver") == "internal-dns", "direct domains must preserve corp split-DNS answers"

fakeip_proxy_idx = next(
    (i for i, rule in enumerate(routes) if {"198.18.0.0/15", "2001:2::/48"}.issubset(rule.get("ip_cidr", [])) and rule.get("outbound") == "proxy"),
    None,
)
private_direct_idx = next(
    (i for i, rule in enumerate(routes) if rule.get("ip_is_private") is True and rule.get("outbound") == "direct"),
    None,
)
assert fakeip_proxy_idx is not None, "IPv4 and IPv6 fakeip ranges must route to proxy"
assert private_direct_idx is not None, "private IP direct rule must remain"
assert fakeip_proxy_idx < private_direct_idx, "fakeip proxy rule must precede private direct rule"

dns_rules = config.get("dns", {}).get("rules", [])
assert config["dns"].get("strategy") == "prefer_ipv4", "TUN DNS must allow AAAA queries"
fakeip_dns = next((s for s in config["dns"]["servers"] if s.get("tag") == "proxy-fakeip"), {})
assert fakeip_dns.get("inet6_range") == "2001:2::/48", "FakeIP must be able to answer AAAA queries"
assert any(rule.get("rule_set") == "openai" and rule.get("server") == "proxy-fakeip" for rule in dns_rules), "OpenAI DNS must use fakeip"
assert any(rule.get("rule_set") == "openai" and rule.get("outbound") == "proxy" for rule in routes), "OpenAI routes must use proxy"
assert any(rule.get("rule_set") == "claude" and rule.get("server") == "proxy-fakeip" for rule in dns_rules), "Claude DNS must use fakeip"
assert any(rule.get("rule_set") == "claude" and rule.get("outbound") == "proxy" for rule in routes), "Claude routes must use proxy"

custom_proxy_route = next(
    (rule for rule in routes if rule.get("outbound") == "proxy" and "proxy.example.test" in rule.get("domain", [])),
    None,
)
assert custom_proxy_route is not None, "custom proxy domain must produce an exact domain matcher"
assert ".proxy.example.test" in custom_proxy_route.get("domain_suffix", []), "custom proxy domain must match subdomains"
assert not any("proxy.example.test" == suffix for suffix in custom_proxy_route.get("domain_suffix", [])), "custom suffix matcher must be explicit"

custom_direct_route = next(
    (rule for rule in routes if rule.get("outbound") == "direct" and "direct.example.test" in rule.get("domain", [])),
    None,
)
assert custom_direct_route is not None, "custom direct domain must produce an exact domain matcher"
assert ".direct.example.test" in custom_direct_route.get("domain_suffix", []), "custom direct domain must match subdomains"

assert any(
    rule.get("outbound") == "proxy" and "192.0.2.27/32" in rule.get("ip_cidr", [])
    for rule in routes
), "custom proxy CIDR must remain an IP route"
assert any(
    rule.get("outbound") == "direct" and "198.51.100.27/32" in rule.get("ip_cidr", [])
    for rule in routes
), "custom direct bare IP must be normalized to /32"

assert any(
    rule.get("server") == "proxy-fakeip" and "proxy.example.test" in rule.get("domain", []) and ".proxy.example.test" in rule.get("domain_suffix", [])
    for rule in dns_rules
), "custom proxy DNS must use fakeip with exact and subdomain matchers"
assert any(
    rule.get("server") == "internal-dns" and "direct.example.test" in rule.get("domain", []) and ".direct.example.test" in rule.get("domain_suffix", [])
    for rule in dns_rules
), "custom direct DNS must use internal DNS with exact and subdomain matchers"
assert any(
    rule.get("server") == "internal-dns" and "^[^.]+$" in rule.get("domain_regex", [])
    for rule in dns_rules
), "single-label intranet hostnames must use internal-dns"
assert any(
    rule.get("outbound") == "direct" and "^[^.]+$" in rule.get("domain_regex", [])
    for rule in routes
), "single-label intranet hostnames must route direct"
PY
then
  exit 1
fi

if ! sing-box check -c "$config_file" >/dev/null; then
  echo "sing-box check failed" >&2
  exit 1
fi

# Generate each mode with a discovered resolver and with native DNS fallback.
unset SING_RUN_TUN_CORP_DNS
_sing_system_get_all_dns() {
  printf '%s\n' '203.0.113.53'
  if [[ -n "$private_resolver" ]]; then
    printf '%s\n' "$private_resolver"
  fi
}

for mode in proxy reverse tun; do
  auto_route=false
  SING_RUN_REVERSE=false
  default_resolver=proxy-dns
  cn_dns=direct-dns
  cn_outbound=cn-direct
  case "$mode" in
    reverse) SING_RUN_REVERSE=true; default_resolver=direct-dns; cn_dns=proxy-dns; cn_outbound=proxy ;;
    tun) auto_route=true ;;
  esac
  for private_resolver in 192.168.10.53 ""; do
    if ! _sing_template_generate_config "" "utun99" "172.19.99.1/30" 7890 7891 \
          "$node_line" "$tmp_dir" "$auto_route" > "$config_file" ||
       ! jq -e --arg resolver "$private_resolver" --arg default "$default_resolver" \
         --arg cn_dns "$cn_dns" --arg cn_outbound "$cn_outbound" \
         --arg supplement "$SING_RUN_RULESET_DIR/geosite-cn-supplement.srs" '
         [.dns.servers[] | select(.tag == "internal-dns")] ==
           (if $resolver == "" then [{type: "local", tag: "internal-dns"}]
            else [{type: "udp", tag: "internal-dns", server: $resolver}] end)
         and any(.outbounds[]; .tag == "direct" and .domain_resolver == "internal-dns")
         and any(.outbounds[]; .tag == "proxy" and .domain_resolver == "direct-dns")
         and .route.default_domain_resolver == $default
         and any(.route.rule_set[]; .tag == "cn-supplement" and .path == $supplement)
         and any(.dns.rules[]; .rule_set == ["cn", "cn-supplement"] and .server == $cn_dns)
         and any(.route.rules[]; .rule_set == ["cn", "cn-supplement"] and .outbound == $cn_outbound)
         and (if $cn_outbound == "cn-direct" then
           any(.outbounds[]; .tag == $cn_outbound and .type == "direct" and .domain_resolver == $cn_dns)
         else true end)
       ' "$config_file" >/dev/null ||
       ! sing-box check -c "$config_file" >/dev/null; then
      echo "DNS config regression in $mode mode (private resolver: ${private_resolver:-none})" >&2
      exit 1
    fi
  done
done

# Verify TUN DNS takeover preserves DHCP intranet DNS and restores original state.
if ! (
  OSTYPE="darwin-test"
  SING_RUN_DIR="$tmp_dir/dns-lifecycle"
  mkdir -p "$SING_RUN_DIR/state"

  typeset -A mock_dns=(
    ["Wi-Fi"]="There aren't any DNS Servers set on Wi-Fi."
    ["USB LAN"]="10.0.0.53"
  )
  dscacheutil() { :; }
  killall() { :; }
  sudo() { "$@"; }
  route() { echo "  interface: en0"; }
  ipconfig() {
    if [[ "$1" == "getpacket" && "$2" == "en0" ]]; then
      echo "domain_name_server (ip_mult): {192.168.1.1}"
    fi
  }
  ifconfig() {
    case "$1" in
      en0) echo "	inet 192.168.1.8 netmask 0xffffff00" ;;
      en13) echo "	inet 10.0.0.9 netmask 0xffffff00" ;;
      *) return 1 ;;
    esac
  }
  networksetup() {
    case "$1" in
      -listnetworkserviceorder)
        cat <<'EOF'
An asterisk (*) denotes that a network service is disabled.
(1) USB LAN
(Hardware Port: USB LAN, Device: en13)

(2) Wi-Fi
(Hardware Port: Wi-Fi, Device: en0)

(*) Disabled Service
(Hardware Port: Ethernet, Device: en5)
EOF
        ;;
      -getdnsservers)
        print -r -- "${mock_dns[$2]}"
        ;;
      -setdnsservers)
        local svc="$2"
        shift 2
        if [[ "$1" == "Empty" ]]; then
          mock_dns[$svc]="There aren't any DNS Servers set on $svc."
        else
          mock_dns[$svc]="${(F)@}"
        fi
        ;;
    esac
  }

  # 1) Initial start: scutil --dns has 192.168.1.1
  _sing_system_get_all_dns() { printf '%s\n' "fe80::1%en0" "192.168.1.1"; }
  [[ "$(_sing_system_corp_dns)" == "192.168.1.1" ]] || exit 1

  _sing_system_activate_tun_dns "172.19.4.1/30"
  [[ "${mock_dns[Wi-Fi]}" == $'172.19.4.2\nfd21:3b74:9c5a::2' ]] || exit 1
  [[ "${mock_dns[USB LAN]}" == $'172.19.4.2\nfd21:3b74:9c5a::2' ]] || exit 1

  # 2) While TUN DNS is active, scutil --dns only shows TUN IPs; corp_dns must
  #    ignore 172.19.4.2 and recover 192.168.1.1 from DHCP getpacket, and switching
  #    TUN regions must not overwrite the original pre-TUN backup.
  _sing_system_get_all_dns() { printf '%s\n' "172.19.4.2" "fd21:3b74:9c5a::2"; }
  [[ "$(_sing_system_corp_dns)" == "192.168.1.1" ]] || exit 1

  _sing_system_activate_tun_dns "172.19.0.1/30"
  [[ "${mock_dns[Wi-Fi]}" == $'172.19.0.2\nfd21:3b74:9c5a::2' ]] || exit 1

  # 3) Stop TUN: Wi-Fi returns to DHCP Empty, USB LAN returns to custom 10.0.0.53
  _sing_system_restore_tun_dns
  [[ "${mock_dns[Wi-Fi]}" == "There aren't any DNS Servers set on Wi-Fi." ]] || exit 1
  [[ "${mock_dns[USB LAN]}" == "10.0.0.53" ]] || exit 1
  [[ ! -e "$(_sing_system_tun_dns_backup_file)" ]] || exit 1

  # 4) Crash self-healing when backup file was lost
  mock_dns["Wi-Fi"]=$'172.19.4.2\nfd21:3b74:9c5a::2'
  _sing_system_restore_tun_dns
  [[ "${mock_dns[Wi-Fi]}" == "There aren't any DNS Servers set on Wi-Fi." ]] || exit 1
); then
  echo "TUN DNS lifecycle and DHCP intranet preservation test failed" >&2
  exit 1
fi

echo "proxy, reverse proxy, and TUN DNS config regression tests passed"
