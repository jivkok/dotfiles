#!/usr/bin/env bash
# REQUIRES: git tmux
# COVERS: bin/worktrees.sh bin/wt-templates/bare.conf bin/wt-templates/extended.conf bin/wt-agents.conf sh/setenv.sh
# Tests for bin/worktrees.sh: the git worktree + tmux task helper.
#
# Isolation: a dedicated tmux server (TMUX_TMPDIR, with TMUX/TMUX_PANE
# unset -- see below), a temporary WORKTREES_DIR, and temporary git repos --
# nothing here touches the real $HOME/worktrees, real repos, or the
# developer's running tmux sessions. `claude` and `lazygit` are stubbed on
# PATH, and WT_TEMPLATE points at a test template shaped like `extended`
# but running the `claude` stub instead of cc-docker, so `new` can be
# exercised (real tmux panes, real git) without depending on -- or actually
# launching -- those tools. The default layout file itself is covered in the
# "default layout" section, with `docker` stubbed.
#
# Real tmux window/pane creation is otherwise expensive and, at volume, has
# crashed a live tmux server (tmux 3.4 segfault under a burst of rapid
# window/split/send-keys calls). So it's used only for scenarios that
# actually assert on tmux behavior (pane layout, window lifecycle, session
# naming); scenarios that only need a task's git/worktree state use
# `make_task` below, which replicates `new`'s git bookkeeping without
# touching tmux at all.
set -uo pipefail

DOTDIR="$(cd "$(dirname "$0")/../.." && pwd)"
WT="$DOTDIR/bin/worktrees.sh"

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

# ── Isolation setup ──────────────────────────────────────────────────────────

ROOT_TMP="$(cd "$(mktemp -d)" && pwd -P)"  # physical path: macOS /var -> /private/var
cleanup() {
  tmux kill-server >/dev/null 2>&1 || true
  rm -rf "$ROOT_TMP"
}
trap cleanup EXIT

# `tmux` prefers `$TMUX` (a live session reference) over `$TMUX_TMPDIR` when
# already inside a session -- so if this suite is run from a shell inside a
# real tmux pane, TMUX_TMPDIR alone does NOT isolate it: every `tmux` call
# below would silently target the real, running server instead of this
# throwaway one. Unsetting TMUX (and TMUX_PANE, its per-pane counterpart) is
# what actually makes TMUX_TMPDIR take effect.
unset TMUX TMUX_PANE
export TMUX_TMPDIR="$ROOT_TMP/tmux"
mkdir -p "$TMUX_TMPDIR"
export WORKTREES_DIR="$ROOT_TMP/worktrees"

# bin/worktrees.sh logs through setup/setup_functions.sh, which appends every
# message to $HOME/.dotfiles_history -- without this, every `wt_run`/`$WT`
# call below would write to the real developer's actual history file.
isolate_home "$ROOT_TMP/home"

STUB_BIN="$ROOT_TMP/stubbin"
mkdir -p "$STUB_BIN"
for tool in claude lazygit docker; do
  write_stub "$STUB_BIN/$tool" "echo \"STUB:$tool \$*\""
done
# cc-docker (default layout's main pane) looks up the latest Claude Code
# version with curl: answer locally instead of reaching the network.
write_stub "$STUB_BIN/curl" "echo 9.9.9"
export PATH="$STUB_BIN:$PATH"

# Backend auto-detection must start from "outside any multiplexer", with no
# Rex server in reach: auto prefers a reachable Rex server over tmux, so the
# developer's real one (or REX_SERVER) must stay invisible. REX_RUNTIME_DIR is
# where `rex` looks for the local server; an empty temp dir has none.
unset REX_BLOCK REX_SESSION REX_SERVER REX_CLIENT REX_CONFIG WT_MULTIPLEXER
# Templates/agents: only the shipped ones and what tests put in their own
# config dir -- never the developer's ~/.config/wt.
unset WT_LAYOUT_FILE WT_AGENT
export XDG_CONFIG_HOME="$ROOT_TMP/xdg"
export REX_RUNTIME_DIR="$ROOT_TMP/no-rex-run" REX_HOME="$ROOT_TMP/no-rex-home"
mkdir -p "$REX_RUNTIME_DIR" "$REX_HOME"

# Test template: same shape as bin/wt-templates/extended.conf, `claude` stub in the
# main pane.
TEST_LAYOUT="$ROOT_TMP/layout.conf"
cat >"$TEST_LAYOUT" <<'LAYOUT'
main claude  67 focus -- claude --name {branch}
side lazygit 1        -- lazygit
side shell   1        --
LAYOUT
export WT_TEMPLATE="$TEST_LAYOUT"

# PATH with everything `new` needs except `lazygit` (neither the stub nor any
# real install), to test the missing-dependency path.
NO_LAZYGIT_PATH="$(path_without lazygit "$ROOT_TMP")"

# ── Test helpers ─────────────────────────────────────────────────────────────

# make_repo <branch> -- creates a fresh temp git repo with one commit on
# <branch>. Prints its path.
make_repo() {
  local branch="$1" dir
  dir="$(mktemp -d "$ROOT_TMP/repo-XXXXXX")"
  git init -q -b "$branch" "$dir"
  git -C "$dir" config user.name "Test User"
  git -C "$dir" config user.email "test@example.com"
  echo "init" >"$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m "initial commit"
  printf '%s' "$dir"
}

# wt_run <repo> <args...> -- runs worktrees.sh from inside <repo>.
# Sets WT_OUT (combined stdout+stderr) and WT_STATUS (exit code).
wt_run() {
  local repo="$1"
  shift
  WT_OUT="$(cd "$repo" && "$WT" "$@" 2>&1)"
  WT_STATUS=$?
}

repo_name() { basename -- "$1"; }

wt_path_for() {
  printf '%s/%s/%s' "$WORKTREES_DIR" "$(repo_name "$1")" "$2"
}

# make_task <repo> <branch> [base] -- creates a task's branch, worktree, and
# recorded base branch directly (the git/worktree bookkeeping `new` does),
# without creating a tmux window. For scenarios that only exercise
# rebase/done/cleanup/list logic and never assert on tmux state -- `new`
# itself is fully covered, tmux window and all, in the "new" and
# "end-to-end lifecycle" sections below. Not itself asserted on, same as
# make_repo: trusted setup plumbing, not the subject under test.
make_task() {
  local repo="$1" branch="$2" base="${3:-master}" path
  path="$(wt_path_for "$repo" "$branch")"
  git -C "$repo" worktree add -q -b "$branch" "$path" "$base"
  git -C "$repo" config "wt.$branch.base" "$base"
}

# Computed once -- several scenarios below branch on OS (real tmux + real
# claude/lazygit are Linux-only reliable here; see TEST_OS's uses).
TEST_OS="$(uname -s)"

# skip_unless_linux <reason> -- true (caller runs its real-tmux assertion)
# only on Linux; otherwise logs <reason> and returns false, so callers write
# `if skip_unless_linux "..."; then <assertion>; fi`.
skip_unless_linux() {
  [ "$TEST_OS" = "Linux" ] && return 0
  log_trace "$1; skipping on $TEST_OS"
  return 1
}

# wt_is_locked <repo> <worktree-path> -- `git worktree list` always reports
# the symlink-resolved physical path (e.g. /private/var/... on macOS, where
# $TMPDIR is a symlink), so the path is resolved the same way here before
# comparing, like the resolved_wt1 comparison above.
wt_is_locked() {
  local repo="$1" path
  path="$(cd -- "$2" && pwd -P)" || return 1
  git -C "$repo" worktree list --porcelain | awk -v p="$path" '$1=="worktree"{c=substr($0,10)} $1=="locked"&&c==p{f=1} END{exit !f}'
}

tmux_session_exists() { tmux has-session -t "=$1" 2>/dev/null; }
tmux_window_exists() {
  tmux list-windows -t "=$1" -F '#{window_name}' 2>/dev/null | grep -xF "$2" >/dev/null
}
window_gone() { ! tmux_window_exists "$@"; }

# wait_until <cmd...> -- polls cmd for up to ~3s; true once it succeeds.
wait_until() {
  local _n
  for _n in $(seq 1 30); do
    "$@" && return 0
    sleep 0.1
  done
  return 1
}

# wait_until_long <cmd...> -- like wait_until, for up to ~15s.
wait_until_long() {
  local _n
  for _n in $(seq 1 150); do
    "$@" && return 0
    sleep 0.1
  done
  return 1
}

# -J joins wrapped lines: long commands wrap in the narrower panes.
pane_contains() { tmux capture-pane -pJ -S - -t "$1" 2>/dev/null | grep -F "$2" >/dev/null; }

# wait_pane_contains <pane-target> <substring> -- polls capture-pane briefly.
wait_pane_contains() { wait_until pane_contains "$@"; }

assert_status() {
  local label="$1" expected="$2" actual="$3"
  if [ "$actual" = "$expected" ]; then
    ok "$label (exit $actual)"
  else
    fail "$label (expected exit $expected, got $actual). Output: $WT_OUT"
  fi
}

# ── General / validation ─────────────────────────────────────────────────────
log_trace "--- general / validation ---"

nongit_dir="$(mktemp -d "$ROOT_TMP/nongit-XXXXXX")"
wt_run "$nongit_dir" list
assert_status "outside a git repo: fails" 1 "$WT_STATUS"
assert_contains "outside a git repo: useful error" "Not inside a Git repository" "$WT_OUT"
repo0="$(make_repo master)"

wt_run "$repo0"
assert_status "no command: fails" 1 "$WT_STATUS"

wt_run "$repo0" --help
assert_contains "--help lists 'here'" "here [--new | --close [~N]]" "$WT_OUT"
assert_contains "--help explains 'here'" "window only: no branch or worktree" "$WT_OUT"
assert_contains "--help documents the auto order" "Rex server reachable -> Rex" "$WT_OUT"

wt_run "$repo0" bogus-command
assert_status "unknown command: fails" 1 "$WT_STATUS"
assert_contains "unknown command: useful error" "Unknown command" "$WT_OUT"
for cmd in new open rebase "fi" "done" "ri" cleanup; do
  wt_run "$repo0" "$cmd"
  assert_status "'$cmd' without branch arg: fails" 1 "$WT_STATUS"
  assert_contains "'$cmd' without branch arg: usage shown" "Usage:" "$WT_OUT"
