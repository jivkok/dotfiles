#!/usr/bin/env bash
# Git worktree task helper with tmux and Rex workspaces.
#
# Gives each concurrent dev/Claude Code task its own branch, its own Git
# worktree, and its own terminal workspace (a window built from a template --
# the agent alone, or the agent with lazygit and a shell), so several
# tasks can be worked on side by side without stepping on each other's
# checkout.
#
# Usage:
#   worktrees.sh new <branch>
#   worktrees.sh list
#   worktrees.sh open <branch>
#   worktrees.sh here [--new | --close [~N]]
#   worktrees.sh rebase <branch>   (alias: fi)
#   worktrees.sh done <branch>     (alias: ri)
#   worktrees.sh cleanup <branch> [--force]
#
# WORKTREES_DIR (default: $HOME/worktrees) controls where worktrees are
# created: $WORKTREES_DIR/<repo>/<branch>.
#
# The base branch each task was created from is recorded Git-natively as
# git config key wt.<branch>.base in the repo's local config (not in a
# tracked file), and is used by rebase/done/cleanup instead of assuming
# main/master.
#
# WT_MULTIPLEXER (default: auto) picks the workspace backend:
#   auto  tmux inside tmux ($TMUX), else Rex inside a Rex terminal
#         ($REX_BLOCK), else Rex if a Rex server is reachable, else tmux if
#         installed, else none (Rex before tmux: tmux is installed
#         everywhere, Rex only on purpose)
#   tmux | rex  that backend; an error (never another backend) if it is
#         unavailable
#   none  worktrees only: no windows are created, focused or closed
# Git worktree and workspace lifecycles are separate: closing a window never
# touches the worktree, and `new` recreates a missing window. With both tmux
# and Rex available, new/open/here warn about the task's window in the other
# one, and done/cleanup/here --close close it in both.
#
# `here` opens a workspace window in the current checkout (no branch or
# worktree): see cmd_here.
#
# Window templates (wt-templates/, format in wt-templates/README) and agents
# (wt-agents.conf) are chosen with --template/-t and --agent/-a, or
# WT_TEMPLATE / WT_AGENT; `new` records both per task (git config
# wt.<branch>.template / .agent) and reuses them when the window is
# recreated. Defaults: template bare, agent cc-docker. --tmux/--rex/--none
# (--mux NAME) override WT_MULTIPLEXER for one command.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
dotdir="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
source "${dotdir}/setup/setup_functions.sh"

