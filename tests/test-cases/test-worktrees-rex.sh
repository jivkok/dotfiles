#!/usr/bin/env bash
# REQUIRES: git rex
# COVERS: bin/worktrees-rex.sh rex/wt.lua bin/worktrees.sh bin/wt-templates/bare.conf bin/wt-templates/extended.conf bin/wt-agents.conf
# Integration tests for the Rex backend of bin/worktrees.sh (wt).
#
# Isolation: a throwaway Rex server of our own -- REX_RUNTIME_DIR (where the
# server's Unix socket lives, and where every `rex` client looks for it) and
# REX_HOME point into a temp dir, with its own --state-dir and config and
# --restore=false -- plus a temporary WORKTREES_DIR, temporary git repos and
# an isolated $HOME. The developer's real Rex server and sessions are never
# contacted. `claude` and `lazygit` are stubbed on PATH (the server, and so
# every block it starts, inherits it) and WT_TEMPLATE points at a test
# layout shaped like the default one, with the `claude` stub in the main pane.
#
# No Rex desktop client is connected: everything here runs headless, which is
# also how blocks behave while the real client is disconnected. Client-side
# behavior (which session a desktop window shows, reconnecting) is covered by
# the manual checklist in docs/worktrees.md.
set -uo pipefail

DOTDIR="$(cd "$(dirname "$0")/../.." && pwd)"
WT="$DOTDIR/bin/worktrees.sh"

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

# ── Isolation setup ──────────────────────────────────────────────────────────

ROOT_TMP="$(mktemp -d)"
export REX_RUNTIME_DIR="$ROOT_TMP/rex-run"
export REX_HOME="$ROOT_TMP/rex-home"
mkdir -p "$REX_RUNTIME_DIR" "$REX_HOME" "$ROOT_TMP/rex-state"
: >"$ROOT_TMP/rex-init.lua"

cleanup() {
  rex --autostart=false server stop >/dev/null 2>&1 || true
  tmux kill-server >/dev/null 2>&1 || true
  rm -rf "$ROOT_TMP"
}
trap cleanup EXIT

# Never let these tests see a real multiplexer. tmux gets its own throwaway
# server too: the cross-backend scenarios below use both, and wt now checks
# (and closes windows in) every available backend.
unset TMUX TMUX_PANE REX_BLOCK REX_SESSION REX_CLIENT REX_SERVER REX_CONFIG WT_LAYOUT_FILE WT_AGENT
export XDG_CONFIG_HOME="$ROOT_TMP/xdg"
export TMUX_TMPDIR="$ROOT_TMP/tmux"
mkdir -p "$TMUX_TMPDIR"
export WORKTREES_DIR="$ROOT_TMP/worktrees"
isolate_home "$ROOT_TMP/home"

STUB_BIN="$ROOT_TMP/stubbin"
mkdir -p "$STUB_BIN"
for tool in claude lazygit; do
  write_stub "$STUB_BIN/$tool" "echo \"STUB:$tool \$* PWD=\$PWD\""
done
export PATH="$STUB_BIN:$PATH"

TEST_LAYOUT="$ROOT_TMP/layout.conf"
cat >"$TEST_LAYOUT" <<'LAYOUT'
main claude  67 focus -- claude --name {branch}
side lazygit 1        -- lazygit
side shell   1        --
LAYOUT
export WT_TEMPLATE="$TEST_LAYOUT"
export WT_MULTIPLEXER=rex

# Block shells are zsh login shells on macOS: /etc/zprofile (path_helper) moves
# system dirs such as /opt/homebrew/bin ahead of the stubs, and the developer's
# own zsh config does the same, so a real `claude`/`lazygit` would win. ZDOTDIR
# points at a config of our own that puts the stubs back in front (and also
# silences zsh's first-run prompt).
mkdir -p "$ROOT_TMP/zdotdir"
# shellcheck disable=SC2016  # $PATH must expand in the block shell, not here
printf 'export PATH=%q:"$PATH"\n' "$STUB_BIN" >"$ROOT_TMP/zdotdir/.zshrc"
# --max-blocks keeps the server small and gives the partial-failure scenario
# below a way to make window creation fail on demand.
ZDOTDIR="$ROOT_TMP/zdotdir" rex server run --state-dir "$ROOT_TMP/rex-state" --config "$ROOT_TMP/rex-init.lua" \
  --restore=false --max-blocks 64 >"$ROOT_TMP/rex-server.log" 2>&1 &
for _ in $(seq 1 50); do
  rex --autostart=false server status >/dev/null 2>&1 && break
  sleep 0.1
done
if ! rex --autostart=false server status >/dev/null 2>&1; then
  fail "isolated Rex server did not start: $(cat "$ROOT_TMP/rex-server.log")"
  finish_test
fi
ok "isolated Rex server started"

# ── Test helpers ─────────────────────────────────────────────────────────────