done

wt_run "$repo0" new "bad branch!"
assert_status "invalid characters rejected" 1 "$WT_STATUS"

long_branch="$(printf 'a%.0s' $(seq 1 81))"
wt_run "$repo0" new "$long_branch"
assert_status "branch >80 chars rejected" 1 "$WT_STATUS"

wt_run "$repo0" new "bad..name"
assert_status "git-invalid branch name rejected (check-ref-format)" 1 "$WT_STATUS"

wt_run "$repo0" new 123
assert_status "digits-only branch rejected" 1 "$WT_STATUS"
assert_contains "digits-only branch: useful error" "cannot be only digits" "$WT_OUT"

# An unrelated directory at the worktree path is never adopted or overwritten.
collide_path="$(wt_path_for "$repo0" collide-branch)"
mkdir -p "$collide_path"
wt_run "$repo0" new collide-branch
assert_status "unrelated dir at worktree path rejected" 1 "$WT_STATUS"
assert_contains "unrelated dir at worktree path: useful error" "is not a worktree of" "$WT_OUT"
rm -rf "$collide_path"

# A branch checked out somewhere else can't get a second worktree.
wt_run "$repo0" new master
assert_status "branch checked out elsewhere rejected" 1 "$WT_STATUS"
assert_contains "branch checked out elsewhere: useful error" "already checked out" "$WT_OUT"

# ── new ───────────────────────────────────────────────────────────────────────
log_trace "--- new ---"

repo1="$(make_repo master)"
session1="$(repo_name "$repo1")"
branch1="feature/nested/thing"

wt_run "$repo1" new "$branch1"
assert_status "new: succeeds" 0 "$WT_STATUS"

check "new: branch created" git -C "$repo1" show-ref --verify --quiet "refs/heads/$branch1"

wt1="$(wt_path_for "$repo1" "$branch1")"
expected_wt1="$WORKTREES_DIR/$(repo_name "$repo1")/$branch1"
assert_eq "new: worktree path matches WORKTREES_DIR/<repo>/<branch>" "$expected_wt1" "$wt1"
check "new: worktree dir exists (nested '/' path)" test -d "$wt1"

recorded_base="$(git -C "$repo1" config --get "wt.$branch1.base")"
assert_eq "new: records current branch as base" "master" "$recorded_base"

check "new: tmux session created" tmux_session_exists "$session1"
check "new: tmux window created" tmux_window_exists "$session1" "$branch1"

pane_count="$(tmux_pane_count "$session1:$branch1")"
assert_eq "new: window has 3 panes" "3" "$pane_count"

resolved_wt1="$(cd "$wt1" && pwd -P)"
all_cwds_match=1
while IFS= read -r cwd; do
  resolved_cwd="$(cd "$cwd" && pwd -P)"
  [ "$resolved_cwd" = "$resolved_wt1" ] || all_cwds_match=0
done < <(tmux list-panes -t "$session1:$branch1" -F '#{pane_current_path}')
if [ "$all_cwds_match" -eq 1 ]; then
  ok "new: all panes start in the task worktree"
else
  fail "new: not all panes start in the task worktree"
fi

win_width="$(tmux display-message -p -t "$session1:$branch1" '#{window_width}')"
left_width="$(tmux list-panes -t "$session1:$branch1" -F '#{pane_width}' | head -1)"
left_pct=$((left_width * 100 / win_width))
if [ "$left_pct" -ge 55 ] && [ "$left_pct" -le 78 ]; then
  ok "new: left (claude) pane is approximately 67% of window width ($left_pct%)"
else
  fail "new: left pane width ratio out of expected range: $left_pct%"
fi

pane_ids=()
while IFS= read -r pid; do pane_ids+=("$pid"); done < <(tmux list-panes -t "$session1:$branch1" -F '#{pane_id}')

titles="$(tmux list-panes -t "$session1:$branch1" -F '#{pane_title}')"
assert_eq "new: panes titled claude, lazygit, shell (left, then right top to bottom)" \
  "claude lazygit shell" "$(printf '%s' "$titles" | tr '\n' ' ')"
assert_not_contains "new: no ranger pane" "ranger" "$titles"
# Pane *content* depends on the stub dir winning on $PATH inside the pane's
# own shell. On macOS that shell starts as a login shell, so /etc/zprofile's
# path_helper (plus this repo's own darwin-only `brew shellenv` in
# sh/path.sh) reorders PATH ahead of the stub dir and the real claude/
# lazygit run instead -- worktrees.sh is Linux-first anyway, so this
# is skipped on macOS rather than chasing the shell-init race.
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  check "new: claude launched in left pane with --name <branch>" \
    wait_pane_contains "${pane_ids[0]}" "STUB:claude --name $branch1"
  check "new: lazygit launched in its pane" \
    wait_pane_contains "${pane_ids[1]}" "STUB:lazygit"
fi

# Second task in the same repo reuses the session, adds a window.
branch1b="feature/second"
wt_run "$repo1" new "$branch1b"
assert_status "new: second task in same repo succeeds" 0 "$WT_STATUS"
session_count="$(tmux list-sessions -F '#{session_name}' | grep -c "^$session1\$")"
assert_eq "new: second task reuses the same tmux session" "1" "$session_count"
check "new: second task gets its own window" tmux_window_exists "$session1" "$branch1b"

# ── new: idempotent re-runs ───────────────────────────────────────────────────
log_trace "--- new: idempotent ---"

wt_run "$repo1" new "$branch1"
assert_status "new: re-run on a complete task succeeds" 0 "$WT_STATUS"
assert_contains "new: re-run reports existing branch" "already exists; reusing it" "$WT_OUT"
assert_contains "new: re-run reports existing worktree" "Worktree already exists" "$WT_OUT"
assert_contains "new: re-run reports existing window" "already exists in session" "$WT_OUT"
assert_eq "new: re-run keeps a single window for the task" "1" \
  "$(tmux list-windows -t "=$session1" -F '#{window_name}' | grep -cxF "$branch1")"
assert_eq "new: re-run leaves the existing window's 3 panes alone" "3" \
  "$(tmux_pane_count "$session1:$branch1")"

# Partial state: window gone (e.g. tmux setup failed) -> re-run recreates only the window.
tmux kill-window -t "=$session1:$branch1"
wt_run "$repo1" new "$branch1"
assert_status "new: re-run after lost window succeeds" 0 "$WT_STATUS"
check "new: re-run recreates the missing window" tmux_window_exists "$session1" "$branch1"
assert_eq "new: recreated window has 3 panes" "3" "$(tmux_pane_count "$session1:$branch1")"

# Partial state: worktree dir deleted by hand -> re-run re-adds it for the existing branch.
rm -rf "$wt1"
wt_run "$repo1" new "$branch1"
assert_status "new: re-run after deleted worktree dir succeeds" 0 "$WT_STATUS"
check "new: re-run re-adds the worktree" test -e "$wt1/.git"
assert_eq "new: re-added worktree is on the task branch" "$branch1" \
  "$(git -C "$wt1" rev-parse --abbrev-ref HEAD)"

# Existing branch without worktree/window (created outside 'new').
git -C "$repo1" branch pre-existing >/dev/null
wt_run "$repo1" new pre-existing
assert_status "new: existing branch is reused" 0 "$WT_STATUS"
check "new: worktree created for existing branch" test -d "$(wt_path_for "$repo1" pre-existing)"
check "new: window created for existing branch" tmux_window_exists "$session1" pre-existing
assert_eq "new: base recorded for existing branch" "master" "$(git -C "$repo1" config --get wt.pre-existing.base)"

# A recorded base is kept, even when re-run from another branch.
git -C "$repo1" config wt.pre-existing.base some-base
wt_run "$repo1" new pre-existing
assert_eq "new: re-run keeps the recorded base" "some-base" "$(git -C "$repo1" config --get wt.pre-existing.base)"

# ── Path resolution ──────────────────────────────────────────────────────────
log_trace "--- path resolution ---"

# WORKTREES_DIR through a symlink: list must still show the task (git reports
# symlink-resolved worktree paths).
repo_link="$(make_repo master)"
mkdir -p "$ROOT_TMP/real-wt"
ln -s "$ROOT_TMP/real-wt" "$ROOT_TMP/link-wt"
WORKTREES_DIR="$ROOT_TMP/link-wt" wt_run "$repo_link" new feature/via-link
assert_status "symlinked WORKTREES_DIR: new succeeds" 0 "$WT_STATUS"
WORKTREES_DIR="$ROOT_TMP/link-wt" wt_run "$repo_link" list
assert_contains "symlinked WORKTREES_DIR: list shows the task" "feature/via-link" "$WT_OUT"

# Relative WORKTREES_DIR, invoked from a subdirectory: one consistent location
# (relative to the current directory) for git and for the script's own checks.
repo_rel="$(make_repo master)"
mkdir -p "$repo_rel/sub"
rel_wt="$(cd "$repo_rel/sub/../.." && pwd -P)/rel-wt/$(repo_name "$repo_rel")/feature/rel"
WT_OUT="$(cd "$repo_rel/sub" && WORKTREES_DIR=../../rel-wt "$WT" new feature/rel 2>&1)"; WT_STATUS=$?
assert_status "relative WORKTREES_DIR: new succeeds" 0 "$WT_STATUS"
check "relative WORKTREES_DIR: worktree created relative to the current dir" test -e "$rel_wt/.git"
WT_OUT="$(cd "$repo_rel/sub" && WORKTREES_DIR=../../rel-wt "$WT" list 2>&1)"
assert_contains "relative WORKTREES_DIR: list shows the task" "feature/rel" "$WT_OUT"