# abs_physical_path <path>  — absolute path with symlinks resolved, like
# `realpath -m`: a relative path is taken relative to the current directory,
# and components that don't exist yet are appended to the resolved existing
# ancestor. Portable (macOS has no GNU realpath by default).
abs_physical_path() {
  local p="$1" rest=""
  [[ "$p" == "~" ]] && p="$HOME"
  # shellcheck disable=SC2088  # intentional: matching a literal leading "~"
  # in $p's value (e.g. from WORKTREES_DIR="~/worktrees"), not expanding one.
  [[ "$p" == "~/"* ]] && p="$HOME/${p:2}"
  [[ "$p" == /* ]] || p="$PWD/$p"
  # Strip trailing slashes (but keep a bare "/" as-is): otherwise the next
  # line's `${p##*/}` greedily matches through a trailing slash to an empty
  # basename, and the real last component is lost.
  while [[ "$p" == */ && "$p" != "/" ]]; do
    p="${p%/}"
  done
  while [ ! -d "$p" ]; do
    rest="/${p##*/}${rest}"
    p="$(dirname -- "$p")"
  done
  printf '%s%s\n' "$(cd -P -- "$p" && pwd -P)" "$rest"
}

# Canonicalized once, so every path built from it is absolute and matches the
# (symlink-resolved) paths `git worktree list` reports -- whether it was given
# as a relative path, or through a symlinked $HOME / ~/worktrees / macOS /var.
WORKTREES_DIR="$(abs_physical_path "${WORKTREES_DIR:-$HOME/worktrees}")"

# ── Small helpers ────────────────────────────────────────────────────────────

die() {
  log_error "$*"
  exit 1
}

# Portable SHA-256 of stdin, hex only (sha256sum on Linux, shasum on macOS).
_sha256_hex() {
  local sum
  if _has sha256sum; then sum="$(sha256sum)"; else sum="$(shasum -a 256)"; fi
  printf '%s\n' "${sum%% *}"
}

usage() {
  cat <<'EOF'
Usage: worktrees.sh <command> [args] [options]

Commands:
  new <branch>                Create a task branch, worktree, and workspace window (idempotent: completes a partially set-up task)
  list                        List worktrees managed for the current repo
  open <branch>               Switch to a task's workspace window (prints the worktree path with WT_MULTIPLEXER=none)
  here [--new | --close [~N]] Open a workspace window in the current checkout (window only: no branch or worktree)
  rebase <branch>             Rebase a task onto its recorded base branch
  fi <branch>                 Alias for rebase
  done <branch>               Integrate a task into its recorded base branch
  ri <branch>                 Alias for done
  cleanup <branch> [--force]  Remove a completed task's local resources

Options (anywhere after the command; `--` ends options):
  --tmux | --rex | --none, --mux NAME
                   multiplexer for this command (over WT_MULTIPLEXER):
                   new, open, here, list, done/ri, cleanup
  -t, --template NAME|PATH
                   window template (bare, extended, or your own): new, here
  -a, --agent NAME agent in the template's {agent} pane (cc-docker, claude,
                   codex, opencode, or your own): new, here
  The template and agent apply when a window is created; `new` records them
  for the task, and they are reused when its window is recreated.

Environment:
  WT_MULTIPLEXER   auto (default) | tmux | rex | none -- workspace backend; auto:
                   inside tmux -> tmux, inside Rex -> Rex, Rex server reachable -> Rex,
                   tmux installed -> tmux, else none
  WT_TEMPLATE      default template (default: bare)
  WT_AGENT         default agent (default: cc-docker)
  WT_LAYOUT_FILE   deprecated: a template file path (use WT_TEMPLATE)
  WORKTREES_DIR    where worktrees are created (default: ~/worktrees)

Templates: wt-templates/ next to this script, and ~/.config/wt/templates/
Agents:    wt-agents.conf next to this script, and ~/.config/wt/agents.conf
EOF
}

require_git_repo() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "Not inside a Git repository."
}

# Canonical repo root: the main working tree, resolved the same way whether
# invoked from the main checkout or a linked worktree. `git worktree list`
# always lists the main working tree first -- unlike "the parent of the git
# dir", this is also right for submodules (git dir .git/modules/<name>) and
# --separate-git-dir repos.
get_repo_root() {
  git worktree list --porcelain | sed -n '1s/^worktree //p'
}

# Sets the caller's repo_root, repo_name and session for the current repo.
# (Callers declare them `local`; bash's dynamic scoping fills those in.)
load_repo_ctx() {
  require_git_repo
  repo_root="$(get_repo_root)"
  repo_name="$(basename -- "$repo_root")"
  session="$(mux_session_name "$repo_name" "$repo_root")"
}

# Validates <branch> and sets the caller's repo_root, repo_name, session and
# wt_path ($WORKTREES_DIR/<repo>/<branch>).
load_task_ctx() {
  local branch="$1"
  load_repo_ctx
  validate_branch_format "$branch"
  wt_path="$WORKTREES_DIR/$repo_name/$branch"
}

validate_branch_format() {
  local branch="$1"
  [ -n "$branch" ] || die "Branch name is required."
  [ "${#branch}" -le 80 ] || die "Branch name exceeds 80 characters: $branch"
  [[ "$branch" =~ ^[A-Za-z0-9_/-]+$ ]] || die "Branch name contains invalid characters (allowed: a-z A-Z 0-9 - _ /): $branch"
  # The branch is also the tmux window name, and tmux resolves a digits-only
  # window target (session:2) as a window *index* before a name.
  [[ ! "$branch" =~ ^[0-9]+$ ]] || die "Branch name cannot be only digits (it would be read as a tmux window index): $branch"
  git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "Not a valid Git branch name: $branch"
}

# Checks what 'new' needs before it changes anything: git, the backend's own
# binary, and the program each layout pane runs (the first word of its
# command) -- so the list follows the layout instead of being hard-coded.
check_dependencies() {
  local missing=() cmd i
  _has git || missing+=(git)
  if [ "$MUX" != "none" ]; then
    _has "$MUX" || missing+=("$MUX")
    load_layout
    for i in "${!LAYOUT_CMD[@]}"; do
      cmd="$(layout_program "$i")"
      [ -n "$cmd" ] || continue
      if [[ "$cmd" == */* ]]; then
        [ -x "$cmd" ] || missing+=("$cmd")
      else
        _has "$cmd" || missing+=("$cmd")
      fi
    done
  fi
  if [ "${#missing[@]}" -gt 0 ]; then
    # `[*]` joins with IFS's first character; do it in a subshell with IFS
    # set to a plain space, rather than depending on the script's own IFS.
    die "Missing required command(s): $(IFS=' '; printf '%s' "${missing[*]}"). Install them before running 'new'."
  fi
}

branch_exists() {
  local repo_root="$1" branch="$2"
  git -C "$repo_root" show-ref --verify --quiet "refs/heads/$branch"
}

# ── Base-branch metadata (Git-native: git config, not a tracked file) ────────

set_base_branch() {
  local repo_root="$1" branch="$2" base="$3"
  git -C "$repo_root" config "wt.$branch.base" "$base"
}

get_base_branch() {
  local repo_root="$1" branch="$2"
  git -C "$repo_root" config --get "wt.$branch.base" 2>/dev/null
}

remove_base_branch() {
  local repo_root="$1" branch="$2"
  git -C "$repo_root" config --remove-section "wt.$branch" >/dev/null 2>&1 || true
}

# Resolves and validates a task's recorded base branch, or dies with a clear
# message. Prints the base branch name on stdout -- callers capture this with
# `$(...)`, so die's own message is redirected to stderr here; otherwise it
# would be swallowed into the capture instead of reaching the terminal.
get_base_branch_or_die() {
  local repo_root="$1" branch="$2" base
  base="$(get_base_branch "$repo_root" "$branch")" || true
  [ -n "$base" ] || die "No recorded base branch for '$branch' (it may not have been created with 'new')." >&2
  branch_exists "$repo_root" "$base" || die "Recorded base branch '$base' for '$branch' no longer exists." >&2
  printf '%s\n' "$base"
}

require_worktree_exists() {
  local path="$1" branch="$2"
  [ -d "$path" ] || die "No worktree found for branch '$branch' (expected at $path). Run 'new $branch' first."
}

is_dirty() {
  [ -n "$(git -C "$1" status --porcelain)" ]
}

require_clean_worktree() {
  local path="$1" label="$2"
  ! is_dirty "$path" || die "$label has uncommitted changes: $path"
}

# Prints "<path>\t<branch>" for every worktree of the repo that has a branch
# checked out (parsed from `git worktree list --porcelain`).
worktree_entries() {
  local repo_root="$1" line path="" branch=""
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) path="${line#worktree }" ;;
      "branch "*) branch="${line#branch refs/heads/}" ;;
      "")
        if [ -n "$path" ] && [ -n "$branch" ]; then printf '%s\t%s\n' "$path" "$branch"; fi
        path=""
        branch=""
        ;;
    esac
  done < <(git -C "$repo_root" worktree list --porcelain; printf '\n')
}

# Prints the path of the linked (or main) worktree that currently has
# <branch> checked out, or nothing (exit 1) if none does.
find_worktree_for_branch() {
  local repo_root="$1" branch="$2" path b
  while IFS=$'\t' read -r path b; do
    if [ "$b" = "$branch" ]; then
      printf '%s\n' "$path"
      return 0
    fi
  done < <(worktree_entries "$repo_root")
  return 1
}

# Task worktrees live outside the repo, so a container or VM that sees only
# the repo (e.g. claude-code-docker.sh in the main repo without `worktrees:
# true`) finds their
# directories missing and `git worktree prune` would drop their metadata. A
# lock makes prune/gc skip them; `new` locks, `cleanup` unlocks first.
#
# is_worktree_locked <repo_root> <path> [reason] -- with a reason, true only
# for a lock carrying exactly that reason (i.e. one we placed).
is_worktree_locked() {
  local repo_root="$1" path="$2" want="${3:-}"
  git -C "$repo_root" worktree list --porcelain \
    | awk -v p="$path" -v w="$want" '
        $1 == "worktree" { cur = substr($0, 10) }
        $1 == "locked" && cur == p { if (w == "" || substr($0, 8) == w) found = 1 }
        END { exit !found }'
}

# Our lock's reason embeds the worktree's own path, not just a generic
# phrase, so a lock placed by hand would have to coincidentally reuse this
# exact path-specific string (not just a guessable constant) to be mistaken
# for ours.
_wt_lock_reason() {
  printf 'managed by worktrees.sh: %s' "$1"
}

# Idempotent: a no-op when the worktree is already locked.
lock_worktree() {
  local repo_root="$1" path="$2"
  is_worktree_locked "$repo_root" "$path" && return 0
  git -C "$repo_root" worktree lock --reason "$(_wt_lock_reason "$path")" -- "$path"
}

# Idempotent: a no-op unless the worktree carries our lock -- a lock placed by
# hand (different reason) is left alone, so removing it still fails loudly.
unlock_worktree() {
  local repo_root="$1" path="$2"
  is_worktree_locked "$repo_root" "$path" "$(_wt_lock_reason "$path")" || return 0
  git -C "$repo_root" worktree unlock -- "$path"
}

# Removes now-empty directories from $dir upward, stopping once $boundary
# itself would be reached (the boundary, e.g. $WORKTREES_DIR/<repo>, is
# always left in place even if empty).
prune_empty_parent_dirs() {
  local dir="$1" boundary="$2"
  while [[ "$dir" == "$boundary"/* ]]; do
    rmdir -- "$dir" 2>/dev/null || break
    dir="$(dirname -- "$dir")"
  done
}

# ── Window templates and agents ──────────────────────────────────────────────

# Template: the window's layout (bin/wt-templates/<name>.conf, or a user one
# in $WT_CONFIG_DIR/templates/). Agent: what a template's {agent} runs
# (bin/wt-agents.conf, plus $WT_CONFIG_DIR/agents.conf). Both are chosen by
# flag, then env var, then -- for a task whose window is being recreated --
# the value recorded for it at `new`, then the default.
WT_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/wt"
DEFAULT_TEMPLATE=bare
DEFAULT_AGENT=cc-docker
OPT_TEMPLATE=""
OPT_AGENT=""
TEMPLATE_NAME="" # what gets recorded: a name, or a path
TEMPLATE_FILE=""
AGENT_NAME=""
AGENT_CMD=""

# available_templates -- every template name, shipped and user, once each.
available_templates() {
  local f
  for f in "$SCRIPT_DIR"/wt-templates/*.conf "$WT_CONFIG_DIR"/templates/*.conf; do
    [ -f "$f" ] && basename -- "$f" .conf
  done | sort -u | tr '\n' ' ' | sed 's/ $//'
}

# resolve_template <recorded> -- sets TEMPLATE_NAME / TEMPLATE_FILE.
resolve_template() {
  local recorded="${1:-}" value source
  if [ -n "$OPT_TEMPLATE" ]; then
    value="$OPT_TEMPLATE" source="--template"
  elif [ -n "${WT_TEMPLATE:-}" ]; then
    value="$WT_TEMPLATE" source="WT_TEMPLATE"
  elif [ -n "${WT_LAYOUT_FILE:-}" ]; then
    log_info "WT_LAYOUT_FILE is deprecated; use WT_TEMPLATE=$WT_LAYOUT_FILE (a template name or file path)."
    value="$WT_LAYOUT_FILE" source="WT_LAYOUT_FILE"
  elif [ -n "$recorded" ]; then
    value="$recorded" source="recorded for this task (override with --template)"
  else
    value="$DEFAULT_TEMPLATE" source="default"
  fi
  TEMPLATE_NAME="$value"
  if [[ "$value" == */* ]]; then
    [ -f "$value" ] || die "Layout file not found: $value"
    TEMPLATE_FILE="$value"
  elif [ -f "$WT_CONFIG_DIR/templates/$value.conf" ]; then
    TEMPLATE_FILE="$WT_CONFIG_DIR/templates/$value.conf"
  elif [ -f "$SCRIPT_DIR/wt-templates/$value.conf" ]; then
    TEMPLATE_FILE="$SCRIPT_DIR/wt-templates/$value.conf"
  else
    die "Unknown template '$value' ($source). Available: $(available_templates)."
  fi
}

# load_agents -- the agent definitions as "name<TAB>command" lines: shipped
# first, then the user's (later lines win by name).
load_agents() {
  local file line n name cmd
  for file in "$SCRIPT_DIR/wt-agents.conf" "$WT_CONFIG_DIR/agents.conf"; do
    [ -f "$file" ] || continue
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
      n=$((n + 1))
      line="${line%$'\r'}"
      [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
      [[ "$line" == *" -- "* ]] || die "$file:$n: expected '<name> -- <command>'."
      name="${line%% -- *}"
      name="${name//[[:space:]]/}"
      cmd="${line#* -- }"
      cmd="${cmd#"${cmd%%[![:space:]]*}"}"
      cmd="${cmd%"${cmd##*[![:space:]]}"}"
      [[ "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || die "$file:$n: invalid agent name '$name' (allowed: A-Z a-z 0-9 . _ -)."
      [ -n "$cmd" ] || die "$file:$n: agent '$name' has no command."
      [[ "$cmd" != *"{agent}"* ]] || die "$file:$n: an agent command can't use {agent}."
      printf '%s\t%s\n' "$name" "$cmd"
    done <"$file"
  done
}

# resolve_agent <recorded> -- sets AGENT_NAME / AGENT_CMD.
resolve_agent() {
  local recorded="${1:-}" value source defs found=""
  if [ -n "$OPT_AGENT" ]; then
    value="$OPT_AGENT" source="--agent"
  elif [ -n "${WT_AGENT:-}" ]; then
    value="$WT_AGENT" source="WT_AGENT"
  elif [ -n "$recorded" ]; then
    value="$recorded" source="recorded for this task (override with --agent)"
  else
    value="$DEFAULT_AGENT" source="default"
  fi
  # load_agents dies inside $(...): show its error instead of swallowing it.
  defs="$(load_agents)" || { printf '%s\n' "$defs"; exit 1; }
  local name cmd
  while IFS=$'\t' read -r name cmd; do
    [ "$name" = "$value" ] && found="$cmd"
  done <<<"$defs"
  [ -n "$found" ] || die "Unknown agent '$value' ($source). Available: $(printf '%s\n' "$defs" | cut -f1 | sort -u | tr '\n' ' ' | sed 's/ $//')."
  AGENT_NAME="$value"
  AGENT_CMD="$found"
}

# resolve_window_config [recorded-template] [recorded-agent] -- picks the
# template and agent for the window about to be created, and loads the
# template.
resolve_window_config() {
  resolve_template "${1:-}"
  resolve_agent "${2:-}"
  load_layout
}

# Per-task record (git config, next to wt.<branch>.base).
get_task_setting() { git -C "$1" config --get "wt.$2.$3" 2>/dev/null || true; }
record_window_config() {
  git -C "$1" config "wt.$2.template" "$TEMPLATE_NAME"
  git -C "$1" config "wt.$2.agent" "$AGENT_NAME"
}

# load_layout -- parses $TEMPLATE_FILE into LAYOUT_TITLE / LAYOUT_SIZE /
# LAYOUT_CMD (index 0 = the main pane, then the side panes top to bottom) and
# LAYOUT_FOCUS (index of the pane focused after creation). Dies with the file
# and line number on any error. Parsed once per run.
LAYOUT_LOADED=0
load_layout() {
  [ "$LAYOUT_LOADED" -eq 0 ] || return 0
  [ -n "$TEMPLATE_FILE" ] || resolve_template ""
  local file="$TEMPLATE_FILE"
  [ -f "$file" ] || die "Layout file not found: $file"
  local line head cmd kind title size flag n=0 main_seen=0 focus=-1 main_line=0
  local -a fields side_titles=() side_sizes=() side_cmds=()
  local main_title="" main_size="" main_cmd="" main_focus=0 side_focus=-1
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    if [[ "$line" == *" -- "* ]]; then
      head="${line%% -- *}"
      cmd="${line#* -- }"
    elif [[ "$line" =~ [[:space:]]--[[:space:]]*$ ]]; then
      head="${line%--*}"
      cmd=""
    else
      die "$file:$n: missing ' -- ' before the pane command (use a bare trailing '--' for a plain shell)."
    fi
    # Trim the command; the script's IFS is newline/tab, so split on spaces
    # explicitly.
    cmd="${cmd#"${cmd%%[![:space:]]*}"}"
    cmd="${cmd%"${cmd##*[![:space:]]}"}"
    IFS=$' \t' read -r -a fields <<<"$head"
    if [ "${#fields[@]}" -lt 3 ] || [ "${#fields[@]}" -gt 4 ]; then
      die "$file:$n: expected '<main|side> <title> <size> [focus] -- <command>'."
    fi
    kind="${fields[0]}" title="${fields[1]}" size="${fields[2]}" flag="${fields[3]:-}"
    [[ "$title" =~ ^[A-Za-z0-9_.-]+$ ]] || [ "$title" = "{agent}" ] \
      || die "$file:$n: invalid pane title '$title' (allowed: A-Z a-z 0-9 . _ -, or {agent})."
    [[ "$size" =~ ^[1-9][0-9]*$ ]] || die "$file:$n: size must be a positive integer, got '$size'."
    case "$flag" in
      "") ;;
      focus)
        [ "$focus" -eq -1 ] || die "$file:$n: more than one pane is marked 'focus'."
        focus=$n
        ;;
      *) die "$file:$n: unknown flag '$flag' (expected 'focus')." ;;
    esac
    case "$kind" in
      main)
        [ "$main_seen" -eq 0 ] || die "$file:$n: more than one 'main' pane."
        [ "$size" -le 100 ] || die "$file:$n: main pane size is a width percent (1-100), got '$size'."
        main_seen=1 main_line=$n main_title="$title" main_size="$size" main_cmd="$cmd"
        [ "$flag" = "focus" ] && main_focus=1
        ;;
      side)
        [ "$flag" = "focus" ] && side_focus="${#side_titles[@]}"
        side_titles+=("$title") side_sizes+=("$size") side_cmds+=("$cmd")
        ;;
      *) die "$file:$n: pane kind must be 'main' or 'side', got '$kind'." ;;
    esac
  done <"$file"
  [ "$main_seen" -eq 1 ] || die "$file: no 'main' pane defined."
  if [ "$main_size" -eq 100 ] && [ "${#side_titles[@]}" -gt 0 ]; then
    die "$file:$main_line: main pane size is a width percent (1-99 with side panes), got '100'."
  fi
  LAYOUT_TITLE=("$main_title" ${side_titles[@]+"${side_titles[@]}"})
  LAYOUT_SIZE=("$main_size" ${side_sizes[@]+"${side_sizes[@]}"})
  LAYOUT_CMD=("$main_cmd" ${side_cmds[@]+"${side_cmds[@]}"})
  LAYOUT_FOCUS=0
  [ "$main_focus" -eq 1 ] || [ "$side_focus" -lt 0 ] || LAYOUT_FOCUS=$((side_focus + 1))
  LAYOUT_LOADED=1
}

# _layout_raw_command <index> -- the pane's command with {agent} expanded
# (still with its other placeholders).
_layout_raw_command() {
  local cmd="${LAYOUT_CMD[$1]}"
  if [[ "$cmd" == *"{agent}"* ]]; then
    [ -n "$AGENT_CMD" ] || resolve_agent ""
    cmd="${cmd//\{agent\}/$AGENT_CMD}"
  fi
  printf '%s\n' "$cmd"
}

# layout_title <index> -- the pane's title ({agent} -> the agent's name).
layout_title() {
  local title="${LAYOUT_TITLE[$1]}"
  if [ "$title" = "{agent}" ]; then
    [ -n "$AGENT_NAME" ] || resolve_agent ""
    title="$AGENT_NAME"
  fi
  printf '%s\n' "$title"
}

# layout_command <index> <branch> <worktree> [name] -- the pane's command
# with {agent} expanded and the other placeholders replaced by shell-quoted
# values. {name} is the window name (default: the branch); it differs for
# `wt here --new` windows (<branch>~N) and on a detached HEAD.
layout_command() {
  local cmd
  cmd="$(_layout_raw_command "$1")"
  cmd="${cmd//\{name\}/$(printf '%q' "${4:-$2}")}"
  cmd="${cmd//\{branch\}/$(printf '%q' "$2")}"
  cmd="${cmd//\{worktree\}/$(printf '%q' "$3")}"
  cmd="${cmd//\{dotdir\}/$(printf '%q' "$dotdir")}"
  printf '%s\n' "$cmd"
}

# layout_program <index> -- the executable a pane runs (the command's first
# word, {agent} and {dotdir} resolved), or nothing for a plain shell pane.
layout_program() {
  local cmd first
  cmd="$(_layout_raw_command "$1")"
  [ -n "$cmd" ] || return 0
  first="${cmd%%[[:space:]]*}"
  printf '%s\n' "${first//\{dotdir\}/$dotdir}"
}

# ── Multiplexer backend selection ────────────────────────────────────────────

# Commands that never touch a workspace (rebase) don't resolve a backend and
# work with none.
MUX=none

# Sets MUX (tmux | rex | none) from WT_MULTIPLEXER and checks that the chosen
# backend is usable. An explicitly chosen backend that isn't usable is an
# error -- never a silent switch to another one.
#
# auto, in order: inside tmux -> tmux; inside a Rex terminal -> Rex; a Rex
# server reachable -> Rex; tmux installed -> tmux; else none. Rex comes before
# tmux outside any multiplexer because the dotfiles install tmux everywhere,
# while Rex is installed by hand: an installed, running Rex means "use Rex".
OPT_MUX=""
resolve_multiplexer() {
  local want="${WT_MULTIPLEXER:-auto}"
  MUX_SOURCE="WT_MULTIPLEXER=$want"
  if [ -n "$OPT_MUX" ]; then
    want="$OPT_MUX"
    MUX_SOURCE="--mux $want"
    case "$want" in
      auto | tmux | rex | none) ;;
      *) die "Invalid multiplexer '$want' for --mux (expected auto, tmux, rex or none)." ;;
    esac
  fi
  case "$want" in
    auto)
      if [ -n "${TMUX:-}" ]; then
        MUX=tmux
      elif [ -n "${REX_BLOCK:-}" ]; then
        MUX=rex
      elif rex_reachable; then
        MUX=rex
      elif _has tmux; then
        MUX=tmux
      else
        MUX=none
      fi
      ;;
    tmux | rex | none) MUX="$want" ;;
    *) die "Invalid WT_MULTIPLEXER '$want' (expected auto, tmux, rex or none)." ;;
  esac
  "${MUX}_require"
}

