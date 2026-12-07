#!/bin/zsh
set -uo pipefail

repo_dir="${0:A:h:h}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
source "$repo_dir/sing-run.sh"

fail() { echo "$1" >&2; exit 1; }

# Listening processes can be invisible to lsof (root-owned TUN on macOS).
# Check an actual TCP listener and then the same port after it closes.
python3 - "$tmp_dir/port" <<'PY' &
import socket, sys
from pathlib import Path
with socket.socket() as server:
    server.bind(("127.0.0.1", 0))
    server.listen()
    server.settimeout(10)
    Path(sys.argv[1]).write_text(str(server.getsockname()[1]))
    conn, _ = server.accept()
    conn.close()
PY
server_pid=$!
for i in {1..500}; do
  [[ -s "$tmp_dir/port" ]] && break
  sleep 0.02
done
[[ -s "$tmp_dir/port" ]] || fail "test listener did not start"
test_port="$(cat "$tmp_dir/port")"
lsof() { return 1; }
_sing_system_is_port_listening "$test_port" || fail "reachable listener was rejected when lsof could not see it"
wait "$server_pid" || fail "test listener failed"
if _sing_system_is_port_listening "$test_port"; then
  fail "closed TCP port was accepted"
fi

# Verify _sing_system_port_bind_state distinguishes LISTENING vs FREE.
python3 - "$tmp_dir/bind_port" <<'PY' &
import socket, sys
from pathlib import Path
with socket.socket() as server:
    server.bind(("127.0.0.1", 0))
    server.listen()
    server.settimeout(10)
    Path(sys.argv[1]).write_text(str(server.getsockname()[1]))
    conn, _ = server.accept()
    conn.close()
PY
bind_pid=$!
for i in {1..500}; do
  [[ -s "$tmp_dir/bind_port" ]] && break
  sleep 0.02
done
bind_port="$(cat "$tmp_dir/bind_port")"
[[ "$(_sing_system_port_bind_state "$bind_port")" == "LISTENING" ]] || fail "active listener was not reported as LISTENING"
wait "$bind_pid" || fail "bind_port listener failed"
[[ "$(_sing_system_port_bind_state "$bind_port")" == "FREE" ]] || fail "released port was not reported as FREE"

# Verify dual-port wait drains HTTP TIME_WAIT even when SOCKS is already FREE.
if ! (
  sleep() { :; }
  echo 0 > "$tmp_dir/tw_polls"
  _sing_system_port_bind_state() {
    if [[ "$1" == "7810" ]]; then
      echo "FREE"
      return 0
    fi
    local n=$(( $(cat "$tmp_dir/tw_polls") + 1 ))
    echo "$n" > "$tmp_dir/tw_polls"
    if (( n < 3 )); then
      echo "TIME_WAIT"
      return 2
    fi
    echo "FREE"
    return 0
  }
  SING_RUN_PORT_TIME_WAIT_SECS=5 SING_RUN_PORT_LISTEN_WAIT_SECS=1 \
    _sing_system_wait_ports_bindable 7810 7811 >/dev/null &&
    [[ "$(cat "$tmp_dir/tw_polls")" -eq 3 ]]
); then
  fail "dual-port wait did not drain HTTP TIME_WAIT across polls"
fi

if (
  sleep() { :; }
  _sing_system_port_bind_state() { echo "LISTENING"; return 1; }
  SING_RUN_PORT_TIME_WAIT_SECS=10 SING_RUN_PORT_LISTEN_WAIT_SECS=2 \
    _sing_system_wait_ports_bindable 7810 7811 >/dev/null
); then
  fail "persistent LISTENING port must time out"
fi

# Exercise the actual child environment without launching the real app.
cat > "$tmp_dir/mock app" <<'SH'
#!/bin/sh
printf '%s\n' \
  "HTTP_PROXY=${HTTP_PROXY-unset}" "HTTPS_PROXY=${HTTPS_PROXY-unset}" \
  "ALL_PROXY=${ALL_PROXY-unset}" "NO_PROXY=${NO_PROXY-unset}" \
  "http_proxy=${http_proxy-unset}" "https_proxy=${https_proxy-unset}" \
  "all_proxy=${all_proxy-unset}" "no_proxy=${no_proxy-unset}" \
  "ELECTRON_RUN_AS_NODE=${ELECTRON_RUN_AS_NODE-unset}" \
  "ARG_COUNT=$#" "ARG1=${1-}" > "$TEST_CAPTURE"
