#!/usr/bin/env bash
# REQUIRES: tmux
# COVERS: bin/tmux-helper.py
# Tests for bin/tmux-helper.py: status-bar segments (network lookups replaced by
# stubs on PATH, caches in a temporary TMPDIR) and session save/restore round
# trips against a real, isolated tmux server.
set -euo pipefail

DOTDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="${DOTDIR}/bin/tmux-helper.py"
PY="$(command -v python3)"

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

# helper <args...>  — run the helper script
helper() { "$PY" "$HELPER" "$@"; }

# py_eval <expr>  — evaluate a Python expression with the helper imported as `h`
py_eval() {
  "$PY" -c "
import importlib.util
spec = importlib.util.spec_from_file_location('h', '$HELPER')
h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
print($1)"
}

# ── color_for thresholds ───────────────────────────────────────────────────────
log_trace "--- color_for ---"
for pair in 0:green 49:green 50:yellow 79:yellow 80:red 100:red; do
  pct="${pair%%:*}" expected="${pair#*:}"
  assert_eq "color_for $pct" "$expected" "$(py_eval "h.color_for($pct)")"
done

# ── is_ipv4 ────────────────────────────────────────────────────────────────────
log_trace "--- is_ipv4 ---"
for pair in 1.2.3.4:True 255.255.255.255:True 256.1.1.1:False 1.2.3:False "x.y.z.w:False" ";; timed out:False" "<html>:False"; do
  ip="${pair%:*}" expected="${pair##*:}"
  assert_eq "is_ipv4 '$ip'" "$expected" "$(py_eval "h.is_ipv4('$ip')")"
done