# Submodule: repo root is the submodule's own work tree (not .git/modules).
repo_super="$(make_repo master)"
repo_subsrc="$(make_repo master)"
git -C "$repo_super" -c protocol.file.allow=always submodule add -q "$repo_subsrc" libsub >/dev/null 2>&1
git -C "$repo_super/libsub" config user.name "Test User"
git -C "$repo_super/libsub" config user.email "test@example.com"
wt_run "$repo_super/libsub" new feature/in-sub
assert_status "submodule: new succeeds" 0 "$WT_STATUS"
check "submodule: worktree under WORKTREES_DIR/<submodule>/" test -e "$WORKTREES_DIR/libsub/feature/in-sub/.git"
check "submodule: tmux session named after the submodule" tmux_session_exists libsub
check_not "submodule: no 'modules' session" tmux_session_exists modules

# Missing dependency (lazygit, named by the layout): fails cleanly, no partial state.
repo2="$(make_repo master)"
branch2="feature/deps"
WT_OUT="$(cd "$repo2" && PATH="$NO_LAZYGIT_PATH" WORKTREES_DIR="$WORKTREES_DIR" TMUX_TMPDIR="$TMUX_TMPDIR" "$WT" new "$branch2" 2>&1)"
WT_STATUS=$?
assert_status "new: fails when a layout's tool (lazygit) is missing" 1 "$WT_STATUS"
assert_contains "new: missing-dependency error names the tool" "lazygit" "$WT_OUT"
check_not "new: no branch created when dependencies are missing" \
  git -C "$repo2" show-ref --verify --quiet "refs/heads/$branch2"
check_not "new: no worktree created when dependencies are missing" \
  test -e "$(wt_path_for "$repo2" "$branch2")"

# ── list ─────────────────────────────────────────────────────────────────────
log_trace "--- list ---"

repo3="$(make_repo master)"
branch3="feature/listed"
wt_run "$repo3" new "$branch3"
assert_status "list: setup task succeeds" 0 "$WT_STATUS"
wt3="$(wt_path_for "$repo3" "$branch3")"

# A second task in repo3 so the session survives when branch3's window is
# killed below (a session is destroyed once its last window closes).
branch3keepalive="feature/keepalive"
wt_run "$repo3" new "$branch3keepalive"
assert_status "list: keepalive task succeeds" 0 "$WT_STATUS"

repo4="$(make_repo master)"
branch4="feature/other-repo"
make_task "$repo4" "$branch4"

wt_run "$repo3" list
assert_status "list: succeeds" 0 "$WT_STATUS"
assert_contains "list: shows this repo's task" "$branch3" "$WT_OUT"
assert_not_contains "list: does not show unrelated repo's task" "$branch4" "$WT_OUT"
assert_contains "list: shows recorded base branch" "master" "$WT_OUT"
assert_contains "list: reports clean git state" "clean" "$WT_OUT"
assert_contains "list: reports running tmux state" "running" "$WT_OUT"
# Dirty state
echo "dirty" >>"$wt3/README.md"
wt_run "$repo3" list
assert_contains "list: reports dirty git state" "dirty" "$WT_OUT"
git -C "$wt3" checkout -q -- README.md

# Ahead count
git -C "$wt3" commit -q --allow-empty -m "task commit"
wt_run "$repo3" list
assert_contains "list: reports commits ahead" "1" "$WT_OUT"
# tmux stopped state
tmux kill-window -t "$(repo_name "$repo3"):$branch3"
wt_run "$repo3" list
assert_contains "list: reports stopped tmux state" "stopped" "$WT_OUT"
# ── open ─────────────────────────────────────────────────────────────────────
log_trace "--- open ---"

wt_run "$repo3" open no-such-branch
assert_status "open: missing worktree fails clearly" 1 "$WT_STATUS"
assert_contains "open: missing worktree error" "No worktree" "$WT_OUT"
# branch3's window was killed above (still has a worktree, no window).
wt_run "$repo3" open "$branch3"
assert_status "open: missing tmux window fails clearly" 1 "$WT_STATUS"
assert_contains "open: missing tmux window error" "No tmux window" "$WT_OUT"
assert_contains "open: missing window error says how to recreate it" "Run 'new $branch3'" "$WT_OUT"
repo5="$(make_repo master)"
branch5="feature/openable"
wt_run "$repo5" new "$branch5"
wt_run "$repo5" open "$branch5"
assert_status "open: succeeds (best-effort outside a terminal)" 0 "$WT_STATUS"

# ── rebase / fi ──────────────────────────────────────────────────────────────
log_trace "--- rebase / fi ---"

repo6="$(make_repo master)"
branch6="feature/rebase-me"
make_task "$repo6" "$branch6"
wt6="$(wt_path_for "$repo6" "$branch6")"

# Advance base, add a non-conflicting commit on the task branch.
echo "base change" >>"$repo6/README.md"
git -C "$repo6" commit -q -am "advance base"
echo "task change" >"$wt6/task.txt"
git -C "$wt6" add task.txt
git -C "$wt6" commit -q -m "task work"

wt_run "$repo6" rebase "$branch6"
assert_status "rebase: succeeds onto advanced base" 0 "$WT_STATUS"
base_head="$(git -C "$repo6" rev-parse master)"
task_parent="$(git -C "$wt6" rev-parse "$branch6~1")"
assert_eq "rebase: task branch now sits on top of base" "$base_head" "$task_parent"

# fi is an alias for rebase.
branch6b="feature/fi-alias"
make_task "$repo6" "$branch6b"
wt6b="$(wt_path_for "$repo6" "$branch6b")"
echo "task change b" >"$wt6b/task-b.txt"
git -C "$wt6b" add task-b.txt
git -C "$wt6b" commit -q -m "task b work"
wt_run "$repo6" "fi" "$branch6b"
assert_status "fi: behaves like rebase" 0 "$WT_STATUS"

# Refuses a dirty task worktree.
echo "uncommitted" >>"$wt6/task.txt"
wt_run "$repo6" rebase "$branch6"
assert_status "rebase: refuses dirty task worktree" 1 "$WT_STATUS"
assert_contains "rebase: dirty worktree error" "uncommitted changes" "$WT_OUT"
git -C "$wt6" checkout -q -- task.txt

# Conflict: stop, leave rebase-conflict state, don't auto-resolve.
repo7="$(make_repo master)"
branch7="feature/conflict"
make_task "$repo7" "$branch7"
wt7="$(wt_path_for "$repo7" "$branch7")"
echo "base version" >"$repo7/conflict.txt"
git -C "$repo7" add conflict.txt
git -C "$repo7" commit -q -m "base edits conflict.txt"
echo "task version" >"$wt7/conflict.txt"
git -C "$wt7" add conflict.txt
git -C "$wt7" commit -q -m "task edits conflict.txt"

wt_run "$repo7" rebase "$branch7"
assert_status "rebase: conflict reports failure" 1 "$WT_STATUS"
assert_contains "rebase: conflict message" "conflict" "$WT_OUT"
check "rebase: leaves worktree in git rebase-conflict state" \
  git -C "$wt7" rev-parse --verify -q REBASE_HEAD
git -C "$wt7" rebase --abort

# ── done / ri ────────────────────────────────────────────────────────────────
log_trace "--- done / ri ---"

repo8="$(make_repo master)"
branch8="feature/done-me"
# A real 'new' here (for the tmux-close assertion below) launches real
# claude/lazygit on macOS (see the "new" section's pane-content note)
# which can race the git writes just below in the same worktree; make_task
# sidesteps that at the cost of the tmux-close assertion on non-Linux.
if [ "$TEST_OS" = "Linux" ]; then
  wt_run "$repo8" new "$branch8"
else
  make_task "$repo8" "$branch8"
fi
wt8="$(wt_path_for "$repo8" "$branch8")"
session8="$(repo_name "$repo8")"

# Advance base too, so a real rebase is required before the ff-only merge
# can succeed -- proves `done` rebases before integrating.
echo "base advance" >>"$repo8/README.md"
git -C "$repo8" commit -q -am "advance base for done"
echo "task work" >"$wt8/task.txt"
git -C "$wt8" add task.txt
git -C "$wt8" commit -q -m "task work for done"

wt_run "$repo8" "done" "$branch8"
assert_status "done: succeeds" 0 "$WT_STATUS"
master_head="$(git -C "$repo8" rev-parse master)"
task_head="$(git -C "$wt8" rev-parse "$branch8")"
assert_eq "done: fast-forward merges task into base" "$task_head" "$master_head"
check "done: task worktree preserved" test -d "$wt8"
check "done: task branch preserved" git -C "$repo8" show-ref --verify --quiet "refs/heads/$branch8"
if skip_unless_linux "tmux-close check needs a real 'new' launch"; then
  check_not "done: tmux window closed after integration" tmux_window_exists "$session8" "$branch8"
fi

# ri is an alias for done.
repo9="$(make_repo master)"
branch9="feature/ri-alias"
make_task "$repo9" "$branch9"
wt9="$(wt_path_for "$repo9" "$branch9")"
echo "ri work" >"$wt9/ri.txt"
git -C "$wt9" add ri.txt
git -C "$wt9" commit -q -m "ri work"
wt_run "$repo9" "ri" "$branch9"
assert_status "ri: behaves like done" 0 "$WT_STATUS"
assert_eq "ri: fast-forward merges task into base" \
  "$(git -C "$wt9" rev-parse "$branch9")" "$(git -C "$repo9" rev-parse master)"

# Refuses a dirty task worktree.
repo10="$(make_repo master)"
branch10="feature/dirty-task-done"
if [ "$TEST_OS" = "Linux" ]; then
  wt_run "$repo10" new "$branch10"
else
  make_task "$repo10" "$branch10"
fi
wt10="$(wt_path_for "$repo10" "$branch10")"
git -C "$wt10" commit -q --allow-empty -m "task commit"
echo "uncommitted" >"$wt10/dirty.txt"
wt_run "$repo10" "done" "$branch10"
assert_status "done: refuses dirty task worktree" 1 "$WT_STATUS"
if skip_unless_linux "tmux-preserved check needs a real 'new' launch"; then
  check "done: tmux window preserved when refused" \
    tmux_window_exists "$(repo_name "$repo10")" "$branch10"
fi
rm -f "$wt10/dirty.txt"