# backend_label [backend] -- display name (default: the selected backend).
backend_label() {
  case "${1:-$MUX}" in
    tmux) printf 'tmux' ;;
    rex) printf 'Rex' ;;
    none) printf 'none' ;;
  esac
}
mux_label() { backend_label "$MUX"; }

# backend_available <backend> -- usable right now: tmux installed; Rex
# installed with a server reachable (probed once per run). Used for the
# cross-backend checks; `none` is never "available".
backend_available() {
  case "$1" in
    tmux) _has tmux ;;
    rex) rex_reachable ;;
    *) return 1 ;;
  esac
}

# Prints the available backends other than the selected one (none when the
# selected backend is `none`: that mode touches no multiplexer at all).
other_backends() {
  [ "$MUX" != "none" ] || return 0
  local b
  for b in tmux rex; do
    [ "$b" != "$MUX" ] && backend_available "$b" && printf '%s\n' "$b"
  done
  return 0
}

# Prints every available backend, tmux first (the selected one always is).
available_backends() {
  [ "$MUX" != "none" ] || return 0
  local b
  for b in tmux rex; do
    if [ "$b" = "$MUX" ] || backend_available "$b"; then printf '%s\n' "$b"; fi
  done
}

# backend_session <backend> -- that backend's session name for this repo
# (needs repo_name/repo_root from load_repo_ctx).
backend_session() { "${1}_session_name" "$repo_name" "$repo_root"; }