# ── status-cpu output ──────────────────────────────────────────────────────────
log_trace "--- status-cpu ---"
if [[ "$(uname -s)" == "Linux" || "$(uname -s)" == "Darwin" ]]; then
  for mode in cpu ram; do
    TMPDIR="$tmpdir" run_capture helper status-cpu "$mode"
    assert_eq "$mode: exit code" "0" "$rc"
    if [[ "$out" =~ ^#\[fg=(green|yellow|red)\][A-Z]+:([0-9]+)%#\[default\]$ ]] \
      && (( BASH_REMATCH[2] >= 0 && BASH_REMATCH[2] <= 100 )); then
      ok "$mode: integer percentage in 0-100 ($out)"
    else
      fail "$mode: unexpected output '$out'"
    fi
  done
  TMPDIR="$tmpdir" run_capture helper status-cpu all
  assert_eq "all: exit code" "0" "$rc"
  if [[ "$out" =~ CPU:([0-9]+)%.*RAM:([0-9]+)% ]] \
    && (( BASH_REMATCH[1] <= 100 && BASH_REMATCH[2] <= 100 )); then
    ok "all: CPU and RAM percentages ($out)"
  else
    fail "all: unexpected output '$out'"
  fi
fi

# ── Usage errors ───────────────────────────────────────────────────────────────
log_trace "--- usage ---"
for args in "bogus" "status-ip bogus" "status-cpu bogus" "status-docker extra" ""; do
  rc=0
  # shellcheck disable=SC2086  # $args is deliberately word-split into helper arguments
  err="$(helper $args 2>&1 >/dev/null)" || rc=$?
  assert_eq "'${args}': exit code" "1" "$rc"
  assert_eq "'${args}': Usage on stderr" "Usage:" "${err:0:6}"
done

# ── status-docker ──────────────────────────────────────────────────────────────
log_trace "--- status-docker ---"
nodocker="${tmpdir}/nodocker"; mkdir -p "$nodocker"
run_capture env PATH="$nodocker" "$PY" "$HELPER" status-docker
assert_eq "no docker binary: exit code" "0" "$rc"
assert_eq "no docker binary: prints 0" "0" "$out"

dstubs="${tmpdir}/dstubs"; mkdir -p "$dstubs"
write_stub "${dstubs}/docker" 'exit 1'
run_capture env PATH="${dstubs}:${PATH}" "$PY" "$HELPER" status-docker
assert_eq "daemon stopped: prints 0" "0" "$out"
write_stub "${dstubs}/docker" 'printf "abc123\ndef456\n"'
run_capture env PATH="${dstubs}:${PATH}" "$PY" "$HELPER" status-docker
assert_eq "two running containers" "2" "$out"

# ── status-ip external: caching ────────────────────────────────────────────────
stubs="${tmpdir}/stubs"
mkdir -p "$stubs"
curl_log="${tmpdir}/curl.log"
# curl stub: records each call; prints $STUB_CURL_OUT (Cloudflare trace body, may be empty).
# dig stub: prints $STUB_DIG_OUT (may be empty).
write_stub "${stubs}/curl" "echo \"\$*\" >> '$curl_log'; printf '%s' \"\${STUB_CURL_OUT:-}\""
write_stub "${stubs}/dig" "printf '%s' \"\${STUB_DIG_OUT:-}\""

ext_ip() {  # ext_ip <cache-dir>  — run status-ip external with stubs first on PATH
  PATH="${stubs}:${PATH}" TMPDIR="$1" "$PY" "$HELPER" status-ip external
}

log_trace "--- status-ip external: fresh cache ---"
fresh="${tmpdir}/fresh"; mkdir -p "$fresh"
echo "203.0.113.7" > "${fresh}/tmux_external_ip"
: > "$curl_log"
assert_eq "fresh cache value returned" "203.0.113.7" "$(STUB_DIG_OUT=198.51.100.1 ext_ip "$fresh")"
assert_eq "fresh cache: curl not invoked" "0" "$(wc -l < "$curl_log" | tr -d ' ')"

log_trace "--- status-ip external: stale cache ---"
stale="${tmpdir}/stale"; mkdir -p "$stale"
echo "203.0.113.7" > "${stale}/tmux_external_ip"
touch -t 200001010000 "${stale}/tmux_external_ip"
: > "$curl_log"
assert_eq "stale cache: fetched value returned" "198.51.100.1" "$(STUB_DIG_OUT=198.51.100.1 ext_ip "$stale")"
assert_eq "stale cache: cache rewritten" "198.51.100.1" "$(cat "${stale}/tmux_external_ip")"

log_trace "--- status-ip external: stale cache, all lookups fail ---"
stale2="${tmpdir}/stale2"; mkdir -p "$stale2"
echo "203.0.113.7" > "${stale2}/tmux_external_ip"
touch -t 200001010000 "${stale2}/tmux_external_ip"
assert_eq "stale cache returned when lookups fail" "203.0.113.7" "$(ext_ip "$stale2")"

log_trace "--- status-ip external: primary ok skips fallback ---"
prim="${tmpdir}/prim"; mkdir -p "$prim"
: > "$curl_log"
assert_eq "primary: dig value" "198.51.100.1" "$(STUB_DIG_OUT=198.51.100.1 STUB_CURL_OUT=ip=192.0.2.9 ext_ip "$prim")"
assert_eq "primary: curl not invoked" "0" "$(wc -l < "$curl_log" | tr -d ' ')"

log_trace "--- status-ip external: fallback ---"
for case in "empty dig:" "invalid dig:999.1.1.1" "non-ip dig:;; timed out"; do
  fb="${tmpdir}/fb-${case%%:*}"; fb="${fb// /_}"; mkdir -p "$fb"
  : > "$curl_log"
  assert_eq "fallback (${case%%:*}): cloudflare ip" "192.0.2.9" \
    "$(STUB_DIG_OUT="${case#*:}" STUB_CURL_OUT=$'fl=1\nip=192.0.2.9\nts=1' ext_ip "$fb")"
  check "fallback (${case%%:*}): curl invoked" test -s "$curl_log"
done

log_trace "--- status-ip external: fallback invalid ---"
inv="${tmpdir}/inv"; mkdir -p "$inv"
STUB_DIG_OUT='' STUB_CURL_OUT='ip=<html>' run_capture ext_ip "$inv"
assert_eq "invalid fallback: no output" "" "$out"
assert_file_absent "${inv}/tmux_external_ip"

log_trace "--- status-ip external: all services empty ---"
empty="${tmpdir}/empty"; mkdir -p "$empty"
STUB_CURL_OUT='' run_capture ext_ip "$empty"
assert_eq "all empty: exit code" "0" "$rc"
assert_eq "all empty: no output" "" "$out"
assert_file_absent "${empty}/tmux_external_ip"

# ── Session save / restore ─────────────────────────────────────────────────────
sess_tmp="$(mktemp -d)"
sess_tmp="$(cd "$sess_tmp" && pwd -P)"
real_tmux="$(command -v tmux)"
unset TMUX TMUX_PANE
export TMUX_TMPDIR="${sess_tmp}/tmux"
export TMUX_SESSION_SAVE_DIR="${sess_tmp}/save"
mkdir -p "$TMUX_TMPDIR" "${sess_tmp}/bin"
trap '"$real_tmux" kill-server 2>/dev/null || true; rm -rf "$sess_tmp" "$tmpdir"' EXIT

msg_log="${sess_tmp}/messages.log"
cat > "${sess_tmp}/bin/tmux" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "display-message" ]]; then
  printf '%s\n' "\${*:2}" >> "$msg_log"
  exit 0
fi
exec "$real_tmux" -f "${sess_tmp}/tmux.conf" "\$@"
EOF
chmod +x "${sess_tmp}/bin/tmux"
# Plain sh in every pane: independent of the developer's shell rc files.
echo 'set -g default-command "exec /bin/sh"' > "${sess_tmp}/tmux.conf"
export PATH="${sess_tmp}/bin:${PATH}"

d1="${sess_tmp}/dir one"; d2="${sess_tmp}/dir-two"; d3="${sess_tmp}/dir3"
mkdir -p "$d1" "$d2" "$d3"

window_names() { tmux list-windows -t "=$1" -F '#{window_name}' | tr '\n' ' ' | sed 's/ $//'; }
pane_paths()   { tmux list-panes -t "$1" -F '#{pane_current_path}' | sort | tr '\n' '|'; }

# kill_server  — kill the test server and wait until it is really gone, so the
# next command does not connect to a server that is still shutting down.
kill_server() {
  local i
  tmux kill-server 2>/dev/null || true
  for ((i = 0; i < 50; i++)); do
    case "$(tmux has-session 2>&1)" in
      *"no server running"* | *"error connecting"*) return 0 ;;
    esac
    sleep 0.1
  done
}

