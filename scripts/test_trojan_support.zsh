#!/bin/zsh
# Regression tests for Trojan URI subscription parsing, region loading, and outbound generation.

set -euo pipefail

REPO_DIR="${0:A:h:h}"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

raw_file="$TMP_DIR/sub.txt"
yaml_file="$TMP_DIR/proxies-trojan.yaml"

trojan_uri='trojan://s3cr%3At-pass@jp.example.test:443?allowInsecure=1&peer=fallback.example.test&sni=edge.example.test#%E6%97%A5%E6%9C%AC1%20Trojan'
trojan_peer_uri='trojan://plain-pass@us.example.test:8443?allowInsecure=true&peer=peer.example.test#%E7%BE%8E%E5%9B%BD1%20Trojan'
printf '%s' "$(printf '%s\n%s\n' "$trojan_uri" "$trojan_peer_uri" | base64 | tr -d '\n' | tr -d '=')" > "$raw_file"

python3 "$REPO_DIR/scripts/parse_uri_subscription.py" "$raw_file" "$yaml_file" >/dev/null 2>&1 || {
  echo "trojan subscription parser failed" >&2
  exit 1
}

[[ "$(yq e '.proxies | length' "$yaml_file")" == "2" ]] || { echo "expected 2 trojan proxies" >&2; exit 1; }
[[ "$(yq e '.proxies[0].type' "$yaml_file")" == "trojan" ]] || { echo "expected type trojan" >&2; exit 1; }
[[ "$(yq e '.proxies[0].password' "$yaml_file")" == "s3cr:t-pass" ]] || { echo "expected decoded password" >&2; exit 1; }
[[ "$(yq e '.proxies[0].sni' "$yaml_file")" == "edge.example.test" ]] || { echo "expected sni to take priority over peer" >&2; exit 1; }
[[ "$(yq e '.proxies[0]."skip-cert-verify"' "$yaml_file")" == "true" ]] || { echo "expected skip-cert-verify true" >&2; exit 1; }
[[ "$(yq e '.proxies[1].sni' "$yaml_file")" == "peer.example.test" ]] || { echo "expected peer fallback as sni" >&2; exit 1; }
[[ "$(yq e '.proxies[1]."skip-cert-verify"' "$yaml_file")" == "true" ]] || { echo "expected allowInsecure=true -> skip-cert-verify true" >&2; exit 1; }

source "$REPO_DIR/sing-run-system.sh"
source "$REPO_DIR/sing-run-region.sh"
source "$REPO_DIR/sing-run-template.sh"

_sing_source_get_file() { echo "$yaml_file"; }
_sing_system_resolve_ipv4() { return 1; }

jp_line=$(_sing_region_get_nodes jp fixture | head -n 1)
[[ -n "$jp_line" ]] || { echo "region loader returned no jp trojan node" >&2; exit 1; }

outbound_json=$(_sing_template_generate_outbound "$jp_line")
printf '%s' "$outbound_json" | jq -e '
  .type == "trojan"
  and .tag == "proxy"
  and .server == "jp.example.test"
  and .server_port == 443
  and .password == "s3cr:t-pass"
  and .domain_resolver == "direct-dns"
  and .tls.enabled == true
  and .tls.server_name == "edge.example.test"
  and .tls.insecure == true
' >/dev/null || {
  echo "trojan outbound generation failed:" >&2
  printf '%s\n' "$outbound_json" >&2
  exit 1
}

echo "ALL TROJAN SUPPORT TESTS PASSED"