# warn_other_backends <window> -- warns when another available backend also
# has this window: two Claude sessions may be editing one checkout. Never
# touches that window.
warn_other_backends() {
  local window="$1" b s
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    s="$(backend_session "$b")"
    if "${b}_window_exists" "$s" "$window"; then
      log_warning "'$window' also has a $(backend_label "$b") window (session '$s'): two Claude sessions may be editing this worktree."
    fi
  done < <(other_backends)
}

# close_window_everywhere <window> -- closes the window in the selected
# backend and in every other available one (immediately there; the selected
# backend defers when this script runs inside the window).
close_window_everywhere() {
  local window="$1" b
  mux_close_window_if_exists "$session" "$window"
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    "${b}_close_window_if_exists" "$(backend_session "$b")" "$window"
  done < <(other_backends)
}

# Deferred closes (a window that holds this script's own pane/block) run here
# on successful exit. Rex first: closing a Rex window ends at most a tmux
# client running in it, while closing a tmux window ends this script.
DEFERRED_WINDOW=""
# shellcheck disable=SC2034  # set and read by worktrees-rex.sh
REX_DEFERRED_SESSION=""
REX_DEFERRED_WINDOW=""
run_deferred_closes() {
  local rc=$?
  [ "$rc" -eq 0 ] || return 0
  [ -z "$REX_DEFERRED_WINDOW" ] || rex_close_deferred_window
  [ -z "$DEFERRED_WINDOW" ] || tmux kill-window -t "$DEFERRED_WINDOW"
}