# rex_q <op> [key=value...] -- queries the isolated server through a small Lua
# script; prints plain lines. Ops:
#   sessions                      every session label
#   windows  session=S            window labels in S
#   active   session=S            the active window's label
#   blocks   session=S window=W   block labels in layout order
#   ratios   session=S window=W   split direction:ratio in layout order
#   focused  session=S window=W   the window's focused block label
#   block_id session=S window=W label=L   the ID of block L
#   session_id session=S          the session's ID
#   window_id  session=S window=W the window's ID
RQ="$ROOT_TMP/q.lua"
cat >"$RQ" <<'LUA'
local a = rex.args
local function sid_of(label)
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    if s.label == label then return s.session_id end
  end
end
if a.op == "session_id" then
  print(sid_of(a.session) or "")
  return
end
if a.op == "sessions" then
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do print(s.label) end
  return
end
local sid = sid_of(a.session)
if not sid then return end
rex.call("session.attach", { session_id = sid })
local v = rex.call("session.view", { session_id = sid }) or {}
local win
for _, w in ipairs(v.windows or {}) do
  if a.op == "windows" then print(w.label) end
  if w.label == a.window then win = w end
  if a.op == "active" and w.window_id == v.active_window_id then print(w.label) end
end
if not win then return end
local labels = {}
for _, layer in ipairs(win.layers or {}) do
  for _, b in ipairs(layer.blocks or {}) do labels[b.block_id] = b.label end
end
local function walk(n)
  if n.split then
    if a.op == "ratios" then print(n.split.direction .. ":" .. string.format("%.2f", n.split.ratio or 0.5)) end
    walk(n.split.before); walk(n.split.after)
  elseif a.op == "blocks" then
    print(labels[n.block_id])
  end
end
if a.op == "blocks" or a.op == "ratios" then walk(win.layers[1].layout) end
if a.op == "focused" then print(labels[win.focused_block_id]) end
if a.op == "window_id" then print(win.window_id) end
if a.op == "block_id" then
  for id, l in pairs(labels) do if l == a.label then print(id) end end
end
LUA
rex_q() { rex --autostart=false "do" "$RQ" "$@" 2>/dev/null; }
lines() { tr '\n' ' ' | sed 's/ $//'; }

make_repo() {
  local dir="${1:-}"
  if [ -z "$dir" ]; then dir="$(mktemp -d "$ROOT_TMP/repo-XXXXXX")"; else mkdir -p "$dir"; fi
  git init -q -b master "$dir"
  git -C "$dir" config user.name "Test User"
  git -C "$dir" config user.email "test@example.com"
  echo init >"$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m "initial commit"
  printf '%s' "$dir"
}

wt_run() {
  local repo="$1"
  shift
  WT_OUT="$(cd "$repo" && "$WT" "$@" 2>&1)"
  WT_STATUS=$?
}

assert_status() {
  if [ "$3" = "$2" ]; then ok "$1 (exit $3)"; else fail "$1 (expected exit $2, got $3). Output: $WT_OUT"; fi
}

wt_path_for() { printf '%s/%s/%s' "$WORKTREES_DIR" "$(basename -- "$1")" "$2"; }

# rex_session_for <repo> -- the session wt uses for <repo> (it is printed in
# wt's "Creating Rex window ... in session '<name>'" line).
rex_session_for() {
  local root hash
  root="$(cd "$1" && pwd -P)"
  if command -v sha256sum >/dev/null 2>&1; then hash="$(printf '%s' "$root" | sha256sum)"; else hash="$(printf '%s' "$root" | shasum -a 256)"; fi
  printf '%s-%s' "$(basename -- "$root" | tr '.:' '__')" "${hash:0:8}"
}

window_count() { rex_q op=windows session="$1" | grep -cxF "$2"; }

capture_block() { rex --autostart=false capture --unwrap -b "$1" 2>/dev/null; }

wait_until() {
  local _n
  for _n in $(seq 1 50); do
    "$@" && return 0
    sleep 0.1
  done
  return 1
}
block_contains() { capture_block "$1" | grep -F "$2" >/dev/null; }

# ── new: layout ──────────────────────────────────────────────────────────────
log_trace "--- new: layout ---"

repo1="$(make_repo)"
s1="$(rex_session_for "$repo1")"
b1="feature/rex-one"
wt1="$(wt_path_for "$repo1" "$b1")"

wt_run "$repo1" new "$b1"
assert_status "new: succeeds" 0 "$WT_STATUS"
assert_contains "new: reports the repo's Rex session" "in session '$s1'" "$WT_OUT"
check "new: worktree created" test -d "$wt1"
assert_eq "new: one window labelled with the branch" "1" "$(window_count "$s1" "$b1")"
assert_eq "new: blocks claude | lazygit over shell" "claude lazygit shell" \
  "$(rex_q op=blocks session="$s1" window="$b1" | lines)"
assert_eq "new: 67/33 split, right column halved" "horizontal:0.67 vertical:0.50" \
  "$(rex_q op=ratios session="$s1" window="$b1" | lines)"
assert_eq "new: claude block focused" "claude" "$(rex_q op=focused session="$s1" window="$b1")"
assert_eq "new: task window is the active window" "$b1" "$(rex_q op=active session="$s1")"

