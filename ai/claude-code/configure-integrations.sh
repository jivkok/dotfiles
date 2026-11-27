#!/usr/bin/env bash
# Container-side setup for the cc-docker context integrations (Context Mode,
# CodeGraph) and the one-time RTK migration; see docs/cc-docker-integrations.md.
# Installed in the image as /usr/local/bin/cc-configure-integrations and run
# by entrypoint.sh on every container start, before `claude` is exec'd.
#
# Usage:
#   cc-configure-integrations            migrate persisted config, then print
#                                        the extra `claude` arguments (one per
#                                        line) that load the enabled
#                                        integrations
#   cc-configure-integrations codegraph-init <dir>
#                                        create or refresh <dir>'s CodeGraph
#                                        index (the entrypoint runs this in the
#                                        background)
#
# Environment:
#   CC_CONTEXT_MODE=1|0   load Context Mode (default 1)
#   CC_CODEGRAPH=1|0      load CodeGraph and auto-index the workspace (default 1)
#   CC_INTEGRATIONS_DIR   plugin dirs (default /opt/cc-integrations)
#
# Integrations are loaded per session (`claude --plugin-dir`), never written
# into the persisted ~/.claude, so disabling one leaves nothing behind. Every
# failure here only warns: this must never stop claude from starting, so the
# script always exits 0.
set -uo pipefail

INTEGRATIONS_DIR="${CC_INTEGRATIONS_DIR:-/opt/cc-integrations}"
CLAUDE_DIR="${HOME}/.claude"

_warn() { echo "cc-integrations: $*" >&2; }

# _enabled <value>: anything but an explicit off value counts as enabled.
_enabled() {
  case "${1:-1}" in
    0 | false | no | off) return 1 ;;
    *) return 0 ;;
  esac
}

# _write_if_changed <file> <new content file>: rewrites <file> in place (same
# inode and mode - it may be a bind mount) only when the content differs.
# (Plain bash comparison, trailing newlines included: no cmp/diffutils needed.)
_write_if_changed() {
  [ "$(cat "$1" 2>/dev/null; echo .)" = "$(cat "$2"; echo .)" ] || cat "$2" >"$1"
}