# Backend interface: each operation dispatches to <backend>_<operation>.
mux_session_name() { "${MUX}_session_name" "$@"; }
mux_window_exists() { "${MUX}_window_exists" "$@"; }
mux_list_windows() { "${MUX}_list_windows" "$@"; }
mux_create_task_window() { "${MUX}_create_task_window" "$@"; }
mux_activate() { "${MUX}_activate" "$@"; }
mux_close_window_if_exists() { "${MUX}_close_window_if_exists" "$@"; }

# ── none backend (worktrees only) ────────────────────────────────────────────

none_require() { :; }
none_session_name() { printf '\n'; }
none_window_exists() { return 1; }
none_list_windows() { :; }
none_create_task_window() { :; }
none_activate() { :; }
none_close_window_if_exists() { :; }

# ── tmux backend ─────────────────────────────────────────────────────────────

tmux_require() {
  _has tmux || die "tmux backend selected (${MUX_SOURCE:-WT_MULTIPLEXER=${WT_MULTIPLEXER:-auto}}) but 'tmux' is not installed."
}

# tmux session names cannot contain '.' or ':' (format-string separators).
tmux_session_name() {
  printf '%s\n' "${1//[.:]/_}"
}

# tmux_window_id <session> <window> -- the window's ID (@N) by exact name, or
# nothing. Everything after the lookup targets the ID: a plain name target
# falls back to prefix matching (feature/x would hit feature/x~2).
tmux_window_id() {
  local session="$1" window="$2"
  # No session (or no server) means no window -- not an error.
  { tmux list-windows -t "=$session" -F '#{window_id}'$'\t''#{window_name}' 2>/dev/null || true; } \
    | awk -F '\t' -v w="$window" '$2 == w { print $1; exit }'
}

tmux_window_exists() {
  [ -n "$(tmux_window_id "$1" "$2")" ]
}

tmux_list_windows() {
  tmux list-windows -t "=$1" -F '#{window_name}' 2>/dev/null || true
}

# Closes the window, stopping every pane's process. If this script is running
# in one of those panes, killing the window now would SIGHUP it mid-command:
# stop the other panes now and close the window once the script exits
# successfully (on failure this pane stays, with the error on screen).
tmux_close_window_if_exists() {
  local session="$1" window="$2" wid
  wid="$(tmux_window_id "$session" "$window")"
  [ -n "$wid" ] || return 0
  if [ -n "${TMUX_PANE:-}" ] \
    && tmux list-panes -t "$wid" -F '#{pane_id}' | grep -xF "$TMUX_PANE" >/dev/null; then
    tmux kill-pane -a -t "$TMUX_PANE"
    DEFERRED_WINDOW="$wid"
    trap run_deferred_closes EXIT
    log_info "Closing tmux window '$window' in session '$session' on exit."
    return 0
  fi
  tmux kill-window -t "$wid"
  log_info "Closed tmux window '$window' in session '$session'."
}

# split_pane <-h|-v> <target-pane> <percent> <dir>  — split <percent> of the
# target pane's width (-h) or height (-v) off into a new pane starting in
# <dir>; prints the new pane's id.
#
# Uses `-l <computed-cells>` (queried from the actual current pane size)
# rather than `-p <percent>`: `-p` requires a client to have attached to the
# session at least once, and fails with "size missing" otherwise -- always
# true right after `new-session`/`new-window` for a brand-new task.
split_pane() {
  local direction="$1" target="$2" pct="$3" dir="$4" dimension=height size
  [ "$direction" = "-h" ] && dimension=width
  size="$(tmux display-message -p -t "$target" "#{pane_${dimension}}")"
  size=$((size * pct / 100))
  [ "$size" -ge 1 ] || size=1
  tmux split-window "$direction" -l "$size" -P -F '#{pane_id}' -t "$target" -c "$dir"
}

# Creates the task's tmux window from the shared layout (load_layout): one
# session per repo, one window per task, the main pane on the left and the
# side panes stacked on the right. All panes start in the task worktree.
#
# Panes are targeted by pane-id (%N, from `-P -F '#{pane_id}'`) rather than
# by index (.0/.1/...): a user tmux.conf may set pane-base-index to 1, which
# would make `.0` targets fail.
#
# tmux_create_task_window <session> <window> <dir> [branch] -- branch fills
# the layout's {branch} (default: the window name).
tmux_create_task_window() {
  local session="$1" branch="$2" worktree_path="$3" layout_branch="${4:-$2}"
  local -a panes=()
  local i n="${#LAYOUT_TITLE[@]}" rest prev_rest cmd

  if tmux has-session -t "=$session" 2>/dev/null; then
    panes[0]="$(tmux new-window -P -F '#{pane_id}' -t "${session}:" -n "$branch" -c "$worktree_path")"
  else
    panes[0]="$(tmux new-session -d -P -F '#{pane_id}' -s "$session" -n "$branch" -c "$worktree_path")"
  fi

  if [ "$n" -gt 1 ]; then
    panes[1]="$(split_pane -h "${panes[0]}" $((100 - LAYOUT_SIZE[0])) "$worktree_path")"
    # Each split takes, from the pane above it, the share of the remaining
    # height that belongs to the panes from here down.
    prev_rest=0
    for ((i = 1; i < n; i++)); do prev_rest=$((prev_rest + LAYOUT_SIZE[i])); done
    for ((i = 2; i < n; i++)); do
      rest=$((prev_rest - LAYOUT_SIZE[i - 1]))
      panes[i]="$(split_pane -v "${panes[i - 1]}" $((rest * 100 / prev_rest)) "$worktree_path")"
      prev_rest=$rest
    done
  fi

  # Pane titles are the layout's labels; stop each pane's shell prompt
  # (title escape sequences) from overwriting them.
  for i in "${!panes[@]}"; do
    tmux set-option -p -t "${panes[i]}" allow-set-title off 2>/dev/null || true
    tmux select-pane -t "${panes[i]}" -T "$(layout_title "$i")" 2>/dev/null || true
  done
  for i in "${!panes[@]}"; do
    cmd="$(layout_command "$i" "$layout_branch" "$worktree_path" "$branch")"
    [ -z "$cmd" ] || tmux send-keys -t "${panes[i]}" "$cmd" Enter
  done

  tmux select-pane -t "${panes[LAYOUT_FOCUS]}"
}