claude_id="$(rex_q op=block_id session="$s1" window="$b1" label=claude)"
lazygit_id="$(rex_q op=block_id session="$s1" window="$b1" label=lazygit)"
shell_id="$(rex_q op=block_id session="$s1" window="$b1" label=shell)"
real_wt1="$(cd "$wt1" && pwd -P)"
check "new: claude started with --name <branch> in the worktree" \
  wait_until block_contains "$claude_id" "STUB:claude --name $b1 PWD=$real_wt1"
check "new: lazygit started in the worktree" \
  wait_until block_contains "$lazygit_id" "STUB:lazygit  PWD=$real_wt1"
rex --autostart=false send -b "$shell_id" $'echo SHELL-PWD=$(pwd -P)\n' >/dev/null 2>&1
check "new: shell starts in the worktree" wait_until block_contains "$shell_id" "SHELL-PWD=$real_wt1"

# ── new / open: no duplicates, activation ────────────────────────────────────
log_trace "--- new / open: idempotent ---"

wt_run "$repo1" new "$b1"
assert_status "new: re-run succeeds" 0 "$WT_STATUS"
assert_contains "new: re-run reports the existing window" "already exists in session" "$WT_OUT"
assert_eq "new: re-run keeps a single window" "1" "$(window_count "$s1" "$b1")"

b1b="feature/rex-two"
wt_run "$repo1" new "$b1b"
assert_status "new: second task in the same repo succeeds" 0 "$WT_STATUS"
assert_eq "new: second task shares the repo's session" "$s1" "$(rex_q op=sessions | grep -xF "$s1")"
assert_eq "new: second task gets its own window" "1" "$(window_count "$s1" "$b1b")"
assert_eq "new: second task is now the active window" "$b1b" "$(rex_q op=active session="$s1")"
lg2="$(rex_q op=block_id session="$s1" window="$b1b" label=lazygit)"
check "new: second task's blocks run in its own worktree" \
  wait_until block_contains "$lg2" "PWD=$(cd "$(wt_path_for "$repo1" "$b1b")" && pwd -P)"

wt_run "$repo1" open "$b1"
assert_status "open: existing window succeeds" 0 "$WT_STATUS"
assert_eq "open: activates the task's window" "$b1" "$(rex_q op=active session="$s1")"
assert_eq "open: does not create a window" "1" "$(window_count "$s1" "$b1")"

wt_run "$repo1" list
assert_contains "list: header names the Rex backend" "REX" "$WT_OUT"
assert_contains "list: task window running" "running" "$WT_OUT"

# ── Multiple repositories ────────────────────────────────────────────────────
log_trace "--- multiple repositories ---"

# Two repos with the same basename: distinct sessions, same window label.
repo_a="$(make_repo "$ROOT_TMP/a/app")"
repo_b="$(make_repo "$ROOT_TMP/b/app")"
sa="$(rex_session_for "$repo_a")"
sb="$(rex_session_for "$repo_b")"
check_not "same-basename repos: different session names" test "$sa" = "$sb"
WORKTREES_DIR="$ROOT_TMP/wt-a" wt_run "$repo_a" new feature/same
assert_status "repo a: new succeeds" 0 "$WT_STATUS"
WORKTREES_DIR="$ROOT_TMP/wt-b" wt_run "$repo_b" new feature/same
assert_status "repo b: new succeeds" 0 "$WT_STATUS"
assert_eq "repo a: its own window" "1" "$(window_count "$sa" feature/same)"
assert_eq "repo b: its own window" "1" "$(window_count "$sb" feature/same)"
WORKTREES_DIR="$ROOT_TMP/wt-b" wt_run "$repo_b" cleanup feature/same
assert_status "repo b: cleanup succeeds" 0 "$WT_STATUS"
assert_eq "repo b cleanup: closes repo b's window" "0" "$(window_count "$sb" feature/same)"
assert_eq "repo b cleanup: leaves repo a's window" "1" "$(window_count "$sa" feature/same)"

# ── Manually closed window ───────────────────────────────────────────────────
log_trace "--- manually closed window ---"

win_id="$(cd "$repo1" && printf '{"op":"find","session":"%s","window":"%s"}' "$s1" "$b1b" \
  | rex --autostart=false "do" "$DOTDIR/rex/wt.lua" --args - 2>/dev/null)"
rex --autostart=false window close -s "$s1" "$win_id" >/dev/null 2>&1
assert_eq "manual close: window gone" "0" "$(window_count "$s1" "$b1b")"
check "manual close: worktree untouched" test -d "$(wt_path_for "$repo1" "$b1b")"
check "manual close: branch untouched" git -C "$repo1" show-ref --verify --quiet "refs/heads/$b1b"
assert_eq "manual close: base record untouched" "master" "$(git -C "$repo1" config --get "wt.$b1b.base")"
wt_run "$repo1" list
assert_contains "manual close: list reports stopped" "stopped" "$WT_OUT"
wt_run "$repo1" open "$b1b"
assert_status "manual close: open fails" 1 "$WT_STATUS"
assert_contains "manual close: open says how to recreate" "No Rex window for task '$b1b'. Run 'new $b1b'" "$WT_OUT"
wt_run "$repo1" new "$b1b"
assert_status "manual close: new recreates the workspace" 0 "$WT_STATUS"
assert_eq "manual close: recreated window has all blocks" "claude lazygit shell" \
  "$(rex_q op=blocks session="$s1" window="$b1b" | lines)"