# Refuses a dirty base worktree.
repo11="$(make_repo master)"
branch11="feature/dirty-base-done"
make_task "$repo11" "$branch11"
wt11="$(wt_path_for "$repo11" "$branch11")"
git -C "$wt11" commit -q --allow-empty -m "task commit"
echo "dirty base" >|"$repo11/README.md"
wt_run "$repo11" "done" "$branch11"
assert_status "done: refuses dirty base worktree" 1 "$WT_STATUS"
git -C "$repo11" checkout -q -- README.md

# Conflict: preserves state, does not remove worktree/branch/tmux window.
repo12="$(make_repo master)"
branch12="feature/done-conflict"
if [ "$TEST_OS" = "Linux" ]; then
  wt_run "$repo12" new "$branch12"
else
  make_task "$repo12" "$branch12"
fi
wt12="$(wt_path_for "$repo12" "$branch12")"
session12="$(repo_name "$repo12")"
echo "base version" >"$repo12/conflict.txt"
git -C "$repo12" add conflict.txt
git -C "$repo12" commit -q -m "base edits conflict.txt"
echo "task version" >"$wt12/conflict.txt"
git -C "$wt12" add conflict.txt
git -C "$wt12" commit -q -m "task edits conflict.txt"

wt_run "$repo12" "done" "$branch12"
assert_status "done: conflict reports failure" 1 "$WT_STATUS"
check "done: conflict preserves task worktree" test -d "$wt12"
check "done: conflict preserves task branch" \
  git -C "$repo12" show-ref --verify --quiet "refs/heads/$branch12"
if skip_unless_linux "tmux-preserved check needs a real 'new' launch"; then
  check "done: conflict preserves tmux window" tmux_window_exists "$session12" "$branch12"
fi
git -C "$wt12" rebase --abort

# ── cleanup ──────────────────────────────────────────────────────────────────
log_trace "--- cleanup ---"

# Normal cleanup after a completed (`done`) task, nested branch name.
repo13="$(make_repo master)"
branch13="feature/nested/cleanup-me"
make_task "$repo13" "$branch13"
wt13="$(wt_path_for "$repo13" "$branch13")"
git -C "$wt13" commit -q --allow-empty -m "task work"
wt_run "$repo13" "done" "$branch13"
assert_status "cleanup: setup (done) succeeds" 0 "$WT_STATUS"

wt_run "$repo13" cleanup "$branch13"
assert_status "cleanup: succeeds on an integrated task" 0 "$WT_STATUS"
check_not "cleanup: worktree removed" test -e "$wt13"
check_not "cleanup: branch removed" git -C "$repo13" show-ref --verify --quiet "refs/heads/$branch13"
if [ -z "$(git -C "$repo13" config --get "wt.$branch13.base" 2>/dev/null)" ]; then
  ok "cleanup: base-branch metadata removed"
else
  fail "cleanup: base-branch metadata still present"
fi
check_not "cleanup: empty nested parent dirs pruned" \
  test -d "$WORKTREES_DIR/$(repo_name "$repo13")/feature/nested"
check "cleanup: repo boundary dir left in place" \
  test -d "$WORKTREES_DIR/$(repo_name "$repo13")"
check "cleanup: base branch not deleted" \
  git -C "$repo13" show-ref --verify --quiet "refs/heads/master"

# Refuses a dirty worktree without --force.
repo14="$(make_repo master)"
branch14="feature/dirty-cleanup"
make_task "$repo14" "$branch14"
wt14="$(wt_path_for "$repo14" "$branch14")"
echo "uncommitted" >"$wt14/dirty.txt"
wt_run "$repo14" cleanup "$branch14"
assert_status "cleanup: refuses dirty worktree" 1 "$WT_STATUS"
check "cleanup: dirty worktree preserved" test -d "$wt14"

# Refuses an unmerged branch without --force.
repo15="$(make_repo master)"
branch15="feature/unmerged-cleanup"
make_task "$repo15" "$branch15"
wt15="$(wt_path_for "$repo15" "$branch15")"
git -C "$wt15" commit -q --allow-empty -m "unmerged work"
wt_run "$repo15" cleanup "$branch15"
assert_status "cleanup: refuses unmerged branch" 1 "$WT_STATUS"
check "cleanup: unmerged branch preserved" \
  git -C "$repo15" show-ref --verify --quiet "refs/heads/$branch15"

# --force allows discarding dirty/unmerged work.
wt_run "$repo15" cleanup "$branch15" --force
assert_status "cleanup --force: succeeds on unmerged branch" 0 "$WT_STATUS"
check_not "cleanup --force: branch removed" \
  git -C "$repo15" show-ref --verify --quiet "refs/heads/$branch15"
check "cleanup --force: base branch not deleted" \
  git -C "$repo15" show-ref --verify --quiet "refs/heads/master"

# ── Alias ────────────────────────────────────────────────────────────────────
log_trace "--- alias ---"

# sh/setenv.sh sources cleanly on its own (see test-sh-libs.sh), so check the
# alias it actually defines rather than its source text.
mkdir -p "$ROOT_TMP/home"
# shellcheck disable=SC2016  # the snippet expands in the child shell
alias_out="$(env -u SSH_TTY HOME="$ROOT_TMP/home" DOTDIR="$DOTDIR" bash -c \
  'dotdir="$DOTDIR"; source "$dotdir/sh/setenv.sh" >/dev/null 2>&1; alias wt' 2>&1)"
assert_eq "sh/setenv.sh defines the wt alias" "alias wt='$DOTDIR/bin/worktrees.sh'" "$alias_out"

# ── End-to-end lifecycle ─────────────────────────────────────────────────────
# One continuous walkthrough of the full task lifecycle in a single repo:
# new -> list -> rebase (clean, then conflicting) -> resolve -> done -> cleanup.
log_trace "--- end-to-end lifecycle ---"

# The real claude/lazygit launched into the task window do background
# git work of their own (e.g. a status-like scan refreshes the index), which
# on Linux hits the inert stubs but on macOS -- where the pane's login shell
# resolves the real tools instead, see the "new" section above -- can race
# the foreground git writes just below and intermittently fail them with
# "Unable to create .../index.lock". worktrees.sh is Linux-first anyway, so
# the real walkthrough is skipped on macOS rather than chasing that race;
# rebase/done/cleanup/lock logic itself is still covered without tmux by the
# make_task-based sections above and "manual lock respected by cleanup" below.
if [ "$TEST_OS" = "Linux" ]; then
  e2e_repo="$(make_repo master)"
  echo "shared" >"$e2e_repo/shared.txt"
  git -C "$e2e_repo" add shared.txt
  git -C "$e2e_repo" commit -q -m "add shared.txt"
  e2e_session="$(repo_name "$e2e_repo")"
  e2e_branch="feature/one"

  wt_run "$e2e_repo" new "$e2e_branch"
  assert_status "e2e: new feature/one succeeds" 0 "$WT_STATUS"
  e2e_wt="$(wt_path_for "$e2e_repo" "$e2e_branch")"
  check "e2e: branch created" git -C "$e2e_repo" show-ref --verify --quiet "refs/heads/$e2e_branch"
  check "e2e: worktree created at expected path" test -d "$e2e_wt"
  check "e2e: tmux session/window created" tmux_window_exists "$e2e_session" "$e2e_branch"
  check "e2e: new locks the worktree" wt_is_locked "$e2e_repo" "$e2e_wt"
  # A missing worktree directory (e.g. repo seen from a container) must not be pruned.
  mv "$e2e_wt" "${e2e_wt}.away"
  git -C "$e2e_repo" worktree prune
  mv "${e2e_wt}.away" "$e2e_wt"
  check "e2e: locked worktree survives git worktree prune" wt_is_locked "$e2e_repo" "$e2e_wt"
  wt_run "$e2e_repo" new "$e2e_branch"
  assert_status "e2e: re-running new on a locked worktree succeeds" 0 "$WT_STATUS"
  check "e2e: worktree still locked after re-running new" wt_is_locked "$e2e_repo" "$e2e_wt"
  e2e_pane_count="$(tmux_pane_count "$e2e_session:$e2e_branch")"
  assert_eq "e2e: window has 3 panes" "3" "$e2e_pane_count"

  wt_run "$e2e_repo" list
  assert_contains "e2e: list shows the task" "$e2e_branch" "$WT_OUT"
  # Commit a change in the task, then advance the base branch (non-conflicting).
  echo "task work" >"$e2e_wt/task.txt"
  git -C "$e2e_wt" add task.txt
  git -C "$e2e_wt" commit -q -m "task work"
  echo "base work" >"$e2e_repo/base.txt"
  git -C "$e2e_repo" add base.txt
  git -C "$e2e_repo" commit -q -m "base work"

  wt_run "$e2e_repo" rebase "$e2e_branch"
  assert_status "e2e: clean rebase onto advanced base succeeds" 0 "$WT_STATUS"

  # Now create a genuine conflict on shared.txt: diverging edits on base and task.
  echo "base edit" >|"$e2e_repo/shared.txt"
  git -C "$e2e_repo" commit -q -am "base edits shared.txt"
  echo "task edit" >|"$e2e_wt/shared.txt"
  git -C "$e2e_wt" commit -q -am "task edits shared.txt"

  wt_run "$e2e_repo" rebase "$e2e_branch"
  assert_status "e2e: conflicting rebase reports failure" 1 "$WT_STATUS"
  check "e2e: safe conflict state (REBASE_HEAD present)" \
    git -C "$e2e_wt" rev-parse --verify -q REBASE_HEAD

  # Resolve the conflict for real (not just abort) so the task can complete.
  echo "merged" >|"$e2e_wt/shared.txt"
  git -C "$e2e_wt" add shared.txt
  git -C "$e2e_wt" -c core.editor=true rebase --continue >/dev/null

  wt_run "$e2e_repo" "done" "$e2e_branch"
  assert_status "e2e: done integrates the completed task" 0 "$WT_STATUS"
  assert_eq "e2e: base fast-forwarded to task" \
    "$(git -C "$e2e_wt" rev-parse "$e2e_branch")" "$(git -C "$e2e_repo" rev-parse master)"
  check_not "e2e: tmux task window removed after done" tmux_window_exists "$e2e_session" "$e2e_branch"
  check "e2e: worktree still exists after done" test -d "$e2e_wt"
  check "e2e: branch still exists after done" git -C "$e2e_repo" show-ref --verify --quiet "refs/heads/$e2e_branch"

  wt_run "$e2e_repo" cleanup "$e2e_branch"
  assert_status "e2e: cleanup succeeds" 0 "$WT_STATUS"
  check_not "e2e: worktree removed after cleanup" test -e "$e2e_wt"
  check_not "e2e: branch removed after cleanup" git -C "$e2e_repo" show-ref --verify --quiet "refs/heads/$e2e_branch"
  if [ -z "$(git -C "$e2e_repo" config --get "wt.$e2e_branch.base" 2>/dev/null)" ]; then
    ok "e2e: base-branch metadata removed after cleanup"
  else
    fail "e2e: base-branch metadata still present after cleanup"
  fi