SH
chmod +x "$tmp_dir/mock app"
export TEST_CAPTURE="$tmp_dir/launch.json"
export HTTP_PROXY="http://old.example:1" HTTPS_PROXY="http://old.example:2"
export ALL_PROXY="socks5://old.example:3" NO_PROXY="chatgpt.com"
export http_proxy="http://old.example:4" https_proxy="http://old.example:5"
export all_proxy="socks5://old.example:6" no_proxy="*"
export ELECTRON_RUN_AS_NODE=1
_sing_run_proxy_app_launch "$tmp_dir/mock app" "http://127.0.0.1:7811"
for i in {1..500}; do
  [[ -s "$TEST_CAPTURE" ]] && break
  sleep 0.02
done
python3 - "$TEST_CAPTURE" <<'PY' || exit 1
import sys
d = dict(line.rstrip("\n").split("=", 1) for line in open(sys.argv[1]))
for key in ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"]:
    assert d[key] == "http://127.0.0.1:7811", (key, d)
for key in ["ALL_PROXY", "all_proxy"]:
    assert d[key] == "unset", (key, d)
for key in ["NO_PROXY", "no_proxy"]:
    assert d[key] == "localhost,127.0.0.1,::1", (key, d)
assert d["ARG_COUNT"] == "1" and d["ARG1"] == "--proxy-server=http://127.0.0.1:7811", d
assert d["ELECTRON_RUN_AS_NODE"] == "unset", d
PY
[[ "$NO_PROXY" == "chatgpt.com" && "$no_proxy" == "*" ]] || fail "parent environment changed"

[[ "$(_sing_run_proxy_app_binary antigravity)" == "/Applications/Antigravity.app/Contents/MacOS/Antigravity" ]] ||
  fail "Antigravity must use its own executable"

# A running app must be left alone, and neither path may change TUN.
_sing_run_proxy_app_binary() { print -r -- "$tmp_dir/mock app"; }
_sing_instance_is_running() { return 0; }
_sing_instance_get_config() {
  case "$1" in
    jp) echo '_ 172.19.4.1/30 7810 7811 /unused' ;;
    tw) echo '_ 172.19.12.1/30 7830 7831 /unused' ;;
  esac
}
_sing_system_is_port_listening() { return 0; }
pgrep() { echo 4242; }
osascript() { touch "$tmp_dir/forbidden"; }
_sing_instance_start() { touch "$tmp_dir/forbidden"; }
_sing_instance_stop() { touch "$tmp_dir/forbidden"; }
_sing_instance_restart() { touch "$tmp_dir/forbidden"; }
_sing_run_proxy_app_launch() { touch "$tmp_dir/forbidden"; }
if sing-run t3 jp > "$tmp_dir/t3-running.out"; then
  fail "running T3 must require a manual quit"
fi
[[ "$(cat "$tmp_dir/t3-running.out")" == *"T3 Code 正在运行"* ]] || fail "T3 manual quit guidance missing"
if sing-run antigravity jp > "$tmp_dir/antigravity-running.out"; then
  fail "running Antigravity must require a manual quit"
fi
[[ "$(cat "$tmp_dir/antigravity-running.out")" == *"Antigravity 正在运行"* ]] ||
  fail "Antigravity manual quit guidance missing"
if sing-run chatgpt jp > "$tmp_dir/running.out"; then
  fail "running ChatGPT must require a manual quit"
fi
[[ "$(cat "$tmp_dir/running.out")" == *"请先手动退出"* ]] || fail "manual quit guidance missing"
[[ ! -e "$tmp_dir/forbidden" ]] || fail "app or TUN was changed"