# ── Partial creation failure ─────────────────────────────────────────────────
log_trace "--- partial creation failure ---"

# A layout bigger than the server's --max-blocks: the window can't be built.
BIG_LAYOUT="$ROOT_TMP/layout-big.conf"
{
  printf 'main claude 50 -- claude --name {branch}\n'
  for i in $(seq 1 70); do printf 'side s%d 1 --\n' "$i"; done
} >"$BIG_LAYOUT"
repo_f="$(make_repo)"
sf="$(rex_session_for "$repo_f")"
WT_OUT="$(cd "$repo_f" && WT_TEMPLATE="$BIG_LAYOUT" "$WT" new feature/partial 2>&1)"; WT_STATUS=$?
assert_status "partial: new fails when the window can't be created" 1 "$WT_STATUS"
assert_contains "partial: error names the Rex window" "Could not create Rex window 'feature/partial'" "$WT_OUT"
assert_eq "partial: no half-built window left behind" "0" "$(window_count "$sf" feature/partial)"
check "partial: worktree kept (git and workspace are separate)" test -d "$(wt_path_for "$repo_f" feature/partial)"
wt_run "$repo_f" new feature/partial
assert_status "partial: re-run with a valid layout recovers" 0 "$WT_STATUS"
assert_eq "partial: workspace now complete" "claude lazygit shell" \
  "$(rex_q op=blocks session="$sf" window=feature/partial | lines)"

# ── open: switching the Rex app's view ───────────────────────────────────────
log_trace "--- open: switching the app's view ---"

# Stand-in for the Rex app: a `rex do` connection that declares the app's
# `session.select` action, answers each request (accepting, or refusing as an
# app with Remote Control off does) and logs it. It connects as a command-line
# client, not an app, so tests name it through REX_CLIENT (by its label); the
# automatic choice among real app clients is in the manual checklist.
FAKE_APP="$ROOT_TMP/fake-app.lua"
cat >"$FAKE_APP" <<'LUA'
rex.call("client.set_label", { label = rex.args.label })
rex.call("client.keymap", { actions = { { name = "session.select", kind = "client" } } })
rex.on("client_perform_requested", function(_, ev)
  local f = io.open(rex.args.out, "a")
  f:write(ev.action .. " " .. tostring(ev.args.session_id) .. " " .. tostring(ev.args.window_id) .. "\n")
  f:close()
  if tostring(rex.args.refuse) == "1" then
    rex.call("client.reply", { call_id = ev.call_id, error = { code = "refused", message = "Remote Control is off" } })
  else
    rex.call("client.reply", { call_id = ev.call_id, result = { ok = true } })
  end
end)
LUA
FAKE_PIDS=()
# start_fake_app <label> <log> [refuse=1] -- runs a stand-in app in the background.
start_fake_app() {
  local label="$1" log="$2"
  shift 2
  : >"$log"
  rex --autostart=false "do" "$FAKE_APP" label="$label" out="$log" "$@" --all --for 120s >/dev/null 2>&1 &
  FAKE_PIDS+=("$!")
  fake_up() { rex --autostart=false client ls --all --json 2>/dev/null | grep -F "\"label\": \"$label\"" >/dev/null; }
  wait_until fake_up
}

repo_s="$(make_repo)"
ss="$(rex_session_for "$repo_s")"
wt_run "$repo_s" new feature/show-a
wt_run "$repo_s" new feature/show-b
sid_s="$(rex_q op=session_id session="$ss")"
wid_a="$(rex_q op=window_id session="$ss" window=feature/show-a)"

wt_run "$repo_s" open feature/show-a
assert_status "switch: no Rex app connected: open still succeeds" 0 "$WT_STATUS"
assert_contains "switch: no Rex app connected: says so" "no Rex app connected to switch" "$WT_OUT"

accept_log="$ROOT_TMP/fake-accept.log"
start_fake_app wt-test-app "$accept_log"
WT_OUT="$(cd "$repo_s" && REX_CLIENT=wt-test-app "$WT" open feature/show-a 2>&1)"; WT_STATUS=$?
assert_status "switch: open with a Rex app succeeds" 0 "$WT_STATUS"
assert_contains "switch: open reports the app switched" "in the Rex app" "$WT_OUT"
assert_eq "switch: app asked to select the task's session and window (by ID)" \
  "session.select $sid_s $wid_a" "$(tail -1 "$accept_log")"