# wait_for_shell <target>  — wait until the pane's foreground command is a shell.
# Waits until the pane reports a shell on 5 consecutive polls: on macOS, tmux
# can transiently report another process name (e.g. kernel_task) for a pane
# under load, and a single good poll is then followed by a bad one inside the
# restore script's own check.
wait_for_shell() {
  local i cmd ok=0
  for ((i = 0; i < 100; i++)); do
    cmd="$(tmux list-panes -t "$1" -F '#{pane_current_command}' | head -n1)"
    case "$cmd" in
      bash | zsh | sh | fish) ok=$((ok + 1)); ((ok >= 5)) && return 0 ;;
      *) ok=0 ;;
    esac
    sleep 0.1
  done
  return 1
}

# ── Save ───────────────────────────────────────────────────────────────────────
log_trace "--- save ---"
tmux new-session -d -s s1 -n w1 -c "$d1"
tmux split-window -t s1:w1 -c "$d2"
tmux new-window -t s1: -n w2 -c "$d3"
wait_for_shell s1:w1 || true

helper session-save >/dev/null
assert_eq "windows.tsv has 2 lines" "2" "$(wc -l < "${TMUX_SESSION_SAVE_DIR}/windows.tsv" | tr -d ' ')"
assert_eq "panes.tsv has 3 lines" "3" "$(wc -l < "${TMUX_SESSION_SAVE_DIR}/panes.tsv" | tr -d ' ')"
assert_file_content "${TMUX_SESSION_SAVE_DIR}/panes.tsv" "$d1"
assert_file_content "${TMUX_SESSION_SAVE_DIR}/panes.tsv" "$d2"

