#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2088  # single-quoted snippets/jq programs; literal ~ in labels
# REQUIRES: jq git
# COVERS: ai/claude-code/configure-integrations.sh ai/claude-code/entrypoint.sh ai/claude-code/plugins/codegraph/.claude-plugin/plugin.json
# Offline tests for the cc-docker context integrations: the container-side
# cc-configure-integrations script (RTK migration, which plugins get loaded,
# CodeGraph workspace indexing) and the entrypoint that wires it into
# `claude`. context-mode/codegraph/node/claude are stubbed on PATH; jq and git
# are real. The live, in-container checks are ai/claude-code/verify-integrations.sh.
set -euo pipefail

DOTDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="${DOTDIR}/ai/claude-code/configure-integrations.sh"
ENTRYPOINT="${DOTDIR}/ai/claude-code/entrypoint.sh"

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

# ── Stubs ──────────────────────────────────────────────────────────────────────
stubs="${tmpdir}/stubs"
mkdir -p "$stubs"
cg_log="${tmpdir}/codegraph.log"
# The entrypoint runs in Linux containers, where setsid exists; macOS has none.
command -v setsid >/dev/null 2>&1 || write_stub "${stubs}/setsid" 'exec "$@"'
# codegraph stub: logs each call; `status --json` prints $STUB_CG_STATUS;
# `init` creates the db the way the real one does.
write_stub "${stubs}/codegraph" "$(cat <<EOF
echo "\$*" >> "$cg_log"
case "\$1" in
  --version) echo 1.6.4 ;;
  status) printf '%s\n' "\${STUB_CG_STATUS:-{\"initialized\":false}}" ;;
  init) mkdir -p "\$2/.codegraph" && : > "\$2/.codegraph/codegraph.db" ;;
esac
exit 0
EOF
)"
write_stub "${stubs}/context-mode" 'echo 2.2.4'
write_stub "${stubs}/node" 'exit 0'
# claude stub (for the entrypoint): prints its argv, one per line.
write_stub "${stubs}/claude" 'printf "%s\n" "$@"'
ln -s "$SCRIPT" "${stubs}/cc-configure-integrations"

# Plugin dirs as the image lays them out.
plugins="${tmpdir}/opt"
mkdir -p "${plugins}/context-mode/.claude-plugin"
echo '{"name":"context-mode"}' > "${plugins}/context-mode/.claude-plugin/plugin.json"
cp -R "${DOTDIR}/ai/claude-code/plugins/codegraph" "${plugins}/codegraph"

home="${tmpdir}/home"
BASE_PATH="${stubs}:${PATH}"

# cfg -- runs the script (no args) with the fixtures; stdout+stderr in $out.
cfg() {
  run_capture env HOME="$home" CC_INTEGRATIONS_DIR="$plugins" PATH="${CFG_PATH:-$BASE_PATH}" bash "$SCRIPT"
}
# same_file <a> <b> / same_tree <a> <b> -- byte-identical (coreutils only: the
# test images don't all ship cmp/diff).
same_file() { [ "$(sha256sum <"$1")" = "$(sha256sum <"$2")" ]; }
same_tree() {
  [ "$(cd "$1" && find . -type f | LC_ALL=C sort | xargs sha256sum)" = \
    "$(cd "$2" && find . -type f | LC_ALL=C sort | xargs sha256sum)" ]
}
# args_only -- the script's stdout alone (the claude arguments).
args_only() {
  env HOME="$home" CC_INTEGRATIONS_DIR="$plugins" PATH="${CFG_PATH:-$BASE_PATH}" "$@" bash "$SCRIPT" 2>/dev/null
}

# A persisted ~/.claude as BUILD-5 images left it: rtk hook next to ccmux
# hooks, a user's own Bash hook in the same PreToolUse array, @RTK.md include.
seed_legacy() {
  rm -rf "$home"
  mkdir -p "${home}/.claude/hooks"
  cat > "${home}/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash", "hooks": [ { "type": "command", "command": "rtk hook claude" } ] },
      { "matcher": "Bash", "hooks": [
          { "type": "command", "command": "/home/claude/.claude/hooks/rtk-rewrite.sh" },
          { "type": "command", "command": "my-audit-hook --artkit" } ] }
    ],
    "SessionStart": [
      { "matcher": "", "hooks": [ { "type": "command", "command": "/home/claude/.claude/hooks/ccmux-session-start.sh" } ] }
    ]
  },
  "model": "opus",
  "tui": "fullscreen"
}
EOF
  printf '# mine\n@RTK.md\nkeep me\n' > "${home}/.claude/CLAUDE.md"
  echo 'rtk instructions' > "${home}/.claude/RTK.md"
  echo '#!/bin/sh' > "${home}/.claude/hooks/rtk-rewrite.sh"
  echo '{"mcpServers":{"mine":{"command":"x"}},"projects":{}}' > "${home}/.claude.json"
}

