#!/bin/zsh
set -uo pipefail

repo_dir="${0:A:h:h}"
tmp_dir=$(mktemp -d) || exit 1
server_pid=""
trap 'if [[ -n "$server_pid" ]]; then kill "$server_pid"; wait "$server_pid" 2>/dev/null; fi; rm -rf "$tmp_dir"' EXIT
SING_RUN_DIR="$tmp_dir"
source "$repo_dir/sing-run-region.sh"
source "$repo_dir/sing-run-template.sh"
source "$repo_dir/sing-run-node-check.sh"
SING_RUN_TEMPLATES_DIR="$repo_dir/templates"

fail() {
  print -u2 -r -- "$1"
  exit 1
}

python3 - "$tmp_dir/port" <<'PY' &
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys

class Proxy(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_CONNECT(self):
        if self.path != "probe.example.test:80":
            self.send_error(502)
            return
        self.send_response(200)
        self.end_headers()
        while self.rfile.readline() not in (b"\r\n", b""):
            pass
        self.wfile.write(b"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")

with ThreadingHTTPServer(("127.0.0.1", 0), Proxy) as server:
    Path(sys.argv[1]).write_text(str(server.server_port))
    server.serve_forever()
PY
server_pid=$!
for attempt in {1..100}; do
  [[ -s "$tmp_dir/port" ]] && break
  sleep 0.05
done
[[ -s "$tmp_dir/port" ]] || fail "proxy server did not start"
proxy_port=$(cat "$tmp_dir/port")

_sing_template_generate_outbound() {
  printf '{"type":"http","tag":"proxy","server":"127.0.0.1","server_port":%s}\n' "$proxy_port"
}

typeset -a probes=()
for index in {1..8}; do
  NO_PROXY='*' _sing_node_check_probe synthetic http://probe.example.test/ 5 > "$tmp_dir/$index" &
  probes+=("$!")
done
for index in {1..8}; do
  wait "$probes[$index]" || fail "probe $index failed"
  [[ "$(< "$tmp_dir/$index")" == OK\|<1->ms\|HTTP\ 204 ]] || fail "unexpected probe output: $(< "$tmp_dir/$index")"
done

[[ "$(_sing_node_check_format_latency "1.454375")" == "1454ms" ]] || fail "latency rounding failed"
[[ "$(_sing_node_check_format_latency "0.0001")" == "1ms" ]] || fail "sub-ms clamp failed"

_sing_node_check_probe() {
  print -r -- "$1|$2" >> "$tmp_dir/calls"
  if [[ "$1" == recovers ]]; then
    print -r -- 'OK|240ms|HTTP 204'
  else
    print -r -- 'FAIL|-|curl: (35) synthetic disconnect'
    return 1
  fi
}
failure='FAIL|-|curl: (35) synthetic disconnect'
primary=https://primary.example.test
[[ "$(_sing_node_check_retest "$failure" recovers "$primary" 5)" == 'OK|240ms|HTTP 204' ]] || fail "retest recovery mismatch"
[[ "$(_sing_node_check_retest "$failure" fails "$primary" 5)" == "$failure" ]] || fail "retest failure mismatch"
[[ "$(_sing_node_check_retest 'FAIL|-|SOCKS 端口未就绪' fails "$primary" 5)" == 'FAIL|-|SOCKS 端口未就绪' ]] || fail "non-network failure should not retest"
[[ "$(< "$tmp_dir/calls")" == "$(printf '%s\n' "recovers|$primary" "fails|$primary")" ]] || fail "unexpected retest call sequence"

# End-to-end grouped multi-source output test (synthetic providers only)
SING_RUN_SOURCE_ORDER=(pa pb pc)
typeset -A SING_RUN_SOURCES=(
  [pa]="ProviderA"
  [pb]="ProviderB"
  [pc]="ProviderC"
)
_sing_source_is_valid() { [[ -n "${SING_RUN_SOURCES[$1]:-}" ]]; }
_sing_source_file_exists() { [[ -n "${SING_RUN_SOURCES[$1]:-}" ]]; }
_sing_source_get_name() { print -r -- "${SING_RUN_SOURCES[$1]}"; }
_sing_source_get_color() { print -r -- "36"; }
_sing_instance_is_running() { [[ "$1" == "usa" ]]; }
_sing_source_get_instance() { print -r -- "pb"; }
_sing_instance_get_node() { print -r -- "1"; }
_sing_region_get_nodes() {
  case "$2" in
    pa)
      printf '%s\n' \
        '美国-A1::::ss::::127.0.0.1::::1001::::-::::p::::aes-128-gcm::::0::::' \
        '美国-A2::::ss::::127.0.0.1::::1002::::-::::p::::aes-128-gcm::::0::::'
      ;;
    pb)
      printf '%s\n' \
        '美国-B1::::vless::::127.0.0.1::::2001::::u::::-::::-::::0::::' \
        '美国-B2 50%::::vless::::127.0.0.1::::2002::::u::::-::::-::::0::::' \
        '美国-B3::::vless::::127.0.0.1::::2003::::u::::-::::-::::0::::'
      ;;
    pc)
      # Source with no nodes in this region must be skipped silently in all-source mode
      return 0
      ;;
  esac
}

