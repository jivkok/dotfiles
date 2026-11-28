#!/usr/bin/env bash
# Rex multiplexer backend for bin/worktrees.sh (wt). Sourced, not run.
#
# Implements the backend interface worktrees.sh dispatches to (rex_require,
# rex_session_name, rex_window_exists, rex_list_windows,
# rex_create_task_window, rex_activate, rex_close_window_if_exists). The Rex
# API work itself lives in rex/wt.lua, run with `rex do`; this file builds its
# JSON input and maps its results onto wt's messages and exit codes.
#
# Every call uses --autostart=false: wt must never start a Rex server as a
# side effect (that would silently create a second, empty multiplexer).
# REX_RUNTIME_DIR / -S select the server as for any rex command; the tests use
# that to run against an isolated server.

REX_WT_LUA="${dotdir}/rex/wt.lua"

# REX_CLIENT is read by wt itself (rex_activate) and handed to rex/wt.lua as
# data; the rex CLI would otherwise also apply it to every call (as -C) and
# fail them all when that client isn't connected.
_rex() { env -u REX_CLIENT rex --autostart=false "$@"; }

# _json_str <s> -- prints <s> as a JSON string literal.
_json_str() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '"%s"' "$s"
}

# _rex_op <json> -- runs rex/wt.lua with <json> as its arguments. Prints its
# output; on failure prints the error (without wt.lua's "error: " prefix) and
# returns non-zero. Callers run it in $(...), so it must not call die itself.
_rex_op() {
  local out rc
  out="$(printf '%s' "$1" | _rex "do" "$REX_WT_LUA" --args - 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    out="${out#error: }"
    printf '%s\n' "${out:-rex do exited with status $rc}"
    return 1
  fi
  [ -z "$out" ] || printf '%s\n' "$out"
}

_rex_session_window_json() {
  printf '{"op":%s,"session":%s,"window":%s}' "$(_json_str "$1")" "$(_json_str "$2")" "$(_json_str "$3")"
}

# rex_reachable -- true when rex is installed and a server answers. Probed at
# most once per run, with a short timeout so a hung server can't stall wt
# (auto selection and the cross-backend checks both ask).
REX_PROBE=""
REX_PROBE_ERROR=""
rex_reachable() {
  if [ -z "$REX_PROBE" ]; then
    REX_PROBE=no
    if ! _has rex; then
      REX_PROBE_ERROR="'rex' is not installed"
    elif REX_PROBE_ERROR="$(_rex --timeout 2s server status 2>&1)"; then
      REX_PROBE=yes
    else
      REX_PROBE_ERROR="no Rex server is reachable: ${REX_PROBE_ERROR##*$'\n'}"
      log_trace "Rex not reachable: $REX_PROBE_ERROR"
    fi
  fi
  [ "$REX_PROBE" = yes ]
}

rex_require() {
  rex_reachable \
    || die "Rex backend selected (${MUX_SOURCE:-WT_MULTIPLEXER=${WT_MULTIPLEXER:-auto}}) but $REX_PROBE_ERROR."
}

# One session per repository. The basename keeps it readable; the hash of the
# canonical repo path keeps two repos that share a basename apart.
rex_session_name() {
  local repo_name="$1" repo_root="$2" hash
  hash="$(printf '%s' "$repo_root" | _sha256_hex)"
  printf '%s-%s\n' "${repo_name//[.:]/_}" "${hash:0:8}"
}

rex_window_exists() {
  local session="$1" window="$2" out
  out="$(_rex_op "$(_rex_session_window_json find "$session" "$window")")" || die "$out"
  [ -n "$out" ]
}

rex_list_windows() {
  _rex_op "$(printf '{"op":"list","session":%s}' "$(_json_str "$1")")" || true
}

# Creates the task window from the shared layout (load_layout). Rex creates a
# window's whole layout atomically, so a failure leaves no partial window;
# should anything after creation fail, the window is closed again so that a
# re-run of 'new' starts clean.
#
# rex_create_task_window <session> <window> <dir> [branch] -- branch fills the
# layout's {branch} (default: the window name).
rex_create_task_window() {
  local session="$1" branch="$2" worktree_path="$3" layout_branch="${4:-$2}"
  local i panes="" sep="" json out
  for i in "${!LAYOUT_TITLE[@]}"; do
    panes+="${sep}$(printf '{"title":%s,"command":%s,"size":%s}' \
      "$(_json_str "$(layout_title "$i")")" \
      "$(_json_str "$(layout_command "$i" "$layout_branch" "$worktree_path" "$branch")")" \
      "${LAYOUT_SIZE[$i]}")"
    sep=","
  done
  json="$(printf '{"op":"create","session":%s,"window":%s,"cwd":%s,"main_pct":%s,"focus":%s,"panes":[%s]}' \
    "$(_json_str "$session")" "$(_json_str "$branch")" "$(_json_str "$worktree_path")" \
    "${LAYOUT_SIZE[0]}" "$((LAYOUT_FOCUS + 1))" "$panes")"
  if ! out="$(_rex_op "$json")"; then
    _rex_op "$(_rex_session_window_json close "$session" "$branch")" >/dev/null 2>&1 || true
    die "Could not create Rex window '$branch' in session '$session': $out"
  fi
}

# Brings the task's window up, like tmux switch-client/attach: makes it the
# active window of its session, then asks the connected Rex app to show it --
# even while the app is looking at another repo's session. The app is the one
# named by REX_CLIENT, else the app showing the caller's session, else the app
# already showing the target session, else the first app connected. Switching
# the app's view needs Remote Control on in the app's settings; without it, or
# without an app, the window is still active in its session for the next look.
rex_activate() {
  local session="$1" window="$2" out json
  out="$(_rex_op "$(_rex_session_window_json focus "$session" "$window")")" || {
    log_warning "Could not focus Rex window '$window': $out"
    return 1
  }
  json="$(printf '{"op":"show","session":%s,"window":%s,"caller_block":%s,"client":%s}' \
    "$(_json_str "$session")" "$(_json_str "$window")" \
    "$(_json_str "${REX_BLOCK:-}")" "$(_json_str "${REX_CLIENT:-}")")"
  out="$(_rex_op "$json")" || out="refused $out"
  case "$out" in
    shown) log_info "Showing Rex window '$window' (session '$session') in the Rex app." ;;
    noclient) log_info "Focused Rex window '$window' in session '$session' (no Rex app connected to switch)." ;;
    missing) log_warning "Focused Rex window '$window' in session '$session'; REX_CLIENT '${REX_CLIENT:-}' is not a connected Rex client, so no app was switched." ;;
    *)
      log_warning "Focused Rex window '$window' in session '$session', but the Rex app did not switch to it: ${out#refused }"
      log_warning "Switching the app's view needs Remote Control on in the Rex app (Settings > Rex Server); or open session '$session' there."
      ;;
  esac
}

# Closes the task's window. If this script runs in one of its blocks, closing
# it now would end the script mid-command: close it on successful exit
# instead (on failure the window stays, with the error on screen).
rex_close_window_if_exists() {
  local session="$1" window="$2" out json
  json="$(printf '{"op":"close","session":%s,"window":%s,"self_block":%s}' \
    "$(_json_str "$session")" "$(_json_str "$window")" "$(_json_str "${REX_BLOCK:-}")")"
  out="$(_rex_op "$json")" || die "Could not close Rex window '$window': $out"
  case "$out" in
    closed) log_info "Closed Rex window '$window' in session '$session'." ;;
    deferred)
      REX_DEFERRED_SESSION="$session"
      REX_DEFERRED_WINDOW="$window"
      trap run_deferred_closes EXIT
      log_info "Closing Rex window '$window' in session '$session' on exit."
      ;;
  esac
}

# Run by run_deferred_closes (worktrees.sh) on successful exit.
rex_close_deferred_window() {
  _rex_op "$(_rex_session_window_json close "$REX_DEFERRED_SESSION" "$REX_DEFERRED_WINDOW")" >/dev/null 2>&1 || true
}