# ── RTK migration ──────────────────────────────────────────────────────────────
log_trace "--- RTK migration ---"
seed_legacy
cp "${home}/.claude.json" "${tmpdir}/claude.json.before"
cfg
s="${home}/.claude/settings.json"
assert_eq "migration: exit code" "0" "$rc"
assert_eq "rtk hooks removed" "0" "$(jq '[.. | .command? // empty | select(test("\\brtk\\b"))] | length' "$s")"
assert_eq "user hook in the same event array kept" '["my-audit-hook --artkit"]' \
  "$(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$s")"
assert_eq "emptied hook group dropped" "1" "$(jq '.hooks.PreToolUse | length' "$s")"
assert_eq "ccmux SessionStart hook kept" "/home/claude/.claude/hooks/ccmux-session-start.sh" \
  "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s")"
assert_eq "other settings keys kept" '{"model":"opus","tui":"fullscreen"}' "$(jq -cS 'del(.hooks)' "$s")"
assert_eq "@RTK.md line removed, other lines kept" $'# mine\nkeep me' "$(cat "${home}/.claude/CLAUDE.md")"
assert_file_absent "${home}/.claude/RTK.md"
assert_file_absent "${home}/.claude/hooks/rtk-rewrite.sh"
check "~/.claude.json untouched" same_file "${tmpdir}/claude.json.before" "${home}/.claude.json"
assert_contains "migration is reported" "removed the RTK hook" "$out"

log_trace "--- idempotency ---"
cp -R "${home}/.claude" "${tmpdir}/claude-after-1"
cfg
assert_eq "second run: exit code" "0" "$rc"
check "second run changes nothing" same_tree "${tmpdir}/claude-after-1" "${home}/.claude"
assert_not_contains "second run reports nothing" "removed the RTK hook" "$out"

log_trace "--- settings without rtk keep their exact bytes ---"
rm -rf "$home"
mkdir -p "${home}/.claude"
printf '{ "tui":   "fullscreen" }\n' > "${home}/.claude/settings.json"
cp "${home}/.claude/settings.json" "${tmpdir}/plain.before"
cfg
check "no-rtk settings.json byte-identical" same_file "${tmpdir}/plain.before" "${home}/.claude/settings.json"
printf '{"hooks":{}}\n' > "${home}/.claude/settings.json"
cfg
assert_eq "empty hooks object: exit code" "0" "$rc"
assert_eq "empty hooks object unchanged" '{"hooks":{}}' "$(jq -c . "${home}/.claude/settings.json")"

log_trace "--- fresh / empty ~/.claude ---"
rm -rf "$home"
mkdir -p "$home"
cfg
assert_eq "no ~/.claude at all: exit code" "0" "$rc"
check_not "no ~/.claude created" test -e "${home}/.claude"

log_trace "--- invalid settings.json ---"
seed_legacy
printf '{ not json' > "${home}/.claude/settings.json"
cfg
assert_eq "invalid JSON: exit code 0" "0" "$rc"
assert_eq "invalid JSON left untouched" "{ not json" "$(cat "${home}/.claude/settings.json")"
assert_contains "invalid JSON warns" "not valid JSON" "$out"
assert_contains "still prints plugin args" "--plugin-dir" "$out"

# ── Which integrations load ───────────────────────────────────────────────────
log_trace "--- plugin args ---"
seed_legacy
assert_eq "default: both plugins" \
  "$(printf '%s\n' --plugin-dir "${plugins}/context-mode" --plugin-dir "${plugins}/codegraph")" \
  "$(args_only)"
assert_eq "CC_CONTEXT_MODE=0: CodeGraph only" \
  "$(printf '%s\n' --plugin-dir "${plugins}/codegraph")" "$(args_only CC_CONTEXT_MODE=0)"
assert_eq "CC_CODEGRAPH=0: Context Mode only" \
  "$(printf '%s\n' --plugin-dir "${plugins}/context-mode")" "$(args_only CC_CODEGRAPH=0)"