# Attaches (outside tmux) or switches (inside tmux) to a task's window.
# Best-effort outside a real terminal: never blocks/hangs, just reports.
tmux_activate() {
  local session="$1" window="$2" wid
  wid="$(tmux_window_id "$session" "$window")"
  [ -n "$wid" ] || return 1
  if [ -n "${TMUX:-}" ]; then
    tmux switch-client -t "$wid"
  elif [ -t 0 ] && [ -t 1 ]; then
    tmux select-window -t "$wid" && tmux attach-session -t "=$session"
  else
    log_warning "Not attached to a terminal; skipping auto-attach. Run 'open $window' to attach."
  fi
}

# ── Rex backend (worktrees-rex.sh) ───────────────────────────────────────────

# shellcheck source=worktrees-rex.sh
source "${SCRIPT_DIR}/worktrees-rex.sh"

# ── Commands ──────────────────────────────────────────────────────────────────

# Idempotent: each step (branch, base record, worktree, workspace session,
# workspace window) is skipped when it already exists, so re-running 'new'
# after a partial failure -- or after the window was closed by hand --
# completes the task setup instead of erroring out.
cmd_new() {
  local branch="$1"
  local repo_root repo_name session wt_path base current checked_out_at
  load_task_ctx "$branch"
  # Template and agent: flag, env var, this task's record (a re-run, or
  # recreating its window), default.
  resolve_window_config "$(get_task_setting "$repo_root" "$branch" template)" \
    "$(get_task_setting "$repo_root" "$branch" agent)"
  check_dependencies

  current="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  [ "$current" != "HEAD" ] || current=""

  # Forget worktrees whose directories were deleted by hand, so they can be
  # re-added. Ours are locked (see lock_worktree), which prune skips, so
  # unlock this task's own if its directory is gone; other tasks' stay put.
  [ -d "$wt_path" ] || unlock_worktree "$repo_root" "$wt_path"
  git -C "$repo_root" worktree prune

  # Base branch record (kept if already recorded)
  base="$(get_base_branch "$repo_root" "$branch")" || true
  if [ -z "$base" ]; then
    [ -n "$current" ] || die "Could not determine the current branch (detached HEAD?); check out a branch first."
    base="$current"
  fi

  # Branch + worktree
  checked_out_at="$(find_worktree_for_branch "$repo_root" "$branch")" || true
  if [ -n "$checked_out_at" ]; then
    [ "$(abs_physical_path "$checked_out_at")" = "$wt_path" ] \
      || die "Branch '$branch' is already checked out at $checked_out_at (expected $wt_path)."
    log_info "Branch '$branch' already exists; reusing it."
    log_info "Worktree already exists: $wt_path"
  else
    [ ! -e "$wt_path" ] || die "Worktree path already exists but is not a worktree of '$branch': $wt_path"
    mkdir -p -- "$(dirname -- "$wt_path")"
    if branch_exists "$repo_root" "$branch"; then
      log_info "Branch '$branch' already exists; reusing it."
      log_info "Creating worktree for existing branch '$branch' ..."
      git -C "$repo_root" worktree add "$wt_path" "$branch"
    else
      log_info "Creating branch '$branch' from '$base' ..."
      git -C "$repo_root" worktree add -b "$branch" "$wt_path" "$base"
    fi
  fi
  set_base_branch "$repo_root" "$branch" "$base"
  record_window_config "$repo_root" "$branch"
  lock_worktree "$repo_root" "$wt_path"

  if [ "$MUX" = "none" ]; then
    log_info "Worktree ready (WT_MULTIPLEXER=none: no workspace window): $wt_path"
    printf '%s\n' "$wt_path"
    return 0
  fi

  ensure_window "$branch" "$wt_path" "$branch"
}

# ensure_window <name> <dir> <branch> -- the workspace window <name> in this
# repo's session: warns if another backend has it too, creates it (layout,
# panes in <dir>, {branch} = <branch>) unless it exists, then brings it up.
# Needs session/repo_name/repo_root (load_repo_ctx) and a backend other
# than none.
ensure_window() {
  local name="$1" dir="$2" branch="$3" label
  label="$(mux_label)"
  warn_other_backends "$name"
  if mux_window_exists "$session" "$name"; then
    log_info "$label window '$name' already exists in session '$session'."
    if [ -n "$OPT_TEMPLATE$OPT_AGENT" ]; then
      log_info "It keeps the layout and agent it was created with: --template/--agent apply when a window is created (close it and run this again, or use 'here --new')."
    fi
  else
    log_info "Creating $label window '$name' in session '$session' ..."
    mux_create_task_window "$session" "$name" "$dir" "$branch"
  fi

  mux_activate "$session" "$name" || log_warning "Could not attach/switch to the window; run 'open' (or 'here') again to attach."
}

