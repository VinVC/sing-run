#!/bin/zsh
set -uo pipefail

repo_dir="${0:A:h:h}"
tmp_dir=$(mktemp -d) || exit 1
server_pid=""
trap 'if [[ -n "$server_pid" ]]; then kill "$server_pid"; wait "$server_pid" 2>/dev/null; fi; rm -rf "$tmp_dir"' EXIT
SING_RUN_DIR="$tmp_dir"
source "$repo_dir/sing-run-template.sh"
source "$repo_dir/sing-run-node-check.sh"
SING_RUN_TEMPLATES_DIR="$repo_dir/templates"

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
[[ -s "$tmp_dir/port" ]] || exit 1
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
  wait "$probes[$index]" || exit 1
  [[ "$(< "$tmp_dir/$index")" == OK\|*\|HTTP\ 204 ]] || exit 1
done

_sing_node_check_probe() {
  print -r -- "$2" >> "$tmp_dir/calls"
  if [[ "$1" == recovers || ( "$1" == partial && "$2" == https://backup.example.test ) ]]; then
    print -r -- 'OK|0.2s|HTTP 204'
  else
    print -r -- 'FAIL|-|curl: (35) synthetic disconnect'
    return 1
  fi
}
failure='FAIL|-|curl: (35) synthetic disconnect'
primary=https://primary.example.test
backup=https://backup.example.test
[[ "$(_sing_node_check_retest "$failure" recovers "$primary" 5 "$backup")" == OK\|*串行复测通过* ]] || exit 1
[[ "$(_sing_node_check_retest "$failure" partial "$primary" 5 "$backup")" == PARTIAL\|*仅备用地址通过* ]] || exit 1
[[ "$(_sing_node_check_retest "$failure" fails "$primary" 5 "$backup")" == "$failure"*"备用地址也未通过"* ]] || exit 1
[[ "$(_sing_node_check_retest "$failure" fails "$primary" 5 "")" == "$failure" ]] || exit 1
[[ "$(_sing_node_check_retest 'FAIL|-|SOCKS 端口未就绪' fails "$primary" 5 "$backup")" == 'FAIL|-|SOCKS 端口未就绪' ]] || exit 1
[[ "$(< "$tmp_dir/calls")" == "$(printf '%s\n' "$primary" "$primary" "$backup" "$primary" "$backup" "$primary")" ]] || exit 1
echo "Concurrent SOCKS probes and serial retests passed"