# ── Restore into a fresh server ────────────────────────────────────────────────
log_trace "--- restore ---"
kill_server
tmux new-session -d -s keepalive      # server without s1
: > "$msg_log"
helper session-restore

check "s1 restored" tmux has-session -t =s1
assert_eq "s1 window names" "w1 w2" "$(window_names s1)"
assert_eq "w1 has 2 panes" "2" "$(tmux_pane_count s1:w1)"
assert_eq "w2 has 1 pane" "1" "$(tmux_pane_count s1:w2)"
assert_eq "w1 pane cwds" "$(printf '%s|%s|' "$d1" "$d2" | tr '|' '\n' | sort | tr '\n' '|')" "$(pane_paths s1:w1)"
assert_eq "w2 pane cwd" "${d3}|" "$(pane_paths s1:w2)"

# ── Existing non-default session is skipped ───────────────────────────────────
log_trace "--- restore: skip existing session ---"
tmux kill-session -t =s1
tmux new-session -d -s s1 -n keep1 -c "$d3"
tmux new-window -t s1: -n keep2 -c "$d3"
: > "$msg_log"
helper session-restore
assert_eq "existing s1 left unchanged" "keep1 keep2" "$(window_names s1)"
assert_file_content "$msg_log" "skipped existing: s1"

# ── Lone default session is adopted ────────────────────────────────────────────
log_trace "--- restore: adopt lone default session ---"
tmux kill-session -t =s1
tmux new-session -d -s s1 -c "$d3"
if wait_for_shell s1; then
  helper session-restore
  assert_eq "adopted s1 window names" "w1 w2" "$(window_names s1)"
  assert_eq "adopted w1 has 2 panes" "2" "$(tmux_pane_count s1:w1)"
else
  fail "lone default pane never reached an idle shell"
fi