else
  log_trace "real-tmux walkthrough races the real claude/lazygit it launches; skipping on $TEST_OS"
fi

# A lock placed by hand (not ours) must survive cleanup: removal fails loudly.
log_trace "--- manual lock respected by cleanup ---"
lockrepo="$(make_repo master)"
make_task "$lockrepo" "locked-by-hand"
lockwt="$(wt_path_for "$lockrepo" "locked-by-hand")"
git -C "$lockrepo" worktree lock --reason "mine" "$lockwt"
wt_run "$lockrepo" cleanup "locked-by-hand" --force
check_not "manual lock: cleanup fails" test "$WT_STATUS" -eq 0
check "manual lock: worktree still present" test -d "$lockwt"
check "manual lock: lock retained" wt_is_locked "$lockrepo" "$lockwt"

# Run from a pane of the task's own window: closing that window SIGHUPs the
# script, so it must be the last step, not one that strands the cleanup.
log_trace "--- cleanup from inside the task's own window ---"
selfrepo="$(make_repo master)"
selfbranch="self-cleanup"
wt_run "$selfrepo" new "$selfbranch"
selfwt="$(wt_path_for "$selfrepo" "$selfbranch")"
selflog="$ROOT_TMP/self-cleanup.log"
selfpane="$(tmux list-panes -t "=$(repo_name "$selfrepo"):$selfbranch" -F '#{pane_id}' | tail -n1)"
tmux send-keys -t "$selfpane" "cd '$selfrepo' && '$WT' cleanup '$selfbranch' --force >'$selflog' 2>&1" Enter
wait_until window_gone "$(repo_name "$selfrepo")" "$selfbranch"
check_not "self-cleanup: window closed" tmux_window_exists "$(repo_name "$selfrepo")" "$selfbranch"
check "self-cleanup: script ran to completion" grep -qF "Cleaned up task '$selfbranch'" "$selflog"
check_not "self-cleanup: worktree removed" test -e "$selfwt"
check_not "self-cleanup: branch removed" git -C "$selfrepo" show-ref --verify --quiet "refs/heads/$selfbranch"
check_not "self-cleanup: base-branch metadata removed" git -C "$selfrepo" config --get "wt.$selfbranch.base"

# ── Backend selection (WT_MULTIPLEXER) ───────────────────────────────────────
log_trace "--- backend selection ---"

# The `list` header names the resolved backend, so it shows which one was
# picked without creating any window. A fake $TMUX (no server behind it) is
# enough: list tolerates an unreachable server.
selrepo="$(make_repo master)"
fake_tmux="$ROOT_TMP/no-such-tmux-socket,1,0"
NO_REX_PATH="$(path_without rex "$ROOT_TMP")"

mux_header() { printf '%s\n' "$WT_OUT" | awk '$1 == "BRANCH" { print $3 }'; }

WT_OUT="$(cd "$selrepo" && TMUX="$fake_tmux" "$WT" list 2>&1)"
assert_eq "auto inside tmux (\$TMUX set): tmux backend" "TMUX" "$(mux_header)"

WT_OUT="$(cd "$selrepo" && "$WT" list 2>&1)"
assert_eq "auto outside any multiplexer, tmux installed: tmux backend" "TMUX" "$(mux_header)"

WT_OUT="$(cd "$selrepo" && TMUX="$fake_tmux" REX_BLOCK="block:test" "$WT" list 2>&1)"
assert_eq "auto with both \$TMUX and \$REX_BLOCK: tmux (innermost) wins" "TMUX" "$(mux_header)"

# Inside Rex (no $TMUX): Rex is selected. No Rex server/binary is reachable
# here, so selection shows up as Rex's own availability error -- not as a
# quiet switch to tmux.
WT_OUT="$(cd "$selrepo" && PATH="$NO_REX_PATH" REX_BLOCK="block:test" "$WT" list 2>&1)"; WT_STATUS=$?
assert_status "auto inside Rex, rex not installed: fails" 1 "$WT_STATUS"
assert_contains "auto inside Rex: Rex backend selected" "Rex backend selected" "$WT_OUT"
assert_not_contains "auto inside Rex: no fallback to tmux" "TMUX" "$WT_OUT"

WT_OUT="$(cd "$selrepo" && TMUX="$fake_tmux" WT_MULTIPLEXER=none "$WT" list 2>&1)"
assert_eq "explicit none overrides \$TMUX" "NONE" "$(mux_header)"
WT_OUT="$(cd "$selrepo" && REX_BLOCK="block:test" WT_MULTIPLEXER=tmux "$WT" list 2>&1)"
assert_eq "explicit tmux overrides \$REX_BLOCK" "TMUX" "$(mux_header)"

WT_OUT="$(cd "$selrepo" && WT_MULTIPLEXER=screen "$WT" new feature/bad-mux 2>&1)"; WT_STATUS=$?
assert_status "invalid WT_MULTIPLEXER: fails" 1 "$WT_STATUS"
assert_contains "invalid WT_MULTIPLEXER: names the value and the choices" \
  "Invalid WT_MULTIPLEXER 'screen' (expected auto, tmux, rex or none)" "$WT_OUT"
check_not "invalid WT_MULTIPLEXER: no branch created" \
  git -C "$selrepo" show-ref --verify --quiet refs/heads/feature/bad-mux

WT_OUT="$(cd "$selrepo" && PATH="$NO_REX_PATH" WT_MULTIPLEXER=rex "$WT" new feature/no-rex 2>&1)"; WT_STATUS=$?
assert_status "explicit rex, not installed: fails" 1 "$WT_STATUS"
assert_contains "explicit rex, not installed: clear error" "'rex' is not installed" "$WT_OUT"
check_not "explicit rex, not installed: no branch created" \
  git -C "$selrepo" show-ref --verify --quiet refs/heads/feature/no-rex
check_not "explicit rex, not installed: no tmux window as a substitute" \
  tmux_window_exists "$(repo_name "$selrepo")" feature/no-rex

NO_TMUX_PATH="$(path_without tmux "$ROOT_TMP")"
WT_OUT="$(cd "$selrepo" && PATH="$NO_TMUX_PATH" WT_MULTIPLEXER=tmux "$WT" list 2>&1)"; WT_STATUS=$?
assert_status "explicit tmux, not installed: fails" 1 "$WT_STATUS"
assert_contains "explicit tmux, not installed: clear error" "'tmux' is not installed" "$WT_OUT"

# ── none backend ─────────────────────────────────────────────────────────────
log_trace "--- none backend ---"

# tmux/rex stubs that fail and leave a marker: none mode must never call them.
NONE_BIN="$ROOT_TMP/none-bin"
NONE_MARK="$ROOT_TMP/none-mux-called"
mkdir -p "$NONE_BIN"
for tool in tmux rex; do
  write_stub "$NONE_BIN/$tool" "echo $tool >>'$NONE_MARK'; exit 99"
done
nonerepo="$(make_repo master)"
nonebranch="feature/no-mux"
none_run() {
  WT_OUT="$(cd "$nonerepo" && PATH="$NONE_BIN:$PATH" TMUX="$fake_tmux" WT_MULTIPLEXER=none "$WT" "$@" 2>&1)"
  WT_STATUS=$?
}
none_run new "$nonebranch"
assert_status "none: new succeeds" 0 "$WT_STATUS"
nonewt="$(wt_path_for "$nonerepo" "$nonebranch")"
check "none: worktree created" test -d "$nonewt"
assert_eq "none: base recorded" "master" "$(git -C "$nonerepo" config --get "wt.$nonebranch.base")"
check "none: worktree locked" wt_is_locked "$nonerepo" "$nonewt"
assert_contains "none: new prints the worktree path" "$nonewt" "$WT_OUT"
none_run open "$nonebranch"
assert_status "none: open succeeds" 0 "$WT_STATUS"
assert_eq "none: open prints only the worktree path" "$nonewt" "$WT_OUT"
none_run list
assert_contains "none: list shows the task with '-' state" "$nonebranch" "$WT_OUT"
echo "work" >"$nonewt/w.txt"
git -C "$nonewt" add w.txt
git -C "$nonewt" commit -q -m work
none_run "done" "$nonebranch"
assert_status "none: done integrates" 0 "$WT_STATUS"
none_run cleanup "$nonebranch"
assert_status "none: cleanup succeeds" 0 "$WT_STATUS"
check_not "none: worktree removed" test -e "$nonewt"
check_not "none: no tmux or rex command was run" test -e "$NONE_MARK"

# ── Template files (WT_TEMPLATE paths) ───────────────────────────────────────
log_trace "--- layout file ---"

# pane_titles <session:window> -- pane titles left to right / top to bottom.
pane_titles() { tmux list-panes -t "$1" -F '#{pane_title}' | tr '\n' ' ' | sed 's/ $//'; }

# Default layout file (cc-docker main pane), with `docker` stubbed so the
# real claude-code-docker.sh started in the pane never reaches a container.
defrepo="$(make_repo master)"
defbranch="feature/default-layout"
WT_OUT="$(cd "$defrepo" && env -u WT_TEMPLATE "$WT" new "$defbranch" -t extended 2>&1)"; WT_STATUS=$?
assert_status "default layout: new succeeds" 0 "$WT_STATUS"
deftarget="$(repo_name "$defrepo"):$defbranch"
assert_eq "default layout: 3 panes" "3" "$(tmux_pane_count "$deftarget")"
assert_eq "extended template: agent (cc-docker) | lazygit over shell" "cc-docker lazygit shell" "$(pane_titles "$deftarget")"
defmain="$(tmux list-panes -t "$deftarget" -F '#{pane_id}' | head -1)"
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  # cc-docker's container launch (stubbed docker) ends with the inner
  # claude command: --name <branch> made it through cc-docker.
  check "default layout: main pane runs cc-docker, claude gets --name <branch>" \
    wait_until_long pane_contains "$defmain" "claude --permission-mode auto --name $defbranch"