: >"$accept_log"
WT_OUT="$(cd "$repo_s" && REX_CLIENT=wt-test-app "$WT" new feature/show-c 2>&1)"; WT_STATUS=$?
assert_status "switch: new with a Rex app succeeds" 0 "$WT_STATUS"
assert_eq "switch: new also brings the new window up in the app" \
  "session.select $sid_s $(rex_q op=window_id session="$ss" window=feature/show-c)" "$(tail -1 "$accept_log")"

refuse_log="$ROOT_TMP/fake-refuse.log"
start_fake_app wt-test-app-off "$refuse_log" refuse=1
WT_OUT="$(cd "$repo_s" && REX_CLIENT=wt-test-app-off "$WT" open feature/show-b 2>&1)"; WT_STATUS=$?
assert_status "switch refused (Remote Control off): open still succeeds" 0 "$WT_STATUS"
assert_contains "switch refused: points at Remote Control" "needs Remote Control on in the Rex app" "$WT_OUT"
assert_contains "switch refused: names the session to open by hand" "open session '$ss'" "$WT_OUT"
assert_eq "switch refused: window still made active in its session" "feature/show-b" "$(rex_q op=active session="$ss")"

WT_OUT="$(cd "$repo_s" && REX_CLIENT=no-such-client "$WT" open feature/show-a 2>&1)"; WT_STATUS=$?
assert_status "switch: unknown REX_CLIENT: open still succeeds" 0 "$WT_STATUS"
assert_contains "switch: unknown REX_CLIENT: says so" "REX_CLIENT 'no-such-client' is not a connected Rex client" "$WT_OUT"
assert_not_contains "switch: unknown REX_CLIENT: doesn't break wt's other rex calls" "not found" "$WT_OUT"

for pid in "${FAKE_PIDS[@]}"; do kill "$pid" 2>/dev/null || true; done

# ── Custom layouts (WT_LAYOUT_FILE) ──────────────────────────────────────────
log_trace "--- custom layouts ---"

LAYOUT_PLUS="$ROOT_TMP/layout-plus.conf"
cat >"$LAYOUT_PLUS" <<'LAYOUT'
main claude 60 -- claude --name {branch}
side lazygit 2 -- lazygit
side logs 1 focus -- echo LOGS
side shell 1 --
LAYOUT
repo_l="$(make_repo)"
sl="$(rex_session_for "$repo_l")"
WT_OUT="$(cd "$repo_l" && WT_TEMPLATE="$LAYOUT_PLUS" "$WT" new feature/plus 2>&1)"; WT_STATUS=$?
assert_status "custom layout (3 side panes): new succeeds" 0 "$WT_STATUS"
assert_eq "custom layout (3 side panes): 4 blocks in file order" "claude lazygit logs shell" \
  "$(rex_q op=blocks session="$sl" window=feature/plus | lines)"
assert_eq "custom layout: main width and side weights (2/4, then 1/2)" \
  "horizontal:0.60 vertical:0.50 vertical:0.50" "$(rex_q op=ratios session="$sl" window=feature/plus | lines)"
assert_eq "custom layout: 'focus' marker focuses that block" "logs" \
  "$(rex_q op=focused session="$sl" window=feature/plus)"

LAYOUT_SOLO="$ROOT_TMP/layout-solo.conf"
printf 'main claude 67 -- claude --name {branch}\n' >"$LAYOUT_SOLO"
WT_OUT="$(cd "$repo_l" && WT_TEMPLATE="$LAYOUT_SOLO" "$WT" new feature/solo 2>&1)"; WT_STATUS=$?
assert_status "custom layout (no side panes): new succeeds" 0 "$WT_STATUS"
assert_eq "custom layout (no side panes): 1 block" "claude" \
  "$(rex_q op=blocks session="$sl" window=feature/solo | lines)"

# ── Headless operation (no client attached) ──────────────────────────────────
log_trace "--- headless ---"

# Nothing is attached to this server; processes keep running and their output
# is there to see once a client (here: capture) looks again.
rex --autostart=false send -b "$shell_id" $'for i in 1 2 3; do echo TICK$i; sleep 0.3; done\n' >/dev/null 2>&1
check "headless: block keeps running with no client attached" wait_until block_contains "$shell_id" "TICK3"

# ── done / cleanup ───────────────────────────────────────────────────────────
log_trace "--- done / cleanup ---"

git -C "$wt1" commit -q --allow-empty -m "task work"
wt_run "$repo1" "done" "$b1"
assert_status "done: succeeds" 0 "$WT_STATUS"
assert_eq "done: closes the task's window" "0" "$(window_count "$s1" "$b1")"
check "done: worktree kept" test -d "$wt1"
wt_run "$repo1" cleanup "$b1"
assert_status "cleanup after done: succeeds" 0 "$WT_STATUS"
check_not "cleanup: worktree removed" test -e "$wt1"

# Cleanup refuses a dirty task -- and leaves its window alone.
b_dirty="feature/rex-dirty"
wt_run "$repo1" new "$b_dirty"
echo dirty >>"$(wt_path_for "$repo1" "$b_dirty")/README.md"
wt_run "$repo1" cleanup "$b_dirty"
assert_status "cleanup: dirty task refused" 1 "$WT_STATUS"
assert_eq "cleanup refused: window kept" "1" "$(window_count "$s1" "$b_dirty")"