cmd_list() {
  local repo_root repo_name session base_dir path branch key value b
  load_repo_ctx
  base_dir="$WORKTREES_DIR/$repo_name"

  # One state column per available backend (just the selected one when the
  # other isn't available, i.e. the classic single column).
  local -a backends=()
  local -A windows=()
  if [ "$MUX" = "none" ]; then
    backends=(none)
  else
    while IFS= read -r b; do [ -n "$b" ] && backends+=("$b"); done < <(available_backends)
  fi
  # Fetched once, not per task: open windows and recorded base branches.
  for b in "${backends[@]}"; do
    [ "$b" = "none" ] || windows[$b]=$'\n'"$("${b}_list_windows" "$(backend_session "$b")")"$'\n'
  done
  local -A bases=()
  while IFS=' ' read -r key value; do
    key="${key#wt.}"
    bases[${key%.base}]="$value"
  done < <(git -C "$repo_root" config --get-regexp '^wt\..*\.base$' 2>/dev/null || true)

  local header
  header="$(printf '%-24s %-10s ' "BRANCH" "BASE")"
  for b in "${backends[@]}"; do header+="$(printf '%-10s ' "$(printf '%s' "$b" | tr '[:lower:]' '[:upper:]')")"; done
  printf '%s%-8s %-6s %-10s %s\n' "$header" "GIT" "AHEAD" "TEMPLATE" "AGENT"

  local -A task_windows=()
  while IFS=$'\t' read -r path branch; do
    [[ "$path" == "$base_dir"/* ]] || continue
    task_windows[$branch]=1
    local base="${bases[$branch]:--}" git_state=clean ahead="-" row state
    row="$(printf '%-24s %-10s ' "$branch" "$base")"
    for b in "${backends[@]}"; do
      state=stopped
      if [ "$b" = "none" ]; then
        state="-"
      elif [[ "${windows[$b]}" == *$'\n'"$branch"$'\n'* ]]; then
        state=running
      fi
      row+="$(printf '%-10s ' "$state")"
    done
    is_dirty "$path" && git_state="dirty"
    if [ "$base" != "-" ] && branch_exists "$repo_root" "$base"; then
      ahead="$(git -C "$repo_root" rev-list --count "$base..$branch" 2>/dev/null || printf '?')"
    fi
    local template agent
    template="$(get_task_setting "$repo_root" "$branch" template)"
    agent="$(get_task_setting "$repo_root" "$branch" agent)"
    # A template given as a path is shown by its file name.
    [[ "$template" != */* ]] || template="$(basename -- "$template" .conf)"
    printf '%s%-8s %-6s %-10s %s\n' "$row" "$git_state" "$ahead" "${template:--}" "${agent:--}"
  done < <(worktree_entries "$repo_root")

  # Every other window in this repo's session(s): `wt here` windows, and any
  # opened by hand.
  [ "$MUX" != "none" ] || return 0
  local others="" w
  for b in "${backends[@]}"; do
    while IFS= read -r w; do
      if [ -z "$w" ] || [ -n "${task_windows[$w]:-}" ]; then continue; fi
      others+="$(printf '%-24s %-10s %s' "$w" "$(backend_label "$b")" "running")"$'\n'
    done <<<"${windows[$b]}"
  done
  if [ -n "$others" ]; then
    printf '\nOther windows in this repo'"'"'s session:\n'
    printf '%-24s %-10s %s\n' "WINDOW" "BACKEND" "STATE"
    printf '%s' "$others"
  fi
}

cmd_open() {
  local branch="$1" repo_root repo_name session wt_path
  load_task_ctx "$branch"

  require_worktree_exists "$wt_path" "$branch"
  if [ "$MUX" = "none" ]; then
    printf '%s\n' "$wt_path"
    return 0
  fi
  mux_window_exists "$session" "$branch" \
    || die "No $(mux_label) window for task '$branch'. Run 'new $branch' to recreate it."

  warn_other_backends "$branch"
  mux_activate "$session" "$branch"
}

# wt here [--new | --close [~N]] -- a workspace window in the current
# checkout: no branch, worktree or wt.* record is created or changed. The
# window lives in this repo's session, named after the current branch
# (<repo>@<short commit> on a detached HEAD); --new adds <name>~N (lowest
# free N >= 2). Inside a wt task worktree that name is the task's own
# window, so `here` there acts like `open` (or `new`, if the window is gone).
cmd_here() {
  local mode=open suffix="" repo_root repo_name session top branch name
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --new)
        [ "$mode" = open ] || die "Usage: worktrees.sh here [--new | --close [~N]]"
        mode=new
        ;;
      --close)
        [ "$mode" = open ] || die "Usage: worktrees.sh here [--new | --close [~N]]"
        mode=close
        if [[ "${2:-}" =~ ^~[0-9]+$ ]]; then
          suffix="$2"
          shift
        fi
        ;;
      *)
        usage >&2
        die "Unknown option for 'here': $1"
        ;;
    esac
    shift
  done

  load_repo_ctx
  top="$(abs_physical_path "$(git rev-parse --show-toplevel)")"
  branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
    branch="${repo_name}@$(git rev-parse --short=7 HEAD)"
  fi

  if [ "$MUX" = "none" ]; then
    [ "$mode" = close ] || printf '%s\n' "$top"
    return 0
  fi

  # Inside a wt task worktree, the task's recorded template and agent are the
  # fallback (they're not changed: only `new` records).
  local rec_template="" rec_agent=""
  if [ "$mode" != close ] && [ "$top" = "$WORKTREES_DIR/$repo_name/$branch" ] \
    && [ -n "$(get_base_branch "$repo_root" "$branch")" ]; then
    rec_template="$(get_task_setting "$repo_root" "$branch" template)"
    rec_agent="$(get_task_setting "$repo_root" "$branch" agent)"
  fi
  [ "$mode" = close ] || resolve_window_config "$rec_template" "$rec_agent"

  case "$mode" in
    close)
      name="${branch}${suffix}"
      if ! window_in_any_backend "$name"; then
        log_info "No window '$name' in this repo's session."
        return 0
      fi
      close_window_everywhere "$name"
      ;;
    new)
      check_dependencies
      local n=2
      while mux_window_exists "$session" "${branch}~${n}"; do n=$((n + 1)); done
      ensure_window "${branch}~${n}" "$top" "$branch"
      ;;
    open)
      check_dependencies
      ensure_window "$branch" "$top" "$branch"
      ;;
  esac
}

# window_in_any_backend <window> -- true if the selected or another available
# backend has it.
window_in_any_backend() {
  local window="$1" b
  mux_window_exists "$session" "$window" && return 0
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    "${b}_window_exists" "$(backend_session "$b")" "$window" && return 0
  done < <(other_backends)
  return 1
}

cmd_rebase() {
  local branch="$1" repo_root repo_name session wt_path base
  load_task_ctx "$branch"

  require_worktree_exists "$wt_path" "$branch"
  base="$(get_base_branch_or_die "$repo_root" "$branch")"
  require_clean_worktree "$wt_path" "Task worktree for '$branch'"

  log_info "Rebasing '$branch' onto '$base' ..."
  if git -C "$wt_path" rebase "$base"; then
    log_info "Rebase of '$branch' onto '$base' complete."
  else
    log_error "Rebase conflict while rebasing '$branch' onto '$base'."
    log_error "Resolve conflicts in $wt_path, then run: git -C \"$wt_path\" rebase --continue"
    log_error "(or: git -C \"$wt_path\" rebase --abort to cancel)"
    exit 1
  fi
}

cmd_done() {
  local branch="$1" repo_root repo_name session wt_path base base_wt
  load_task_ctx "$branch"

  require_worktree_exists "$wt_path" "$branch"
  require_clean_worktree "$wt_path" "Task worktree for '$branch'"
  base="$(get_base_branch_or_die "$repo_root" "$branch")"

  base_wt="$(find_worktree_for_branch "$repo_root" "$base")" || true
  [ -n "$base_wt" ] || die "Base branch '$base' is not checked out in any worktree; check it out before running 'done'."
  require_clean_worktree "$base_wt" "Base branch worktree ('$base')"

  log_info "Rebasing '$branch' onto '$base' before integration ..."
  if ! git -C "$wt_path" rebase "$base"; then
    log_error "Rebase conflict while rebasing '$branch' onto '$base'; integration aborted."
    log_error "Resolve conflicts in $wt_path, then re-run 'done $branch'."
    exit 1
  fi

  log_info "Fast-forward merging '$branch' into '$base' ..."
  if ! git -C "$base_wt" merge --ff-only "$branch"; then
    log_error "Fast-forward merge of '$branch' into '$base' failed; task worktree and branch are preserved."
    exit 1
  fi

  close_window_everywhere "$branch"

  log_info "Integrated '$branch' into '$base'. Worktree/branch preserved; run 'cleanup $branch' when ready."
  # TODO: support creating/pushing a pull request instead of a direct local merge.
}