# The command resolves jp by default and dispatches without changing instances.
pgrep() { return 1; }
_sing_run_proxy_app_launch() { printf '%s\n' "$2" > "$tmp_dir/selected-proxy"; }
sing-run chatgpt >/dev/null || fail "chatgpt dispatch failed"
[[ "$(cat "$tmp_dir/selected-proxy")" == "http://127.0.0.1:7811" ]] || fail "wrong default proxy"
sing-run t3 >/dev/null || fail "T3 dispatch failed"
[[ "$(cat "$tmp_dir/selected-proxy")" == "http://127.0.0.1:7811" ]] || fail "wrong T3 default proxy"
sing-run antigravity >/dev/null || fail "Antigravity dispatch failed"
[[ "$(cat "$tmp_dir/selected-proxy")" == "http://127.0.0.1:7811" ]] || fail "wrong Antigravity default proxy"
sing-run antigravity tw >/dev/null || fail "Antigravity explicit region dispatch failed"
[[ "$(cat "$tmp_dir/selected-proxy")" == "http://127.0.0.1:7831" ]] || fail "wrong Antigravity explicit proxy"
sing-run codex >/dev/null || fail "codex dispatch failed"
[[ "$(cat "$tmp_dir/selected-proxy")" == "http://127.0.0.1:7831" ]] || fail "Codex default region changed"
[[ ! -e "$tmp_dir/forbidden" ]] || fail "dispatch changed TUN"

# Same-proxy background process should activate window instead of failing,
# different-proxy should fail with current proxy hint, and --restart/-r should relaunch.
_sing_system_is_port_listening() { return 0; }
pgrep() { echo 4242; }
_sing_run_proxy_app_cmdline() { print -r -- "\"$tmp_dir/mock app\" --proxy-server=http://127.0.0.1:7811"; }
_sing_run_proxy_app_activate() { print -r -- "$1" > "$tmp_dir/activated-app"; }
_sing_run_proxy_app_launch() { touch "$tmp_dir/unexpected-launch"; }
sing-run antigravity jp > "$tmp_dir/same-proxy.out" || fail "same-proxy background app should activate window"
[[ "$(cat "$tmp_dir/activated-app")" == "$tmp_dir/mock app" ]] || fail "window activation was not triggered"
[[ "$(cat "$tmp_dir/same-proxy.out")" == *"已唤出窗口"* ]] || fail "activation message missing"
[[ ! -e "$tmp_dir/unexpected-launch" ]] || fail "same-proxy activation must not relaunch"

if sing-run antigravity tw > "$tmp_dir/diff-proxy.out"; then
  fail "different-proxy background app without --restart must fail"
fi
[[ "$(cat "$tmp_dir/diff-proxy.out")" == *"当前代理: http://127.0.0.1:7811"* ]] || fail "current proxy missing in error"
[[ "$(cat "$tmp_dir/diff-proxy.out")" == *"--restart"* ]] || fail "--restart hint missing"

echo 1 > "$tmp_dir/alive"
_sing_run_proxy_app_quit() { print -r -- "$2" > "$tmp_dir/quit-pid"; rm -f "$tmp_dir/alive"; }
_sing_run_proxy_app_is_pid_alive() { [[ -e "$tmp_dir/alive" ]]; }
_sing_run_proxy_app_launch() { printf '%s\n' "$2" > "$tmp_dir/restarted-proxy"; }
sing-run antigravity tw --restart >/dev/null || fail "--restart failed"
[[ "$(cat "$tmp_dir/quit-pid")" == "4242" ]] || fail "old PID was not quit on --restart"
[[ "$(cat "$tmp_dir/restarted-proxy")" == "http://127.0.0.1:7831" ]] || fail "restarted proxy mismatch"

echo 1 > "$tmp_dir/alive"
sing-run antigravity -r jp >/dev/null || fail "-r before region failed"
[[ "$(cat "$tmp_dir/restarted-proxy")" == "http://127.0.0.1:7811" ]] || fail "-r proxy mismatch"

_sing_system_is_port_listening() { return 1; }
pgrep() { return 1; }
if sing-run chatgpt jp > "$tmp_dir/closed.out"; then
  fail "unreachable HTTP proxy must prevent launch"
fi
[[ "$(cat "$tmp_dir/closed.out")" == *"无法连接"* ]] || fail "connection failure guidance missing"
echo "App proxy launch checks passed"