# Cleanup run from a block of the task's own window: the close waits for the
# script to finish, then the window goes.
self_shell="$(rex_q op=block_id session="$s1" window="$b_dirty" label=shell)"
selflog="$ROOT_TMP/self-cleanup.log"
rex --autostart=false send -b "$self_shell" \
  "cd '$repo1' && WT_MULTIPLEXER=auto '$WT' cleanup '$b_dirty' --force >'$selflog' 2>&1"$'\n' >/dev/null 2>&1
window_gone() { [ "$(window_count "$s1" "$b_dirty")" = "0" ]; }
check "self-cleanup: window closed after the script finished" wait_until window_gone
check "self-cleanup: auto-detected Rex inside the block" grep -qF "Closing Rex window '$b_dirty'" "$selflog"
check "self-cleanup: script ran to completion" grep -qF "Cleaned up task '$b_dirty'" "$selflog"
check_not "self-cleanup: worktree removed" test -e "$(wt_path_for "$repo1" "$b_dirty")"

# ── wt here (Rex) ────────────────────────────────────────────────────────────
log_trace "--- wt here (Rex) ---"

repo_h="$(make_repo)"
sh_="$(rex_session_for "$repo_h")"
wt_run "$repo_h" here
assert_status "here (Rex): succeeds" 0 "$WT_STATUS"
assert_eq "here (Rex): window named after the branch, in the repo's Rex session" "master" "$(rex_q op=windows session="$sh_")"
assert_eq "here (Rex): standard layout" "claude lazygit shell" "$(rex_q op=blocks session="$sh_" window=master | lines)"
wt_run "$repo_h" here
assert_contains "here (Rex): re-run reports the existing window" "already exists in session" "$WT_OUT"
assert_eq "here (Rex): re-run creates nothing" "1" "$(window_count "$sh_" master)"
wt_run "$repo_h" here --new
wt_run "$repo_h" here --new
assert_eq "here --new (Rex): ~2 and ~3" "master master~2 master~3" "$(rex_q op=windows session="$sh_" | sort | lines)"
wt_run "$repo_h" here --close '~2'
assert_eq "here --close ~2 (Rex)" "master master~3" "$(rex_q op=windows session="$sh_" | sort | lines)"
wt_run "$repo_h" here --close
assert_eq "here --close (Rex)" "master~3" "$(rex_q op=windows session="$sh_" | sort | lines)"
here_app_log="$ROOT_TMP/fake-here.log"
start_fake_app wt-test-here-app "$here_app_log"
WT_OUT="$(cd "$repo_h" && REX_CLIENT=wt-test-here-app "$WT" here 2>&1)"; WT_STATUS=$?
assert_status "here (Rex) with an app: succeeds" 0 "$WT_STATUS"
assert_eq "here (Rex): app asked to show the new window" \
  "session.select $(rex_q op=session_id session="$sh_") $(rex_q op=window_id session="$sh_" window=master)" "$(tail -1 "$here_app_log")"
for pid in "${FAKE_PIDS[@]}"; do kill "$pid" 2>/dev/null || true; done

# ── auto: Rex preferred over tmux ────────────────────────────────────────────
log_trace "--- auto: Rex first ---"

tmux_sock="$TMUX_TMPDIR/tmux-$(id -u)/default"
tmux_wins() { tmux list-windows -t "=$1" -F '#{window_name}' 2>/dev/null | sort | lines; }
repo_auto="$(make_repo)"
sauto="$(rex_session_for "$repo_auto")"
tauto="$(basename -- "$repo_auto")"

WT_OUT="$(cd "$repo_auto" && env -u WT_MULTIPLEXER "$WT" here 2>&1)"; WT_STATUS=$?
assert_status "auto, plain shell, Rex reachable: succeeds" 0 "$WT_STATUS"
assert_eq "auto, plain shell, Rex reachable: Rex window" "master" "$(rex_q op=windows session="$sauto")"
assert_eq "auto, plain shell, Rex reachable: no tmux window" "" "$(tmux_wins "$tauto")"

WT_OUT="$(cd "$repo_auto" && env -u WT_MULTIPLEXER REX_RUNTIME_DIR="$ROOT_TMP/no-server" "$WT" here --new 2>&1)"; WT_STATUS=$?
assert_status "auto, plain shell, Rex unreachable: succeeds" 0 "$WT_STATUS"
assert_eq "auto, plain shell, Rex unreachable: tmux window" "master~2" "$(tmux_wins "$tauto")"
assert_not_contains "auto, Rex unreachable: silent fallback (no warning)" "WARNING" "$WT_OUT"

WT_OUT="$(cd "$repo_auto" && env -u WT_MULTIPLEXER TMUX="$tmux_sock,0,0" "$WT" here --new 2>&1)"; WT_STATUS=$?
assert_eq "auto inside tmux, Rex reachable: tmux wins" "master~2 master~3" "$(tmux_wins "$tauto")"
assert_eq "auto inside tmux: no new Rex window" "master" "$(rex_q op=windows session="$sauto")"