mkdir -p "$tmp_dir/attempts"
_sing_node_check_probe() {
  local name="${1%%::::*}"
  case "$name" in
    美国-A1) print -r -- 'OK|185ms|HTTP 204' ;;
    美国-A2) print -r -- 'OK|210ms|HTTP 204' ;;
    美国-B2\ 50%)
      if [[ ! -e "$tmp_dir/attempts/b2" ]]; then
        : > "$tmp_dir/attempts/b2"
        print -r -- 'FAIL|-|curl: (97) synthetic contention'
        return 1
      fi
      print -r -- 'OK|312ms|HTTP 204'
      ;;
    *)
      print -r -- 'FAIL|-|curl: (97) synthetic failure'
      return 1
      ;;
  esac
}

raw_out=$(_sing_node_check_run usa "" "$primary" 5 0 4) || fail "multi-source check should succeed when at least one node passes"
plain_out=$(perl -pe 's/\e\[[0-9;]*[A-Za-z]//g' <<< "$raw_out")

banner_count=$(grep -c "美国 (usa) 节点检测" <<< "$plain_out")
[[ "$banner_count" -eq 1 ]] || fail "expected single top banner, got $banner_count"
[[ "$plain_out" == *"ProviderA (pa) · 2 个节点"* ]] || fail "missing ProviderA block"
[[ "$plain_out" == *"ProviderB (pb) · 3 个节点 [当前]"* ]] || fail "missing ProviderB active block"
[[ "$plain_out" != *"ProviderC"* ]] || fail "source without region nodes should be skipped"
[[ "$plain_out" == *"0  ✓  185ms    美国-A1"* ]] || fail "missing A1 checkmark row"
[[ "$plain_out" == *"0  ✗  -        美国-B1"* ]] || fail "missing B1 cross row"
[[ "$plain_out" == *"→  1  ✓  312ms    美国-B2 50%"* ]] || fail "missing active recovered B2 row with percent in name"
[[ "$plain_out" == *"可用 3/5 (pa 2/2 · pb 1/3)"* ]] || fail "missing aggregated summary"
for noisy in "首轮" "串行复测" "备用" "PARTIAL" "HTTP 204" "curl:"; do
  [[ "$plain_out" != *"$noisy"* ]] || fail "output still contains noisy diagnostic '$noisy'"
done

# Single-source mode check
single_out=$(_sing_node_check_run usa pa "$primary" 5 0 4 | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g') || fail "single-source check failed"
[[ "$single_out" == *"可用 2/2"* ]] || fail "single-source summary mismatch"
[[ "$single_out" == *"sing-run usa --source pa --node <编号>"* ]] || fail "single-source switch hint mismatch"

# Cache summary check (both ms and legacy float seconds)
summary_ok=$(_sing_node_check_summary pa usa 0 "美国-A1" | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g')
[[ "$summary_ok" == ✓\ 185ms\ * ]] || fail "unexpected ok summary: $summary_ok"
summary_fail=$(_sing_node_check_summary pb usa 0 "美国-B1" | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g')
[[ "$summary_fail" == ✗\ * ]] || fail "unexpected fail summary: $summary_fail"

_sing_node_check_save_result pa usa 1 "美国-A2" "OK" "1.454375s" "HTTP 204"
summary_legacy=$(_sing_node_check_summary pa usa 1 "美国-A2" | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g')
[[ "$summary_legacy" == ✓\ 1454ms\ * ]] || fail "legacy seconds latency was not normalized: $summary_legacy"

# Google GeoIP region and CN ("送中") marking checks
_sing_node_check_probe() {
  local name="${1%%::::*}"
  case "$name" in
    美国-A1) print -r -- 'OK|185ms|HTTP 204|US' ;;
    美国-A2) print -r -- 'OK|420ms|HTTP 204|CN' ;;
    *) print -r -- 'FAIL|-|curl: (97) synthetic failure'; return 1 ;;
  esac
}
geo_out=$(_sing_node_check_run usa pa "" 5 0 4 | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g') || fail "geo check run failed"
[[ "$geo_out" == *"0  ✓  185ms    [US]       美国-A1"* ]] || fail "missing [US] tag in check-nodes output: $geo_out"
[[ "$geo_out" == *"1  ✓  420ms    [CN 送中]  美国-A2"* ]] || fail "missing [CN 送中] tag in check-nodes output: $geo_out"
[[ "$geo_out" == *"可用 2/2 · 送中 1"* ]] || fail "missing 送中 count in summary: $geo_out"

summary_us=$(_sing_node_check_summary pa usa 0 "美国-A1" | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g')
[[ "$summary_us" == ✓\ 185ms\ \[US\]\ * ]] || fail "unexpected US summary: $summary_us"
summary_cn=$(_sing_node_check_summary pa usa 1 "美国-A2" | perl -pe 's/\e\[[0-9;]*[A-Za-z]//g')
[[ "$summary_cn" == ✓\ 420ms\ \[CN\ 送中\]\ * ]] || fail "unexpected CN summary: $summary_cn"

echo "Concurrent SOCKS probes, grouped output, Google region/CN marks, and cache summary checks passed"