fi
assert_eq "default layout: main pane focused" "$defmain" \
  "$(tmux display-message -p -t "$deftarget" '#{pane_id}')"

# A pane added in the layout file -> one more pane, nothing else to change.
LAYOUT_PLUS="$ROOT_TMP/layout-plus.conf"
cat >"$LAYOUT_PLUS" <<'LAYOUT'
# comment and blank lines are ignored

main claude 60 -- claude --name {branch}
side lazygit 2 -- lazygit
side logs 1 focus -- echo LOGS-IN {worktree}
side shell 1 --
LAYOUT
plusrepo="$(make_repo master)"
plusbranch="feature/plus"
WT_OUT="$(cd "$plusrepo" && WT_TEMPLATE="$LAYOUT_PLUS" "$WT" new "$plusbranch" 2>&1)"; WT_STATUS=$?
assert_status "custom layout (+1 pane): new succeeds" 0 "$WT_STATUS"
plustarget="$(repo_name "$plusrepo"):$plusbranch"
assert_eq "custom layout (+1 pane): 4 panes" "4" "$(tmux_pane_count "$plustarget")"
assert_eq "custom layout (+1 pane): panes in file order" "claude lazygit logs shell" "$(pane_titles "$plustarget")"
pluspanes=()
while IFS= read -r pid; do pluspanes+=("$pid"); done < <(tmux list-panes -t "$plustarget" -F '#{pane_id}')
assert_eq "custom layout: 'focus' marker focuses that pane" "${pluspanes[2]}" \
  "$(tmux display-message -p -t "$plustarget" '#{pane_id}')"
pluswt="$(wt_path_for "$plusrepo" "$plusbranch")"
check "custom layout: {worktree} replaced in the pane command" \
  wait_pane_contains "${pluspanes[2]}" "LOGS-IN $pluswt"
plus_w="$(tmux display-message -p -t "$plustarget" '#{window_width}')"
plus_left="$(tmux list-panes -t "$plustarget" -F '#{pane_width}' | head -1)"
plus_pct=$((plus_left * 100 / plus_w))
if [ "$plus_pct" -ge 50 ] && [ "$plus_pct" -le 70 ]; then
  ok "custom layout: main pane width follows its size ($plus_pct%)"
else
  fail "custom layout: main pane width $plus_pct%, expected ~60%"
fi

# No side panes -> one full-width main pane.
LAYOUT_SOLO="$ROOT_TMP/layout-solo.conf"
printf 'main claude 67 -- claude --name {branch}\n' >"$LAYOUT_SOLO"
solorepo="$(make_repo master)"
WT_OUT="$(cd "$solorepo" && WT_TEMPLATE="$LAYOUT_SOLO" "$WT" new feature/solo 2>&1)"; WT_STATUS=$?
assert_status "custom layout (no side panes): new succeeds" 0 "$WT_STATUS"
assert_eq "custom layout (no side panes): 1 pane" "1" "$(tmux_pane_count "$(repo_name "$solorepo"):feature/solo")"

# Broken layout files: clear error naming file and line, before any git change.
badrepo="$(make_repo master)"
bad_layout() {
  local name="$1" expect="$2" file="$ROOT_TMP/bad-$1.conf"
  cat >"$file"
  WT_OUT="$(cd "$badrepo" && WT_TEMPLATE="$file" "$WT" new "feature/bad-$name" 2>&1)"; WT_STATUS=$?
  assert_status "bad layout ($name): new fails" 1 "$WT_STATUS"
  assert_contains "bad layout ($name): useful error" "$expect" "$WT_OUT"
  check_not "bad layout ($name): no branch created" \
    git -C "$badrepo" show-ref --verify --quiet "refs/heads/feature/bad-$name"
}
printf 'side lazygit 1 -- lazygit\n' | bad_layout nomain "no 'main' pane"
printf 'main a 67 -- x\nmain b 50 -- y\n' | bad_layout twomain "bad-twomain.conf:2: more than one 'main'"
printf 'main claude 67 focus -- claude\nside s 1 focus --\n' | bad_layout twofocus "more than one pane is marked 'focus'"
printf 'main claude abc -- claude\n' | bad_layout size "bad-size.conf:1: size must be a positive integer"
printf 'main claude 67 claude --name x\n' | bad_layout nosep "bad-nosep.conf:1: missing ' -- '"
printf 'main claude 120 -- claude\n' | bad_layout pct "width percent"
WT_OUT="$(cd "$badrepo" && WT_TEMPLATE="$ROOT_TMP/no-such-layout.conf" "$WT" new feature/bad-missing 2>&1)"; WT_STATUS=$?
assert_status "missing layout file: new fails" 1 "$WT_STATUS"
assert_contains "missing layout file: names the path" "Layout file not found: $ROOT_TMP/no-such-layout.conf" "$WT_OUT"
check_not "missing layout file: no branch created" \
  git -C "$badrepo" show-ref --verify --quiet refs/heads/feature/bad-missing

# ── wt here (workspace window in the current checkout) ───────────────────────
log_trace "--- wt here ---"