WT_OUT="$(cd "$repo_auto" && env -u WT_MULTIPLEXER REX_BLOCK=block:test REX_RUNTIME_DIR="$ROOT_TMP/no-server" "$WT" list 2>&1)"; WT_STATUS=$?
assert_status "auto inside Rex, server unreachable: fails" 1 "$WT_STATUS"
assert_contains "auto inside Rex, server unreachable: clear error" "no Rex server is reachable" "$WT_OUT"

# ── Cross-multiplexer awareness ──────────────────────────────────────────────
log_trace "--- cross-multiplexer ---"

repo_x="$(make_repo)"
sx="$(rex_session_for "$repo_x")"
tx="$(basename -- "$repo_x")"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" new feature/both 2>&1)"
assert_eq "cross: task window in tmux" "feature/both" "$(tmux_wins "$tx")"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" new feature/both 2>&1)"; WT_STATUS=$?
assert_status "cross: same task opened with Rex succeeds" 0 "$WT_STATUS"
assert_contains "cross: warns about the tmux window" "'feature/both' also has a tmux window (session '$tx')" "$WT_OUT"
assert_contains "cross: warning says two sessions may edit the worktree" "two Claude sessions may be editing this worktree" "$WT_OUT"
assert_eq "cross: Rex window created" "1" "$(window_count "$sx" feature/both)"
assert_eq "cross: tmux window left alone" "feature/both" "$(tmux_wins "$tx")"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" open feature/both 2>&1)"
assert_contains "cross: reverse direction warns about the Rex window" "also has a Rex window (session '$sx')" "$WT_OUT"

WT_OUT="$(cd "$repo_x" && "$WT" list 2>&1)"
assert_contains "cross: list has TMUX and REX columns" "TMUX       REX" "$WT_OUT"
assert_contains "cross: list shows running in both" "running    running" "$WT_OUT"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux REX_RUNTIME_DIR="$ROOT_TMP/no-server" "$WT" list 2>&1)"
assert_not_contains "cross: Rex unreachable: no REX column" "REX" "$WT_OUT"

# done with Rex unreachable: only tmux is touched.
git -C "$(wt_path_for "$repo_x" feature/both)" commit -q --allow-empty -m work
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux REX_RUNTIME_DIR="$ROOT_TMP/no-server" "$WT" "done" feature/both 2>&1)"; WT_STATUS=$?
assert_status "cross: done with Rex unreachable succeeds" 0 "$WT_STATUS"
assert_eq "cross: done with Rex unreachable closes tmux" "" "$(tmux_wins "$tx")"
assert_eq "cross: done with Rex unreachable leaves the Rex window" "1" "$(window_count "$sx" feature/both)"

# done / cleanup close the window in every available backend.
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" new feature/both 2>&1)"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" cleanup feature/both 2>&1)"; WT_STATUS=$?
assert_status "cross: cleanup succeeds" 0 "$WT_STATUS"
assert_eq "cross: cleanup closes the Rex window" "0" "$(window_count "$sx" feature/both)"
assert_eq "cross: cleanup closes the tmux window" "" "$(tmux_wins "$tx")"
assert_contains "cross: cleanup logs both closes" "Closed tmux window 'feature/both'" "$WT_OUT"

WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" new feature/both2 2>&1)"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" new feature/both2 2>&1)"
git -C "$(wt_path_for "$repo_x" feature/both2)" commit -q --allow-empty -m work
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" "done" feature/both2 2>&1)"; WT_STATUS=$?
assert_status "cross: done succeeds" 0 "$WT_STATUS"
assert_eq "cross: done closes the Rex window" "0" "$(window_count "$sx" feature/both2)"
assert_eq "cross: done closes the tmux window" "" "$(tmux_wins "$tx")"

# none: neither backend is touched.
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" new feature/keep 2>&1)"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" new feature/keep 2>&1)"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=none "$WT" cleanup feature/keep --force 2>&1)"; WT_STATUS=$?
assert_status "cross: cleanup with none succeeds" 0 "$WT_STATUS"
assert_eq "cross: none leaves the Rex window" "1" "$(window_count "$sx" feature/keep)"
assert_eq "cross: none leaves the tmux window" "feature/keep" "$(tmux_wins "$tx")"