assert_eq "both off: no args" "" "$(args_only CC_CONTEXT_MODE=0 CC_CODEGRAPH=false)"
cp -R "${home}/.claude" "${tmpdir}/claude-toggle"
args_only CC_CODEGRAPH=0 >/dev/null
args_only >/dev/null
args_only CC_CODEGRAPH=0 >/dev/null
check "toggling leaves persisted config unchanged" same_tree "${tmpdir}/claude-toggle" "${home}/.claude"

log_trace "--- missing / broken binaries ---"
mkdir -p "${stubs}-nocg"
for f in context-mode node; do ln -sf "${stubs}/$f" "${stubs}-nocg/$f"; done
CFG_PATH="${stubs}-nocg:$(path_without codegraph "$tmpdir")"
cfg
assert_eq "codegraph missing: exit code" "0" "$rc"
assert_not_contains "codegraph missing: not loaded" "${plugins}/codegraph" "$out"
assert_contains "codegraph missing: still loads Context Mode" "${plugins}/context-mode" "$out"
assert_contains "codegraph missing: warns" "CodeGraph is enabled but not usable" "$out"

mkdir -p "${stubs}-broken"
write_stub "${stubs}-broken/context-mode" 'exit 1'
CFG_PATH="${stubs}-broken:${BASE_PATH}"
cfg
assert_not_contains "context-mode broken: not loaded" "${plugins}/context-mode" "$out"
assert_contains "context-mode broken: warns" "Context Mode is enabled but not usable" "$out"
assert_contains "context-mode broken: CodeGraph still loads" "${plugins}/codegraph" "$out"
unset CFG_PATH

mv "${plugins}/context-mode/.claude-plugin/plugin.json" "${tmpdir}/cm-plugin.json"
cfg
assert_not_contains "plugin manifest missing: not loaded" "${plugins}/context-mode" "$out"
mv "${tmpdir}/cm-plugin.json" "${plugins}/context-mode/.claude-plugin/plugin.json"

# ── CodeGraph workspace indexing ─────────────────────────────────────────────
log_trace "--- codegraph-init ---"
cginit() { env HOME="$home" CC_INTEGRATIONS_DIR="$plugins" PATH="$BASE_PATH" "$@" bash "$SCRIPT" codegraph-init "$repo" >/dev/null 2>&1; }
repo="${tmpdir}/repo"
git init -q "$repo"
: > "$cg_log"
cginit
check "uninitialized: codegraph init" grep -qxF "init $(cd "$repo" && pwd -P)" "$cg_log"
assert_file_exists "${repo}/.codegraph/init.log"
assert_file_content "${repo}/.codegraph/init.log" "action: init"
assert_eq ".codegraph/ in info/exclude once" "1" "$(grep -cxF '.codegraph/' "${repo}/.git/info/exclude")"
check_not "no tracked .gitignore created" test -e "${repo}/.gitignore"
check_not ".codegraph/ hidden from git status" grep -q codegraph <<<"$(git -C "$repo" status --porcelain)"

: > "$cg_log"
cginit STUB_CG_STATUS='{"initialized":true,"index":{"reindexRecommended":false,"state":"complete"}}'
check "up-to-date index: incremental sync" grep -q '^sync ' "$cg_log"
check_not "up-to-date index: no full rebuild" grep -qE '^(init|index) ' "$cg_log"
assert_eq ".codegraph/ still in info/exclude once" "1" "$(grep -cxF '.codegraph/' "${repo}/.git/info/exclude")"

: > "$cg_log"
cginit STUB_CG_STATUS='{"initialized":true,"index":{"reindexRecommended":true,"state":"complete"}}'
check "stale index (older version): full index" grep -q '^index ' "$cg_log"
: > "$cg_log"
cginit STUB_CG_STATUS='{"initialized":true,"index":{"reindexRecommended":false,"state":"building"}}'
check "unfinished index: full index" grep -q '^index ' "$cg_log"

log_trace "--- codegraph-init: linked worktree ---"
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
wt="${tmpdir}/wt"
git -C "$repo" worktree add -q -b other "$wt"
: > "$cg_log"
env HOME="$home" PATH="$BASE_PATH" CC_INTEGRATIONS_DIR="$plugins" bash "$SCRIPT" codegraph-init "$wt" >/dev/null 2>&1
check "worktree: indexed into its own .codegraph" test -f "${wt}/.codegraph/codegraph.db"
assert_eq "worktree: exclude line still once (common dir)" "1" "$(grep -cxF '.codegraph/' "${repo}/.git/info/exclude")"