cmd_cleanup() {
  local branch="$1" force="$2" repo_root repo_name session wt_path
  local base dirty ahead unmerged=0 base_exists=0 verify_failed=0
  load_task_ctx "$branch"

  require_worktree_exists "$wt_path" "$branch"

  dirty="$(git -C "$wt_path" status --porcelain)"
  base="$(get_base_branch "$repo_root" "$branch")" || true

  if [ -n "$base" ] && branch_exists "$repo_root" "$base"; then
    base_exists=1
    if ahead="$(git -C "$repo_root" rev-list --count "$base..$branch" 2>/dev/null)"; then
      [ "$ahead" -gt 0 ] && unmerged=1
    else
      # rev-list failed: merged status is unknown, not "0 commits ahead" --
      # treat it like the no-valid-base case below (refuse without --force).
      unmerged=1
      verify_failed=1
    fi
  else
    unmerged=1
  fi

  if [ "$force" != "1" ]; then
    [ -z "$dirty" ] || die "Worktree for '$branch' has uncommitted changes. Commit/stash them, or re-run with --force to discard."
    if [ "$unmerged" -eq 1 ]; then
      if [ "$verify_failed" -eq 1 ]; then
        die "Could not verify '$branch' is fully merged ('git rev-list' failed). Re-run with --force to discard."
      elif [ "$base_exists" -eq 1 ]; then
        die "Branch '$branch' has commits not yet integrated into '$base'. Run 'done $branch' first, or re-run with --force to discard."
      else
        die "Could not verify '$branch' is fully merged (no recorded/valid base branch). Re-run with --force to discard."
      fi
    fi
  elif [ -n "$dirty" ] || [ "$unmerged" -eq 1 ]; then
    log_warning "--force: discarding task '$branch' (uncommitted-changes=$([ -n "$dirty" ] && echo yes || echo no), unmerged=$([ "$unmerged" -eq 1 ] && echo yes || echo no))."
  fi

  log_info "Removing worktree $wt_path ..."
  local remove_args=()
  [ "$force" = "1" ] && remove_args=(--force)
  # A locked worktree can't be removed (even with --force), so unlock first,
  # and restore the lock if the removal fails and the worktree stays.
  unlock_worktree "$repo_root" "$wt_path"
  if ! git -C "$repo_root" worktree remove "${remove_args[@]+"${remove_args[@]}"}" -- "$wt_path"; then
    lock_worktree "$repo_root" "$wt_path"
    die "Could not remove worktree $wt_path."
  fi

  # Only close the workspace window(s) once the worktree is actually gone --
  # closing first would destroy the task's panes even on a failed removal
  # above, which leaves the worktree/branch (correctly) in place. Every
  # available backend: a window left in the other one would keep running in
  # a deleted directory.
  close_window_everywhere "$branch"

  # -D (not -d): our own base-relative merge check above already gates this;
  # git's built-in -d safety check compares against the current HEAD of the
  # invoking repo, which is not necessarily the recorded base branch.
  git -C "$repo_root" branch -D "$branch"
  remove_base_branch "$repo_root" "$branch"
  prune_empty_parent_dirs "$(dirname -- "$wt_path")" "$WORKTREES_DIR/$repo_name"

  log_info "Cleaned up task '$branch'."
}

# ── Dispatch ──────────────────────────────────────────────────────────────────

# parse_options <cmd> <args...> -- takes the options shared by several
# commands (multiplexer, template, agent) out of the arguments, wherever they
# are, sets OPT_MUX / OPT_TEMPLATE / OPT_AGENT, and leaves the rest, in order,
# in ARGS. `--` ends option parsing. An option the command doesn't take is an
# error, reported before any git change.
ARGS=()
parse_options() {
  local cmd="$1" a value opt
  shift
  local mux_ok=0 window_ok=0
  case "$cmd" in
    new | here) mux_ok=1 window_ok=1 ;;
    open | list | done | ri | cleanup) mux_ok=1 ;;
  esac
  while [ "$#" -gt 0 ]; do
    a="$1"
    shift
    opt="" value=""
    case "$a" in
      --)
        ARGS+=("$@")
        return 0
        ;;
      --tmux | --rex | --none) opt="--mux" value="${a#--}" ;;
      --mux=* | --template=* | --agent=*) opt="${a%%=*}" value="${a#*=}" ;;
      --mux | --template | -t | --agent | -a)
        opt="$a"
        [ "$opt" = "-t" ] && opt="--template"
        [ "$opt" = "-a" ] && opt="--agent"
        if [ "$#" -eq 0 ] || [[ "$1" == -* ]]; then
          die "Option '$a' needs a value."
        fi
        value="$1"
        shift
        ;;
      *)
        ARGS+=("$a")
        continue
        ;;
    esac
    [ -n "$value" ] || die "Option '$a' needs a value."
    case "$opt" in
      --mux)
        [ "$mux_ok" -eq 1 ] || die "Option '$a' is not valid for '$cmd'."
        if [ -n "$OPT_MUX" ] && [ "$OPT_MUX" != "$value" ]; then
          die "Conflicting multiplexer options: '$OPT_MUX' and '$value'."
        fi
        OPT_MUX="$value"
        ;;
      --template)
        [ "$window_ok" -eq 1 ] || die "Option '$a' is not valid for '$cmd'."
        OPT_TEMPLATE="$value"
        ;;
      --agent)
        [ "$window_ok" -eq 1 ] || die "Option '$a' is not valid for '$cmd'."
        OPT_AGENT="$value"
        ;;
    esac
  done
}

main() {
  [ "$#" -ge 1 ] || { usage >&2; exit 1; }
  local cmd="$1"
  shift

  case "$cmd" in
    -h | --help | help) usage; return 0 ;;
  esac
  parse_options "$cmd" "$@"
  set -- ${ARGS[@]+"${ARGS[@]}"}

  case "$cmd" in
    new | open | rebase | fi | done | ri | cleanup)
      [ "$#" -ge 1 ] || die "Usage: worktrees.sh $cmd <branch>$([ "$cmd" = cleanup ] && echo ' [--force]')"
      ;;
  esac

  # Workspace backend: resolved (and checked) up front, before any git change.
  case "$cmd" in
    new | list | open | here | done | ri | cleanup) resolve_multiplexer ;;
  esac

  case "$cmd" in
    new) cmd_new "$1" ;;
    list) cmd_list ;;
    open) cmd_open "$1" ;;
    here) cmd_here "$@" ;;
    rebase | fi) cmd_rebase "$1" ;;
    done | ri) cmd_done "$1" ;;
    cleanup)
      local force=0
      [ "${2:-}" = "--force" ] && force=1
      cmd_cleanup "$1" "$force"
      ;;
    *)
      usage >&2
      die "Unknown command: $cmd"
      ;;
  esac
}

main "$@"