# cleanup run from the task's tmux pane, with a Rex window too: the Rex
# window closes right away, the tmux window (holding the script) on exit.
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" new feature/selfx 2>&1)"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" new feature/selfx 2>&1)"
selfx_log="$ROOT_TMP/selfx.log"
selfx_pane="$(tmux list-panes -t "$(tmux list-windows -t "=$tx" -F '#{window_id} #{window_name}' | awk '$2=="feature/selfx"{print $1}')" -F '#{pane_id}' | tail -n1)"
# The pane's environment comes from the tmux server, which an earlier
# scenario started with Rex pointed elsewhere: point it back at this test's
# Rex server explicitly.
tmux send-keys -t "$selfx_pane" "cd '$repo_x' && REX_RUNTIME_DIR='$REX_RUNTIME_DIR' WT_MULTIPLEXER=auto '$WT' cleanup feature/selfx --force >'$selfx_log' 2>&1" Enter
selfx_gone() { ! tmux list-windows -t "=$tx" -F '#{window_name}' 2>/dev/null | grep -xF feature/selfx >/dev/null; }
check "cross self-cleanup: tmux window closed after the script" wait_until selfx_gone
check "cross self-cleanup: Rex window closed immediately" grep -qF "Closed Rex window 'feature/selfx'" "$selfx_log"
check "cross self-cleanup: tmux close deferred" grep -qF "Closing tmux window 'feature/selfx' in session '$tx' on exit" "$selfx_log"
check "cross self-cleanup: script completed" grep -qF "Cleaned up task 'feature/selfx'" "$selfx_log"
assert_eq "cross self-cleanup: no Rex window left" "0" "$(window_count "$sx" feature/selfx)"

# here --close closes the window in both.
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" here 2>&1)"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=tmux "$WT" here 2>&1)"
assert_contains "cross: here warns about the other backend's window" "also has a Rex window" "$WT_OUT"
WT_OUT="$(cd "$repo_x" && WT_MULTIPLEXER=rex "$WT" here --close 2>&1)"; WT_STATUS=$?
assert_status "cross: here --close succeeds" 0 "$WT_STATUS"
assert_eq "cross: here --close closes the Rex window" "0" "$(window_count "$sx" master)"
assert_eq "cross: here --close closes the tmux window" "feature/keep" "$(tmux_wins "$tx")"

# ── Templates, agents and --tmux (Rex) ───────────────────────────────────────
log_trace "--- templates and agents (Rex) ---"

repo_t="$(make_repo)"
st="$(rex_session_for "$repo_t")"
tt="$(basename -- "$repo_t")"
WT_OUT="$(cd "$repo_t" && env -u WT_TEMPLATE "$WT" new feature/t-bare -a claude 2>&1)"; WT_STATUS=$?
assert_status "Rex default template: new succeeds" 0 "$WT_STATUS"
assert_eq "Rex default template is bare: one block titled after the agent" "claude" \
  "$(rex_q op=blocks session="$st" window=feature/t-bare | lines)"
check "Rex --agent claude reaches the main block" \
  wait_until block_contains "$(rex_q op=block_id session="$st" window=feature/t-bare label=claude)" "STUB:claude --name feature/t-bare"
WT_OUT="$(cd "$repo_t" && env -u WT_TEMPLATE "$WT" new feature/t-ext -t extended -a claude 2>&1)"
assert_eq "Rex -t extended: agent | lazygit over shell" "claude lazygit shell" \
  "$(rex_q op=blocks session="$st" window=feature/t-ext | lines)"
assert_eq "Rex -t extended: 67/33, right column halved" "horizontal:0.67 vertical:0.50" \
  "$(rex_q op=ratios session="$st" window=feature/t-ext | lines)"

# Recorded template reused when the Rex window is recreated.
rex --autostart=false window close -s "$st" "$(rex_q op=window_id session="$st" window=feature/t-ext)" >/dev/null 2>&1
WT_OUT="$(cd "$repo_t" && env -u WT_TEMPLATE "$WT" new feature/t-ext 2>&1)"; WT_STATUS=$?
assert_status "Rex recreate: new succeeds" 0 "$WT_STATUS"
assert_eq "Rex recreate: recorded template and agent reused" "claude lazygit shell" \
  "$(rex_q op=blocks session="$st" window=feature/t-ext | lines)"

# --tmux overrides WT_MULTIPLEXER=rex for one command.
WT_OUT="$(cd "$repo_t" && env -u WT_TEMPLATE "$WT" new feature/t-tmux --tmux -a claude 2>&1)"; WT_STATUS=$?
assert_status "--tmux from a Rex setup: new succeeds" 0 "$WT_STATUS"
assert_eq "--tmux: window created in tmux" "feature/t-tmux" "$(tmux_wins "$tt")"
assert_eq "--tmux: no Rex window" "0" "$(window_count "$st" feature/t-tmux)"

# ── Server unavailable ───────────────────────────────────────────────────────
log_trace "--- server unavailable ---"

repo_u="$(make_repo)"
WT_OUT="$(cd "$repo_u" && REX_RUNTIME_DIR="$ROOT_TMP/no-server" "$WT" new feature/unreachable 2>&1)"; WT_STATUS=$?
assert_status "unreachable server: new fails" 1 "$WT_STATUS"
assert_contains "unreachable server: clear error" "no Rex server is reachable" "$WT_OUT"
check_not "unreachable server: no branch created" \
  git -C "$repo_u" show-ref --verify --quiet refs/heads/feature/unreachable
check_not "unreachable server: no server autostarted" test -S "$ROOT_TMP/no-server/server.sock"

# ── Summary ──────────────────────────────────────────────────────────────────
finish_test