# A layout that shows what {name} and {branch} became.
HERE_LAYOUT="$ROOT_TMP/layout-here.conf"
cat >"$HERE_LAYOUT" <<'LAYOUT'
main claude 67 focus -- echo NAME={name} BRANCH={branch}
side lazygit 1 -- lazygit
side shell 1 --
LAYOUT
hererepo="$(make_repo master)"
heresess="$(repo_name "$hererepo")"
here_run() {
  local dir="$1"
  shift
  WT_OUT="$(cd "$dir" && WT_TEMPLATE="$HERE_LAYOUT" "$WT" here "$@" 2>&1)"
  WT_STATUS=$?
}
git_state_of() {
  printf '%s|%s|%s' "$(git -C "$1" branch --format='%(refname:short)' | sort | tr '\n' ' ')" \
    "$(git -C "$1" worktree list --porcelain | grep -c '^worktree ')" \
    "$(git -C "$1" config --get-regexp '^wt\.' 2>/dev/null | wc -l | tr -d ' ')"
}
here_windows() { tmux list-windows -t "=$heresess" -F '#{window_name}' 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//'; }

before_git="$(git_state_of "$hererepo")"
mkdir -p "$hererepo/sub/dir"
here_run "$hererepo/sub/dir"
assert_status "here: succeeds (from a subdirectory)" 0 "$WT_STATUS"
check "here: window named after the branch in the repo's session" tmux_window_exists "$heresess" master
assert_eq "here: standard layout (3 panes)" "3" "$(tmux_pane_count "$heresess:master")"
real_here="$(cd "$hererepo" && pwd -P)"
here_cwds="$(tmux list-panes -t "$heresess:master" -F '#{pane_current_path}' | while IFS= read -r d; do (cd "$d" && pwd -P); done | sort -u)"
assert_eq "here: every pane starts at the checkout's top level" "$real_here" "$here_cwds"
assert_eq "here: no git change (branches, worktrees, wt.* config)" "$before_git" "$(git_state_of "$hererepo")"
here_main="$(tmux list-panes -t "$heresess:master" -F '#{pane_id}' | head -1)"
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  check "here: {name} and {branch} substituted" wait_pane_contains "$here_main" "NAME=master BRANCH=master"
fi

here_run "$hererepo"
assert_status "here: re-run succeeds" 0 "$WT_STATUS"
assert_contains "here: re-run reports the existing window" "already exists in session" "$WT_OUT"
assert_eq "here: re-run creates nothing" "master" "$(here_windows)"

here_run "$hererepo" --new
assert_status "here --new: succeeds" 0 "$WT_STATUS"
here_run "$hererepo" --new
assert_eq "here --new twice: ~2 and ~3" "master master~2 master~3" "$(here_windows)"
check "here --new: {name} is the suffixed window name" \
  wait_until_long pane_contains "$(tmux list-panes -t "$(tmux list-windows -t "=$heresess" -F '#{window_id} #{window_name}' | awk '$2=="master~2"{print $1}')" -F '#{pane_id}' | head -1)" "NAME=master~2 BRANCH=master"
here_run "$hererepo" --close '~2'
assert_status "here --close ~2: succeeds" 0 "$WT_STATUS"
assert_eq "here --close ~2: closes only that window" "master master~3" "$(here_windows)"
here_run "$hererepo" --new
assert_eq "here --new after closing ~2: reuses ~2" "master master~2 master~3" "$(here_windows)"
here_run "$hererepo" --close
assert_eq "here --close: closes the unsuffixed window only" "master~2 master~3" "$(here_windows)"
here_run "$hererepo" --close
assert_status "here --close with no window: exits 0" 0 "$WT_STATUS"
assert_contains "here --close with no window: says so" "No window 'master'" "$WT_OUT"
assert_eq "here --close with no window: ~N windows untouched (exact-name match)" "master~2 master~3" "$(here_windows)"
assert_eq "here: still no git change" "$before_git" "$(git_state_of "$hererepo")"

wt_run "$hererepo" list
assert_contains "list: 'other windows' section" "Other windows in this repo's session" "$WT_OUT"
assert_contains "list: lists here windows" "master~2" "$WT_OUT"

here_run "$hererepo" --bogus
assert_status "here: unknown option fails" 1 "$WT_STATUS"
assert_contains "here: unknown option shows usage" "Usage:" "$WT_OUT"
here_run "$hererepo" --new --close
assert_status "here: --new with --close fails" 1 "$WT_STATUS"
here_run "$nongit_dir"
assert_status "here: outside a git repo fails" 1 "$WT_STATUS"
assert_contains "here: outside a git repo: error" "Not inside a Git repository" "$WT_OUT"

# Detached HEAD: <repo>@<short commit>.
detrepo="$(make_repo master)"
git -C "$detrepo" checkout -q --detach
det_name="$(repo_name "$detrepo")@$(git -C "$detrepo" rev-parse --short=7 HEAD)"
here_run "$detrepo"
assert_status "here (detached HEAD): succeeds" 0 "$WT_STATUS"
check "here (detached HEAD): window <repo>@<short commit>" tmux_window_exists "$(repo_name "$detrepo")" "$det_name"
here_run "$detrepo" --close
check_not "here --close (detached HEAD): closes it" tmux_window_exists "$(repo_name "$detrepo")" "$det_name"

# Inside a wt task worktree: the task's own window, never a duplicate.
taskrepo="$(make_repo master)"
tasksess="$(repo_name "$taskrepo")"
wt_run "$taskrepo" new feature/here-task
taskwt="$(wt_path_for "$taskrepo" feature/here-task)"
here_run "$taskwt"
assert_status "here in a task worktree: succeeds" 0 "$WT_STATUS"
assert_contains "here in a task worktree: acts on the task window" "already exists in session" "$WT_OUT"
assert_eq "here in a task worktree: no duplicate window" "1" \
  "$(tmux list-windows -t "=$tasksess" -F '#{window_name}' | grep -cxF feature/here-task)"
tmux kill-window -t "$(tmux list-windows -t "=$tasksess" -F '#{window_id} #{window_name}' | awk '$2=="feature/here-task"{print $1}')"
here_run "$taskwt"
assert_status "here in a task worktree, window gone: succeeds" 0 "$WT_STATUS"
check "here in a task worktree, window gone: recreates the task window" tmux_window_exists "$tasksess" feature/here-task
wt_run "$taskrepo" list
assert_not_contains "list: task window not listed as an 'other' window" "Other windows" "$WT_OUT"

here_run "$taskwt" --new
assert_status "here --new in a task worktree: succeeds" 0 "$WT_STATUS"
check "here --new in a task worktree: <task branch>~2" tmux_window_exists "$tasksess" "feature/here-task~2"
here_run "$taskwt" --close '~2'
check_not "here --close ~2 in a task worktree: closes it" tmux_window_exists "$tasksess" "feature/here-task~2"
check "here --close ~2 in a task worktree: task window kept" tmux_window_exists "$tasksess" feature/here-task

# A linked worktree wt doesn't manage: a plain checkout.
git -C "$hererepo" worktree add -q -b manual "$ROOT_TMP/manual-wt" master
here_run "$ROOT_TMP/manual-wt"
assert_status "here in an unmanaged worktree: succeeds" 0 "$WT_STATUS"
check "here in an unmanaged worktree: window for its branch in the repo's session" tmux_window_exists "$heresess" manual
manual_cwd="$(tmux list-panes -t "$heresess:manual" -F '#{pane_current_path}' | head -1)"
assert_eq "here in an unmanaged worktree: panes start in that worktree" \
  "$(cd "$ROOT_TMP/manual-wt" && pwd -P)" "$(cd "$manual_cwd" && pwd -P)"

# Submodule: session named after the submodule; window after its branch (or
# libsub@<short commit> when the submodule is checked out detached).
sub_name="$(git -C "$repo_super/libsub" rev-parse --abbrev-ref HEAD)"
[ "$sub_name" != "HEAD" ] || sub_name="libsub@$(git -C "$repo_super/libsub" rev-parse --short=7 HEAD)"
here_run "$repo_super/libsub"
assert_status "here in a submodule: succeeds" 0 "$WT_STATUS"
check "here in a submodule: window in the submodule's session" tmux_window_exists libsub "$sub_name"

# Missing layout program: like `new`, nothing created.
misrepo="$(make_repo master)"
WT_OUT="$(cd "$misrepo" && PATH="$NO_LAZYGIT_PATH" WT_TEMPLATE="$HERE_LAYOUT" "$WT" here 2>&1)"; WT_STATUS=$?
assert_status "here: missing layout program fails" 1 "$WT_STATUS"
assert_contains "here: missing layout program named" "lazygit" "$WT_OUT"
check_not "here: missing layout program: no window" tmux_session_exists "$(repo_name "$misrepo")"

# --close run from inside the window it closes: deferred to exit.
here_run "$hererepo"
selfhere_log="$ROOT_TMP/self-here.log"
selfhere_pane="$(tmux list-panes -t "$heresess:master" -F '#{pane_id}' | tail -n1)"
tmux send-keys -t "$selfhere_pane" "cd '$hererepo' && '$WT' here --close >'$selfhere_log' 2>&1" Enter
here_master_gone() { ! tmux_window_exists "$heresess" master; }
check "here --close from inside: window closed" wait_until here_master_gone
check "here --close from inside: deferred to exit" grep -qF "Closing tmux window 'master' in session '$heresess' on exit" "$selfhere_log"

# none mode: path only, nothing touched.
WT_OUT="$(cd "$hererepo/sub" && PATH="$NONE_BIN:$PATH" WT_MULTIPLEXER=none "$WT" here 2>&1)"; WT_STATUS=$?
assert_status "here (none): succeeds" 0 "$WT_STATUS"
assert_eq "here (none): prints the checkout path" "$real_here" "$WT_OUT"
WT_OUT="$(cd "$hererepo" && PATH="$NONE_BIN:$PATH" WT_MULTIPLEXER=none "$WT" here --new 2>&1)"
assert_eq "here --new (none): prints the checkout path" "$real_here" "$WT_OUT"
WT_OUT="$(cd "$hererepo" && PATH="$NONE_BIN:$PATH" WT_MULTIPLEXER=none "$WT" here --close 2>&1)"; WT_STATUS=$?
assert_status "here --close (none): no-op" 0 "$WT_STATUS"
check_not "here (none): no tmux or rex command was run" test -e "$NONE_MARK"

# ── Options, templates and agents ────────────────────────────────────────────
log_trace "--- options, templates, agents ---"

# Agent stubs: what the shipped agents run (cc-docker via the docker/curl
# stubs above).
write_stub "$STUB_BIN/codex" "echo \"STUB:codex \$*\""
write_stub "$STUB_BIN/opencode" "echo \"STUB:opencode \$*\""
ta_repo="$(make_repo master)"
ta_sess="$(repo_name "$ta_repo")"
ta_run() { WT_OUT="$(cd "$ta_repo" && env -u WT_TEMPLATE "$WT" "$@" 2>&1)"; WT_STATUS=$?; }
ta_titles() { tmux list-panes -t "$(tmux list-windows -t "=$ta_sess" -F '#{window_id} #{window_name}' | awk -v w="$1" '$2==w{print $1}')" -F '#{pane_title}' | tr '\n' ' ' | sed 's/ $//'; }
ta_main() { tmux list-panes -t "$(tmux list-windows -t "=$ta_sess" -F '#{window_id} #{window_name}' | awk -v w="$1" '$2==w{print $1}')" -F '#{pane_id}' | head -1; }

# Default: bare template, cc-docker agent, recorded.
ta_run new feature/ta-default
assert_status "default template: new succeeds" 0 "$WT_STATUS"
assert_eq "default template is bare: one pane, titled after the agent" "cc-docker" "$(ta_titles feature/ta-default)"
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  check "default agent cc-docker runs in the bare pane" \
    wait_until_long pane_contains "$(ta_main feature/ta-default)" "claude --permission-mode auto --name feature/ta-default"
fi
assert_eq "new records the template" "bare" "$(git -C "$ta_repo" config --get wt.feature/ta-default.template)"
assert_eq "new records the agent" "cc-docker" "$(git -C "$ta_repo" config --get wt.feature/ta-default.agent)"

# Options anywhere after the command; = forms; short forms.
ta_run new -t extended --agent=claude feature/ta-ext
assert_status "options before the branch: succeeds" 0 "$WT_STATUS"
assert_eq "-t extended: agent | lazygit over shell" "claude lazygit shell" "$(ta_titles feature/ta-ext)"
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  check "--agent claude: runs claude --name <branch>" wait_pane_contains "$(ta_main feature/ta-ext)" "STUB:claude --name feature/ta-ext"
fi
ta_run new feature/ta-codex --template=bare -a codex
assert_status "options after the branch: succeeds" 0 "$WT_STATUS"
assert_eq "-a codex: titled codex" "codex" "$(ta_titles feature/ta-codex)"
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  check "-a codex: runs codex" wait_pane_contains "$(ta_main feature/ta-codex)" "STUB:codex"
fi
ta_run new feature/ta-opencode -a opencode
assert_status "-a opencode: succeeds" 0 "$WT_STATUS"
assert_eq "-a opencode: titled opencode" "opencode" "$(ta_titles feature/ta-opencode)"
if skip_unless_linux "pane-content checks need the stub dir to win inside the pane's own login shell"; then
  check "-a opencode: runs opencode" wait_pane_contains "$(ta_main feature/ta-opencode)" "STUB:opencode"
fi
ta_run cleanup feature/ta-opencode --force
ta_run list
assert_contains "list: TEMPLATE and AGENT columns" "TEMPLATE   AGENT" "$WT_OUT"
assert_contains "list: shows a task's template and agent" "extended   claude" "$WT_OUT"

# Recorded values are reused when the window is recreated.
tmux kill-window -t "$(tmux list-windows -t "=$ta_sess" -F '#{window_id} #{window_name}' | awk '$2=="feature/ta-ext"{print $1}')"
ta_run new feature/ta-ext
assert_status "recreate: new succeeds" 0 "$WT_STATUS"
assert_eq "recreate: recorded template and agent reused" "claude lazygit shell" "$(ta_titles feature/ta-ext)"
tmux kill-window -t "$(tmux list-windows -t "=$ta_sess" -F '#{window_id} #{window_name}' | awk '$2=="feature/ta-ext"{print $1}')"
WT_OUT="$(cd "$(wt_path_for "$ta_repo" feature/ta-ext)" && env -u WT_TEMPLATE "$WT" here 2>&1)"
assert_eq "recreate via here in the task worktree: recorded values reused" "claude lazygit shell" "$(ta_titles feature/ta-ext)"
WT_OUT="$(cd "$(wt_path_for "$ta_repo" feature/ta-ext)" && env -u WT_TEMPLATE "$WT" here --new -t bare 2>&1)"
assert_eq "here --new -t bare in a task worktree: that window is bare" "claude" "$(ta_titles feature/ta-ext~2)"
assert_eq "here --new in a task worktree: record unchanged" "extended" "$(git -C "$ta_repo" config --get wt.feature/ta-ext.template)"

# A flag overrides the record and updates it; an env var does too.
tmux kill-window -t "$(tmux list-windows -t "=$ta_sess" -F '#{window_id} #{window_name}' | awk '$2=="feature/ta-ext"{print $1}')"
ta_run new feature/ta-ext -t bare
assert_eq "flag overrides the record" "claude" "$(ta_titles feature/ta-ext)"
assert_eq "flag override is recorded" "bare" "$(git -C "$ta_repo" config --get wt.feature/ta-ext.template)"
WT_OUT="$(cd "$ta_repo" && WT_AGENT=codex "$WT" new feature/ta-ext 2>&1)"
assert_eq "WT_AGENT override is recorded" "codex" "$(git -C "$ta_repo" config --get wt.feature/ta-ext.agent)"

# --template on an existing window: notice, window unchanged.
ta_run new feature/ta-ext -t extended
assert_contains "existing window + --template: notice" "keeps the layout and agent it was created with" "$WT_OUT"
assert_eq "existing window + --template: unchanged" "claude" "$(ta_titles feature/ta-ext)"

# cleanup removes the record.
ta_run cleanup feature/ta-codex --force
check_not "cleanup removes the recorded template" git -C "$ta_repo" config --get wt.feature/ta-codex.template
check_not "cleanup removes the recorded agent" git -C "$ta_repo" config --get wt.feature/ta-codex.agent

# A task without a record (created before templates): '-' in list, defaults used.
make_task "$ta_repo" feature/ta-legacy
ta_run list
assert_contains "list: no record shows '-'" "$(printf '%-24s' feature/ta-legacy)" "$WT_OUT"
if printf '%s\n' "$WT_OUT" | grep -E '^feature/ta-legacy .* -[[:space:]]+-$' >/dev/null; then
  ok "list: '-' for template and agent of a task without a record"
else
  fail "list: expected '-' '-' for feature/ta-legacy. Output: $WT_OUT"
fi

# User templates and agents (XDG_CONFIG_HOME/wt).
mkdir -p "$XDG_CONFIG_HOME/wt/templates"
cat >"$XDG_CONFIG_HOME/wt/templates/duo.conf" <<'LAYOUT'
main {agent} 50 -- {agent}
side notes 1 -- echo NOTES
LAYOUT
cat >"$XDG_CONFIG_HOME/wt/templates/bare.conf" <<'LAYOUT'
main mybare 100 -- {agent}
LAYOUT
printf 'mine -- echo MY-AGENT {name}\nclaude -- echo OVERRIDDEN-CLAUDE\n' >"$XDG_CONFIG_HOME/wt/agents.conf"
ta_run new feature/ta-user -t duo -a mine
assert_status "user template + user agent: succeeds" 0 "$WT_STATUS"
assert_eq "user template adds a new name" "mine notes" "$(ta_titles feature/ta-user)"
check "user agent runs with {name}" wait_pane_contains "$(ta_main feature/ta-user)" "MY-AGENT feature/ta-user"
ta_run new feature/ta-user2
assert_eq "user template overrides a shipped one (bare)" "mybare" "$(ta_titles feature/ta-user2)"
ta_run new feature/ta-user3 -a claude
check "user agent file overrides a shipped agent" wait_pane_contains "$(ta_main feature/ta-user3)" "OVERRIDDEN-CLAUDE"
rm -rf "$XDG_CONFIG_HOME/wt"

# Errors, all before any git change.
ta_bad() {
  local label="$1" expect="$2" br="$3"
  shift 3
  ta_run "$@"
  assert_status "$label: fails" 1 "$WT_STATUS"
  assert_contains "$label: message" "$expect" "$WT_OUT"
  if [ -n "$br" ]; then
    check_not "$label: no branch created" git -C "$ta_repo" show-ref --verify --quiet "refs/heads/$br"
  fi
}
ta_bad "unknown template" "Unknown template 'nope' (--template). Available: bare extended" feature/ta-e1 new feature/ta-e1 -t nope
ta_bad "unknown agent" "Unknown agent 'nope' (--agent). Available: cc-docker claude codex opencode" feature/ta-e2 new feature/ta-e2 -a nope
ta_bad "missing option value" "Option '--template' needs a value" feature/ta-e3 new feature/ta-e3 --template
ta_bad "option not valid for open" "Option '--template' is not valid for 'open'" "" open feature/ta-ext --template bare
ta_bad "option not valid for rebase" "Option '--rex' is not valid for 'rebase'" "" rebase feature/ta-ext --rex
ta_bad "conflicting multiplexer flags" "Conflicting multiplexer options" feature/ta-e4 new feature/ta-e4 --tmux --rex
ta_bad "invalid --mux value" "Invalid multiplexer 'screen' for --mux" feature/ta-e5 new feature/ta-e5 --mux screen
WT_OUT="$(cd "$ta_repo" && PATH="$(path_without codex "$ROOT_TMP")" env -u WT_TEMPLATE "$WT" new feature/ta-e6 -a codex 2>&1)"; WT_STATUS=$?
assert_status "missing agent program: fails" 1 "$WT_STATUS"
assert_contains "missing agent program: named" "codex" "$WT_OUT"
check_not "missing agent program: no branch created" git -C "$ta_repo" show-ref --verify --quiet refs/heads/feature/ta-e6
git -C "$ta_repo" config wt.feature/ta-ext.template gone-template
tmux kill-window -t "$(tmux list-windows -t "=$ta_sess" -F '#{window_id} #{window_name}' | awk '$2=="feature/ta-ext"{print $1}')"
ta_run new feature/ta-ext
assert_status "recorded template that no longer exists: fails" 1 "$WT_STATUS"
assert_contains "recorded template that no longer exists: names it and the override" \
  "Unknown template 'gone-template' (recorded for this task (override with --template))" "$WT_OUT"

# Multiplexer flags override WT_MULTIPLEXER; the same flag twice is fine.
WT_OUT="$(cd "$ta_repo" && WT_MULTIPLEXER=tmux "$WT" list --none --none 2>&1)"
assert_eq "--none overrides WT_MULTIPLEXER=tmux" "NONE" "$(mux_header)"
WT_OUT="$(cd "$ta_repo" && WT_MULTIPLEXER=none "$WT" list --tmux 2>&1)"
assert_eq "--tmux overrides WT_MULTIPLEXER=none" "TMUX" "$(mux_header)"
WT_OUT="$(cd "$ta_repo" && PATH="$NO_REX_PATH" "$WT" new feature/ta-e7 --rex 2>&1)"; WT_STATUS=$?
assert_status "--rex unavailable: fails" 1 "$WT_STATUS"
assert_contains "--rex unavailable: names the flag" "Rex backend selected (--mux rex)" "$WT_OUT"
check_not "--rex unavailable: no branch created" git -C "$ta_repo" show-ref --verify --quiet refs/heads/feature/ta-e7
ta_run cleanup feature/ta-user --force --tmux
assert_status "option after --force: cleanup succeeds" 0 "$WT_STATUS"

# More option and definition edge cases.
WT_OUT="$(cd "$ta_repo" && "$WT" --help 2>&1)"
assert_contains "--help: template option" "-t, --template NAME|PATH" "$WT_OUT"
assert_contains "--help: agent option" "-a, --agent NAME" "$WT_OUT"
assert_contains "--help: multiplexer options" "--tmux | --rex | --none, --mux NAME" "$WT_OUT"
ta_bad "-- ends options (-x taken as the branch, then rejected)" "Not a valid Git branch name: -x" "" new -- -x
ta_run list --mux auto
assert_status "--mux auto accepted" 0 "$WT_STATUS"
mkdir -p "$XDG_CONFIG_HOME/wt/templates"
ta_bad "empty user template dir: only shipped templates listed" "Available: bare extended." feature/ta-e8 new feature/ta-e8 -t nope
printf 'broken line without separator\n' >"$XDG_CONFIG_HOME/wt/agents.conf"
ta_bad "agents.conf line without ' -- '" "agents.conf:1: expected '<name> -- <command>'" feature/ta-e9 new feature/ta-e9
printf 'loop -- {agent} again\n' >"$XDG_CONFIG_HOME/wt/agents.conf"
ta_bad "agent command using {agent}" "agents.conf:1: an agent command can't use {agent}" feature/ta-e10 new feature/ta-e10
rm -rf "$XDG_CONFIG_HOME/wt"
# WT_TEMPLATE beats the record, and is recorded.
WT_OUT="$(cd "$ta_repo" && WT_TEMPLATE=extended "$WT" new feature/ta-default 2>&1)"
assert_eq "WT_TEMPLATE overrides the record and is recorded" "extended" "$(git -C "$ta_repo" config --get wt.feature/ta-default.template)"
# A recorded agent that no longer exists.
git -C "$ta_repo" config wt.feature/ta-default.agent gone-agent
ta_run new feature/ta-default
assert_status "recorded agent that no longer exists: fails" 1 "$WT_STATUS"
assert_contains "recorded agent that no longer exists: names it and the override" \
  "Unknown agent 'gone-agent' (recorded for this task (override with --agent))" "$WT_OUT"

# WT_LAYOUT_FILE still works, with a deprecation notice.
WT_OUT="$(cd "$ta_repo" && env -u WT_TEMPLATE WT_LAYOUT_FILE="$TEST_LAYOUT" "$WT" new feature/ta-compat 2>&1)"; WT_STATUS=$?
assert_status "WT_LAYOUT_FILE compatibility: succeeds" 0 "$WT_STATUS"
assert_contains "WT_LAYOUT_FILE compatibility: deprecation notice" "WT_LAYOUT_FILE is deprecated" "$WT_OUT"
assert_eq "WT_LAYOUT_FILE compatibility: that file's layout" "claude lazygit shell" "$(ta_titles feature/ta-compat)"

# ── Summary ──────────────────────────────────────────────────────────────────
finish_test