log_trace "--- codegraph-init: skipped dirs ---"
plain="${tmpdir}/plain"
mkdir -p "$plain"
: > "$cg_log"
env HOME="$home" PATH="$BASE_PATH" CC_INTEGRATIONS_DIR="$plugins" bash "$SCRIPT" codegraph-init "$plain" >/dev/null 2>&1
check_not "non-git dir: not indexed" test -e "${plain}/.codegraph"
mkdir -p "${repo}/sub"
: > "$cg_log"
env HOME="$home" PATH="$BASE_PATH" CC_INTEGRATIONS_DIR="$plugins" bash "$SCRIPT" codegraph-init "${repo}/sub" >/dev/null 2>&1
check_not "repo subdirectory: not indexed" test -e "${repo}/sub/.codegraph"
git init -q "$home"
: > "$cg_log"
env HOME="$home" PATH="$BASE_PATH" CC_INTEGRATIONS_DIR="$plugins" bash "$SCRIPT" codegraph-init "$home" >/dev/null 2>&1
check_not "\$HOME: not indexed" test -s "$cg_log"
rm -rf "${home}/.git"
run_capture env HOME="$home" PATH="$BASE_PATH" bash "$SCRIPT" bogus
assert_eq "unknown command: still exit 0" "0" "$rc"

# ── entrypoint.sh ─────────────────────────────────────────────────────────────
log_trace "--- entrypoint ---"
ep() {
  (cd "$repo" && env HOME="$home" CC_INTEGRATIONS_DIR="$plugins" PATH="${EP_PATH:-$BASE_PATH}" "$@")
}
seed_legacy
out="$(ep bash "$ENTRYPOINT" claude --permission-mode auto --add-dir /x)"
assert_eq "entrypoint: plugin args inserted right after claude" \
  "$(printf '%s\n' --plugin-dir "${plugins}/context-mode" --plugin-dir "${plugins}/codegraph" --permission-mode auto --add-dir /x)" \
  "$out"
check_not "entrypoint: migration ran" grep -qw rtk "${home}/.claude/settings.json"
out="$(ep CC_CONTEXT_MODE=0 CC_CODEGRAPH=0 bash "$ENTRYPOINT" claude -p 'a b')"
assert_eq "entrypoint: both disabled, args untouched" $'-p\na b' "$out"
out="$(ep bash "$ENTRYPOINT" echo plain)"
assert_eq "entrypoint: non-claude command untouched" "plain" "$out"
EP_PATH="${stubs}-nocfg:${PATH}"
mkdir -p "${stubs}-nocfg"
ln -sf "${stubs}/claude" "${stubs}-nocfg/claude"
out="$(ep bash "$ENTRYPOINT" claude --permission-mode auto)"
assert_eq "entrypoint: no cc-configure-integrations, claude still runs" $'--permission-mode\nauto' "$out"
unset EP_PATH

# Background CodeGraph init from the entrypoint (best effort, so poll).
rm -rf "${repo}/.codegraph"
: > "$cg_log"
ep bash "$ENTRYPOINT" claude >/dev/null
for _ in $(seq 1 50); do [ -f "${repo}/.codegraph/codegraph.db" ] && break; sleep 0.1; done
check "entrypoint: workspace indexed in the background" test -f "${repo}/.codegraph/codegraph.db"
rm -rf "${repo}/.codegraph"
: > "$cg_log"
ep CC_CODEGRAPH=0 bash "$ENTRYPOINT" claude >/dev/null
sleep 0.5
check_not "entrypoint: CC_CODEGRAPH=0 skips indexing" test -e "${repo}/.codegraph"

# ── CodeGraph plugin manifest ─────────────────────────────────────────────────
log_trace "--- codegraph plugin manifest ---"
manifest="${DOTDIR}/ai/claude-code/plugins/codegraph/.claude-plugin/plugin.json"
assert_eq "manifest: MCP server is codegraph serve --mcp" '["serve","--mcp"]' \
  "$(jq -c '.mcpServers.codegraph.args' "$manifest")"
assert_eq "manifest: prompt hook" "codegraph prompt-hook" \
  "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' "$manifest")"

finish_test