# ── RTK migration ─────────────────────────────────────────────────────────────
# Images up to BUILD 5 ran `rtk init -g`, which left a Bash PreToolUse hook
# (`rtk hook claude`) in settings.json and an `@RTK.md` include in CLAUDE.md;
# the entrypoint seeded both into the host-persisted ~/.claude once, so they
# outlive the image. Removes exactly those; every other hook, key and line
# stays. (RTK's own statistics lived in the image's unpersisted
# ~/.local/share/rtk, so there is nothing persisted to keep.)
migrate_rtk() {
  local settings="${CLAUDE_DIR}/settings.json" claude_md="${CLAUDE_DIR}/CLAUDE.md" tmp
  if [ -f "$settings" ]; then
    tmp="$(mktemp)"
    # shellcheck disable=SC2016  # jq program, not shell
    if jq '
      if (.hooks | type) == "object" then
        .hooks |= with_entries(
          .value |= (
            if type == "array" then
              map(if (.hooks | type) == "array"
                  then .hooks |= map(select((.command // "" | test("\\brtk\\b")) | not))
                  else . end)
              | map(select((.hooks | type) != "array" or (.hooks | length) > 0))
            else . end)
        )
        | .hooks |= with_entries(select((.value | type) != "array" or (.value | length) > 0))
      else . end' "$settings" >"$tmp" 2>/dev/null; then
      # Only rewrite on a real change, so an untouched file keeps its formatting.
      if [ "$(jq -cS . "$settings")" != "$(jq -cS . "$tmp")" ]; then
        _write_if_changed "$settings" "$tmp"
        _warn "removed the RTK hook from ${settings}."
      fi
    else
      _warn "${settings} is not valid JSON; left untouched (RTK migration skipped)."
    fi
    rm -f "$tmp"
  fi
  if [ -f "$claude_md" ] && grep -qxE '[[:space:]]*@RTK\.md[[:space:]]*' "$claude_md"; then
    tmp="$(mktemp)"
    grep -vxE '[[:space:]]*@RTK\.md[[:space:]]*' "$claude_md" >"$tmp"
    _write_if_changed "$claude_md" "$tmp"
    rm -f "$tmp"
  fi
  rm -f "${CLAUDE_DIR}/RTK.md" "${CLAUDE_DIR}/hooks/rtk-rewrite.sh"
}

# ── Integration availability ─────────────────────────────────────────────────
# A plugin is only loaded when its runtime actually works, so a broken or
# missing install degrades to plain Claude Code instead of failing hooks and
# MCP servers on every tool call.
_context_mode_ok() {
  [ -f "${INTEGRATIONS_DIR}/context-mode/.claude-plugin/plugin.json" ] &&
    command -v node >/dev/null 2>&1 &&
    context-mode --version >/dev/null 2>&1
}

_codegraph_ok() {
  [ -f "${INTEGRATIONS_DIR}/codegraph/.claude-plugin/plugin.json" ] &&
    codegraph --version >/dev/null 2>&1
}

claude_args() {
  if _enabled "${CC_CONTEXT_MODE:-1}"; then
    if _context_mode_ok; then
      printf '%s\n' --plugin-dir "${INTEGRATIONS_DIR}/context-mode"
    else
      _warn "Context Mode is enabled but not usable (context-mode/node missing or broken); starting without it."
    fi
  fi
  if _enabled "${CC_CODEGRAPH:-1}"; then
    if _codegraph_ok; then
      printf '%s\n' --plugin-dir "${INTEGRATIONS_DIR}/codegraph"
    else
      _warn "CodeGraph is enabled but not usable (codegraph missing or broken); starting without it."
    fi
  fi
}

# ── CodeGraph workspace index ────────────────────────────────────────────────
# Indexes live in each working tree's own .codegraph/ (CodeGraph's native
# location), so repositories and worktrees never share one. Only git working
# trees are auto-indexed (never $HOME or /). Policy: no index -> `init`; stale
# extractor or unfinished build -> full `index`; otherwise incremental `sync`
# (catches edits/branch switches made while no container was running; the MCP
# server's watcher handles changes during a session).
codegraph_init() {
  local dir="${1:-}" top common status log
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  dir="$(cd "$dir" && pwd -P)"
  [ "$dir" != "/" ] && [ "$dir" != "$(cd "$HOME" 2>/dev/null && pwd -P)" ] || return 0
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 0
  [ "$top" = "$dir" ] || return 0
  _codegraph_ok || return 0

  # .codegraph/ ships its own "ignore everything" .gitignore, which still
  # leaves the directory itself showing as untracked; hide it locally
  # (never via a tracked .gitignore). Common dir: shared by all worktrees.
  if common="$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" &&
    [ -d "$common" ]; then
    mkdir -p "${common}/info" 2>/dev/null
    if ! grep -qxF '.codegraph/' "${common}/info/exclude" 2>/dev/null; then
      echo '.codegraph/' >>"${common}/info/exclude" 2>/dev/null ||
        _warn "couldn't add .codegraph/ to ${common}/info/exclude."
    fi
  fi

  mkdir -p "${dir}/.codegraph" 2>/dev/null || {
    _warn "can't create ${dir}/.codegraph; not indexing."
    return 0
  }
  log="${dir}/.codegraph/init.log"
  {
    echo "== $(date '+%Y-%m-%d %H:%M:%S') codegraph $(codegraph --version 2>/dev/null)"
    status="$(codegraph status --json "$dir" 2>/dev/null || echo '{}')"
    if [ "$(jq -r '.initialized // false' <<<"$status" 2>/dev/null)" != "true" ]; then
      echo "action: init"
      codegraph init "$dir"
    elif [ "$(jq -r '(.index.reindexRecommended // false) or ((.index.state // "complete") != "complete")' <<<"$status" 2>/dev/null)" = "true" ]; then
      echo "action: index"
      codegraph index "$dir"
    else
      echo "action: sync"
      codegraph sync "$dir"
    fi
    echo "exit: $?"
  } >>"$log" 2>&1
  return 0
}

case "${1:-}" in
  codegraph-init) codegraph_init "${2:-}" ;;
  "")
    migrate_rtk
    claude_args
    ;;
  *) _warn "unknown command \"$1\"." ;;
esac
exit 0