# ── Missing snapshot ───────────────────────────────────────────────────────────
log_trace "--- restore: missing snapshot ---"
for missing in windows.tsv panes.tsv; do
  partial="${sess_tmp}/partial-${missing}"
  mkdir -p "$partial"
  cp "${TMUX_SESSION_SAVE_DIR}"/*.tsv "$partial/"
  rm "${partial}/${missing}"
  TMUX_SESSION_SAVE_DIR="$partial" run_capture helper session-restore
  assert_eq "restore without ${missing}: exit code" "1" "$rc"
done


# ── .tmux.conf ─────────────────────────────────────────────────────────────────
log_trace "--- .tmux.conf: no shell helpers, platform fragments ---"
conf="${DOTDIR}/tmux/.tmux.conf"
check_not ".tmux.conf calls no .sh script" grep -qE '\.sh' <(grep -v 'osc52' "$conf")
check_not ".tmux.conf has no inline docker/pipe pipeline" grep -qE 'docker ps|\| *wc' "$conf"
check_not ".tmux.conf has no osc52 lines (moved to tmux.unix.conf)" grep -qi 'osc52\|terminal-overrides' "$conf"
assert_file_content "${DOTDIR}/tmux/tmux.unix.conf" 'allow-passthrough on'
assert_file_content "${DOTDIR}/tmux/tmux.unix.conf" 'MouseDragEnd1Pane'
assert_file_exists "${DOTDIR}/tmux/tmux.windows.conf"

conf_home="${sess_tmp}/confhome"; mkdir -p "$conf_home"
ln -s "$conf" "${conf_home}/.tmux.conf"
# conf_opt <TMUX_PLATFORM> <show-options args...>  — start a server on the real
# config (HOME redirected, DOTFILES = ${conf_dotfiles:-the repo}) and print the
# option; sets rc/out.
conf_opt() {
  local platform="$1"; shift
  local sock="${sess_tmp}/conf-sock"
  rc=0
  out="$(HOME="$conf_home" DOTFILES="${conf_dotfiles:-$DOTDIR}" TMUX_PLATFORM="$platform" "$real_tmux" -S "$sock" -f "${conf_home}/.tmux.conf" \
    start-server \; "$@" 2>&1)" || rc=$?
  "$real_tmux" -S "$sock" kill-server 2>/dev/null || true
}
for platform in "" unix bogus; do
  conf_opt "$platform" show-options -gv allow-passthrough
  assert_eq "platform '${platform:-unset}': config loads, unix fragment (allow-passthrough)" "on" "$out"
  conf_opt "$platform" list-keys -T copy-mode-vi
  assert_contains "platform '${platform:-unset}': y bound to osc52" '.tmux/osc52.sh' "$out"
done
conf_opt "" show-options -gv @th
assert_eq "unix: @th runs python3 on the repo helper" "python3 \"${DOTDIR}/bin/tmux-helper.py\"" "$out"
conf_opt windows show-options -gv @th
assert_eq "TMUX_PLATFORM=windows: @th runs python on the repo helper" "python \"${DOTDIR}/bin/tmux-helper.py\"" "$out"
# TMUX_PLATFORM is the only selector: without it (even with OS=Windows_NT set),
# the unix fragment is used. OS auto-detection was dropped because it was not
# portable across tmux/psmux %if evaluation.
rc=0
out="$(env -u TMUX_PLATFORM OS=Windows_NT HOME="$conf_home" DOTFILES="$DOTDIR" "$real_tmux" -S "${sess_tmp}/conf-sock" -f "${conf_home}/.tmux.conf" \
  start-server \; show-options -gv @th 2>&1)" || rc=$?
"$real_tmux" -S "${sess_tmp}/conf-sock" kill-server 2>/dev/null || true
assert_eq "OS=Windows_NT alone: still the unix fragment (python3)" "python3 \"${DOTDIR}/bin/tmux-helper.py\"" "$out"

# DOTFILES unset: the config falls back to $HOME/dotfiles
fb_home="${sess_tmp}/fbhome"; mkdir -p "$fb_home"
ln -s "$conf" "${fb_home}/.tmux.conf"
ln -s "$DOTDIR" "${fb_home}/dotfiles"
rc=0
out="$(env -u DOTFILES -u TMUX_PLATFORM HOME="$fb_home" "$real_tmux" -S "${sess_tmp}/conf-sock" -f "${fb_home}/.tmux.conf" \
  start-server \; show-options -gv @th 2>&1)" || rc=$?
"$real_tmux" -S "${sess_tmp}/conf-sock" kill-server 2>/dev/null || true
assert_eq "DOTFILES unset: falls back to \$HOME/dotfiles" "python3 \"${fb_home}/dotfiles/bin/tmux-helper.py\"" "$out"

# DOTFILES containing a space: both the fragment and the helper command survive
conf_dotfiles="${sess_tmp}/my dots"
ln -s "$DOTDIR" "$conf_dotfiles"
conf_opt "" show-options -gv @th
assert_eq "DOTFILES with a space: @th keeps the quoted path" "python3 \"${conf_dotfiles}/bin/tmux-helper.py\"" "$out"
th_cmd="$out"
rc=0
out="$(sh -c "$th_cmd status-docker" 2>&1)" || rc=$?
assert_eq "DOTFILES with a space: helper command runs" "0" "$rc"
conf_dotfiles=""

conf_opt windows show-options -gv allow-passthrough
assert_eq "windows: unix fragment not loaded" "off" "$out"
conf_opt windows list-keys -T copy-mode-vi
assert_not_contains "windows: no osc52 binding" 'osc52.sh' "$out"
assert_contains "windows: native copy binding" 'copy-selection-and-cancel' "$out"

# ── Windows VPN detection (ipconfig parsing) ───────────────────────────────────
log_trace "--- windows vpn ---"
win_vpn() { py_eval "h._windows_vpn_ip($1)"; }
assert_eq "windows vpn: PPP adapter (Azure VPN)" "vpn 192.168.200.2" \
  "$(win_vpn "'Ethernet adapter Ethernet:\n\n   IPv4 Address. . . : 10.0.0.5\n\nPPP adapter US-Azure-VPN:\n\n   IPv4 Address. . . . . . . . . . . : 192.168.200.2\n'")"
assert_eq "windows vpn: Unknown adapter (WireGuard)" "vpn 10.1.212.9" \
  "$(win_vpn "'Unknown adapter uv2:\n\n   IPv4 Address. . . . . . . . . . . : 10.1.212.9\n\nEthernet adapter vEthernet (Default Switch):\n\n   IPv4 Address. . . : 172.17.192.1\n'")"
assert_eq "windows vpn: none when only physical/Hyper-V adapters" "" \
  "$(win_vpn "'Ethernet adapter vEthernet (Default Switch):\n\n   IPv4 Address. . . : 172.17.192.1\n\nWireless LAN adapter Wi-Fi:\n\n   IPv4 Address. . . : 192.168.1.5\n'")"

# ── Windows foreground program (process tree walk) ─────────────────────────────
log_trace "--- windows foreground ---"
win_fg() { py_eval "h._windows_foreground_from_procs($1, $2)"; }
procs_lazygit="[
 {'ProcessId': 27112, 'ParentProcessId': 11884, 'Name': 'pwsh.exe', 'CommandLine': 'pwsh -NoLogo'},
 {'ProcessId': 700, 'ParentProcessId': 27112, 'Name': 'conhost.exe', 'CommandLine': 'conhost'},
 {'ProcessId': 652, 'ParentProcessId': 27112, 'Name': 'lazygit.exe', 'CommandLine': '\"C:\\\\ProgramData\\\\chocolatey\\\\bin\\\\lazygit.exe\" -p C:\\\\repo'},
 {'ProcessId': 653, 'ParentProcessId': 652, 'Name': 'git.exe', 'CommandLine': 'git status'}]"
assert_eq "windows fg: lazygit (not its git child), args kept" "lazygit -p C:\\repo" "$(win_fg "$procs_lazygit" 27112)"
assert_eq "windows fg: idle shell (conhost ignored)" "" \
  "$(win_fg "[{'ProcessId': 1, 'ParentProcessId': 0, 'Name': 'pwsh.exe', 'CommandLine': 'pwsh'}, {'ProcessId': 2, 'ParentProcessId': 1, 'Name': 'conhost.exe', 'CommandLine': 'conhost'}]" 1)"
assert_eq "windows fg: nested shell is descended" "yazi" \
  "$(win_fg "[{'ProcessId': 1, 'ParentProcessId': 0, 'Name': 'pwsh.exe', 'CommandLine': 'pwsh'}, {'ProcessId': 2, 'ParentProcessId': 1, 'Name': 'pwsh.exe', 'CommandLine': 'pwsh'}, {'ProcessId': 3, 'ParentProcessId': 2, 'Name': 'yazi.exe', 'CommandLine': 'yazi.exe'}]" 1)"

# ── macOS memory calculation (vm_stat parsing; pure function, runs anywhere) ──
log_trace "--- darwin ram ---"
vm_sample="Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages free: 1000.\nPages active: 4000.\nPages inactive: 3000.\nPages speculative: 1000.\nPages wired down: 1000."
# total = 160000 KiB... memsize = 10000 pages * 16384; available = 1000+3000+1000 -> used 50%
assert_eq "darwin ram: inactive+speculative count as available" "50" \
  "$(py_eval "h._darwin_ram_percentage('$vm_sample'.replace(chr(92)+'n', chr(10)), 10000*16384)")"

finish_test
