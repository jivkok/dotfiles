#!/usr/bin/env bash
# shellcheck disable=SC2016  # single-quoted snippets run in a child shell/container, or are jq programs
# Functional verification of the cc-docker context integrations (Context Mode,
# CodeGraph) against the real image - see docs/cc-docker-integrations.md.
# Opt-in and manual: it needs Docker, a built image and (for the live part)
# Claude auth, and it spends a few model calls. The offline checks run in the
# normal suite (tests/test-cases/test-cc-docker-integrations.sh).
#
# Usage: ai/claude-code/verify-integrations.sh [--offline] [--compare]
#   --offline   only the install/config and CodeGraph CLI checks (no model calls)
#   --keep      keep the work dir (transcripts: <dir>/*.json) and print its path
#   --compare   also run one fixed exploration prompt with both integrations
#               off and then on, and print turns, tool calls, input tokens,
#               wall time and correctness side by side
#
# Image: the newest ai-claude-code:<version>.<BUILD> tag (run
# claude-code-docker.sh once to build it), or $CC_VERIFY_IMAGE.
# Auth for the live checks: $ANTHROPIC_API_KEY if set, else the launcher's own
# persisted login ($XDG_STATE_HOME/ai-claude-code/claude/.credentials.json),
# bind-mounted (not copied, so a token refresh lands in the real file).
# Everything else runs against throwaway repos and a throwaway state dir.
# Prints PASS/FAIL/SKIP per check; exits 1 if anything failed.
set -uo pipefail

dotdir="$(cd "$(dirname "$0")/../.." && pwd)"
source "$dotdir/setup/setup_functions.sh"

OFFLINE=false
COMPARE=false
KEEP=false
for _a in "$@"; do
  case "$_a" in
    --offline) OFFLINE=true ;;
    --compare) COMPARE=true ;;
    --keep) KEEP=true ;;
    -h | --help)
      sed -n '2,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'
      exit 0
      ;;
    *)
      log_error "verify-integrations.sh: unknown option \"$_a\"."
      exit 1
      ;;
  esac
done

BUILD_N="$(<"$dotdir/ai/claude-code/BUILD")"
IMAGE="${CC_VERIFY_IMAGE:-$(docker images ai-claude-code --format '{{.Repository}}:{{.Tag}}' 2>/dev/null |
  grep -E "^ai-claude-code:[0-9]+\.[0-9]+\.[0-9]+\.${BUILD_N}\$" | sort -t: -k2 -V | tail -n1)}"
if [ -z "$IMAGE" ]; then
  log_error "verify-integrations.sh: no ai-claude-code image for BUILD ${BUILD_N}; run ai/claude-code/claude-code-docker.sh once to build it."
  exit 1
fi
log_info "Verifying integrations in ${IMAGE} ..."

PASS=0 FAIL=0 SKIP=0
_pass() { PASS=$((PASS + 1)); echo "PASS  $*"; }
_fail() { FAIL=$((FAIL + 1)); echo "FAIL  $*"; }
_skip() { SKIP=$((SKIP + 1)); echo "SKIP  $*"; }
# _expect <label> <cmd...>: PASS if cmd succeeds.
_expect() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then _pass "$label"; else _fail "$label"; fi
}

WORK="$(mktemp -d)"
WORK="$(cd "$WORK" && pwd -P)"
if $KEEP; then trap 'echo "Kept: $WORK"' EXIT; else trap 'rm -rf "$WORK"' EXIT; fi
STATE="${WORK}/state"
mkdir -p "${STATE}/claude" "${STATE}/context-mode"
echo '{}' >"${STATE}/claude.json"

# The launcher's essentials: host uid, same-path workspace, persisted state.
# _run <workdir> [docker run options...] -- <command...>
_run() {
  local wd="$1" opts=()
  shift
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    opts+=("$1")
    shift
  done
  shift
  docker run --rm -i --user "$(id -u):$(id -g)" \
    -v "${WORK}:${WORK}" -w "$wd" \
    -v "${STATE}/claude.json:/home/claude/.claude.json" \
    -v "${STATE}/claude:/home/claude/.claude" \
    -v "${STATE}/context-mode:/home/claude/.context-mode" \
    ${opts[@]+"${opts[@]}"} "$IMAGE" "$@"
}

# _repo <dir> <js source>: a one-commit git repo with a.js.
_repo() {
  mkdir -p "$1"
  git -C "$1" init -q -b main
  printf '%s\n' "$2" >"$1/a.js"
  git -C "$1" add a.js
  git -C "$1" -c user.email=v@v -c user.name=v commit -qm init
}

# ── 1. Install / configuration ───────────────────────────────────────────────
echo "== install / configuration"
out="$(_run "$WORK" -- bash -c 'context-mode --version; codegraph --version; node --version; command -v rtk || echo no-rtk; echo "telemetry=$CODEGRAPH_TELEMETRY"')"
_expect "context-mode 2.2.4 installed" grep -qx '2.2.4' <<<"$out"
_expect "codegraph 1.6.4 installed" grep -qx '1.6.4' <<<"$out"
_expect "node 24.x" grep -qE '^v24\.' <<<"$out"
_expect "rtk not installed" grep -qx 'no-rtk' <<<"$out"
_expect "CodeGraph telemetry off" grep -qx 'telemetry=0' <<<"$out"

out="$(_run "$WORK" -- claude mcp list 2>&1)"
_expect "claude discovers Context Mode MCP server (connected)" grep -qE 'context-mode.*Connected' <<<"$out"
_expect "claude discovers CodeGraph MCP server (connected)" grep -qE 'codegraph.*Connected' <<<"$out"

out="$(_run "$WORK" -e CC_CONTEXT_MODE=0 -e CC_CODEGRAPH=0 -- claude mcp list 2>&1)"
_expect "both disabled: neither MCP server loaded" bash -c '! grep -qiE "context-mode|codegraph" <<<"$1"' _ "$out"
out="$(_run "$WORK" -e CC_CONTEXT_MODE=0 -- claude mcp list 2>&1)"
_expect "Context Mode disabled alone: CodeGraph still loaded" bash -c 'grep -q codegraph <<<"$1" && ! grep -q context-mode <<<"$1"' _ "$out"
# "Unavailable": the codegraph binary replaced by an empty file.
out="$(_run "$WORK" -v /dev/null:/usr/bin/codegraph:ro -- claude mcp list 2>&1)"
_expect "codegraph broken: claude still starts, CodeGraph skipped with a warning" \
  bash -c 'grep -q "CodeGraph is enabled but not usable" <<<"$1" && grep -q context-mode <<<"$1"' _ "$out"

# ── 2. Migration of a BUILD-5 persisted ~/.claude ──────────────────────────────
echo "== RTK migration"
cat >"${STATE}/claude/settings.json" <<'EOF'
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"}]}],
 "SessionStart":[{"matcher":"","hooks":[{"type":"command","command":"/home/claude/.claude/hooks/user-hook.sh"}]}]},
 "tui":"fullscreen"}
EOF
printf '@RTK.md\n' >"${STATE}/claude/CLAUDE.md"
echo 'rtk' >"${STATE}/claude/RTK.md"
echo '{"mcpServers":{"user-server":{"command":"true"}}}' >"${STATE}/claude.json"
_run "$WORK" -- claude --version >/dev/null 2>&1
_expect "migration: rtk hook removed" bash -c '! grep -qw rtk "$1"' _ "${STATE}/claude/settings.json"
_expect "migration: unrelated hook kept" grep -q user-hook.sh "${STATE}/claude/settings.json"
_expect "migration: @RTK.md include and RTK.md removed" bash -c '! grep -q RTK "$1" && [ ! -e "$2" ]' _ \
  "${STATE}/claude/CLAUDE.md" "${STATE}/claude/RTK.md"
_expect "migration: unrelated MCP server kept" grep -q user-server "${STATE}/claude.json"
cp "${STATE}/claude/settings.json" "${WORK}/settings.1"
_run "$WORK" -- claude --version >/dev/null 2>&1
_expect "repeated start: settings.json unchanged (no duplicates)" cmp -s "${WORK}/settings.1" "${STATE}/claude/settings.json"
_expect "repeated start: no integration entries written to persisted config" \
  bash -c '! grep -qiE "codegraph|context-mode" "$1" "$2"' _ "${STATE}/claude/settings.json" "${STATE}/claude.json"
echo '{}' >"${STATE}/claude.json"

# ── 3. CodeGraph (CLI; the same index the MCP server serves) ─────────────────
echo "== CodeGraph"
R1="${WORK}/repo1"
R2="${WORK}/repo2"
_repo "$R1" $'function bar() { return 1 }\nfunction foo() { return bar() }'
_repo "$R2" $'function quux() { return 2 }\nfunction caller2() { return quux() }'
for r in "$R1" "$R2"; do
  _run "$r" -- cc-configure-integrations codegraph-init "$r" >/dev/null 2>&1
done
_expect "init: repo1 indexed" test -f "${R1}/.codegraph/codegraph.db"
_expect "init: .codegraph/ hidden from git status" bash -c '[ -z "$(git -C "$1" status --porcelain)" ]' _ "$R1"
out="$(_run "$R1" -- codegraph callers bar 2>&1)"
_expect "navigation: foo is a caller of bar" grep -q foo <<<"$out"
out="$(_run "$R1" -- codegraph query quux 2>&1)"
_expect "isolation: repo1 index has no repo2 symbols" bash -c '! grep -qE "function +quux" <<<"$1"' _ "$out"
out="$(_run "$R2" -- codegraph query quux 2>&1)"
_expect "isolation: repo2 index has its own symbols" grep -qE "function +quux" <<<"$out"

# Context Mode keys its store by project: its SessionStart hook in each repo
# opens a separate context.db under the persisted ~/.context-mode/projects.
for r in "$R1" "$R2"; do
  _run "$r" -- bash -c 'printf "%s" "{\"session_id\":\"v-$RANDOM\",\"hook_event_name\":\"SessionStart\",\"source\":\"startup\",\"cwd\":\"$PWD\"}" |
    node /opt/cc-integrations/context-mode/hook.mjs --agent claude-code' >/dev/null 2>&1
done
_expect "isolation: Context Mode keeps one store per repository" \
  test "$(find "${STATE}/context-mode/projects" -name context.db 2>/dev/null | wc -l | tr -d ' ')" -ge 2

# Watcher: an MCP server (as in a session) keeps the index current.
# _watch <repo> <change command> <query> -> prints the query output after the
# change, with `codegraph serve --mcp` running throughout.
_watch() {
  _run "$1" -- bash -c '
    (sleep 60 | codegraph serve --mcp >/dev/null 2>&1 &)
    sleep 3; eval "$1"; sleep 6; codegraph query "$2"' _ "$2" "$3" 2>&1
}
out="$(_watch "$R1" "sed -i 's/bar/baz/g' a.js" baz)"
_expect "source change: renamed symbol indexed (watcher)" grep -qE "function +baz" <<<"$out"
git -C "$R1" -c user.email=v@v -c user.name=v commit -qam rename
git -C "$R1" checkout -q -b gone HEAD~1 2>/dev/null
out="$(_watch "$R1" "git checkout -q main" baz)"
_expect "branch switch: index follows the checked-out branch" grep -qE "function +baz" <<<"$out"

# A checkout made while no container runs is picked up by the next start's sync.
git -C "$R1" checkout -q gone
_run "$R1" -- cc-configure-integrations codegraph-init "$R1" >/dev/null 2>&1
_expect "restart: existing index reused (incremental sync, no re-init)" \
  bash -c '[ "$(grep -c "^action: init" "$1")" = 1 ] && [ "$(grep "^action:" "$1" | tail -n1)" = "action: sync" ]' _ "${R1}/.codegraph/init.log"
git -C "$R1" worktree add -q "${WORK}/repo1-wt" main 2>/dev/null
_run "${WORK}/repo1-wt" -- cc-configure-integrations codegraph-init "${WORK}/repo1-wt" >/dev/null 2>&1
out_wt="$(_run "${WORK}/repo1-wt" -- codegraph query baz 2>&1)"
out_main="$(_run "$R1" -- codegraph query baz 2>&1)"
_expect "worktree: own index with its branch's symbols" grep -qE "function +baz" <<<"$out_wt"
_expect "worktree: main checkout (other branch) unaffected" bash -c '! grep -qE "function +baz" <<<"$1"' _ "$out_main"


# ── 4. Live Claude Code sessions ──────────────────────────────────────────────
AUTH=()
_creds="${XDG_STATE_HOME:-$HOME/.local/state}/ai-claude-code/claude/.credentials.json"
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  AUTH=(-e ANTHROPIC_API_KEY)
elif [ -f "$_creds" ]; then
  AUTH=(-v "${_creds}:/home/claude/.claude/.credentials.json")
fi

# _claude <repo> <json out> [docker opts...] -- <prompt> [claude args...]
_claude() {
  local wd="$1" json="$2" opts=()
  shift 2
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    opts+=("$1")
    shift
  done
  shift
  _run "$wd" ${AUTH[@]+"${AUTH[@]}"} ${opts[@]+"${opts[@]}"} -- \
    claude --permission-mode auto -p "$1" --output-format stream-json --verbose "${@:2}" >"$json" 2>"${json}.err"
}
_answer() { jq -r 'select(.type=="result") | .result // empty' "$1" 2>/dev/null; }
_tools() { jq -r 'select(.type=="assistant") | .message.content[]? | select(.type=="tool_use") | .name' "$1" 2>/dev/null; }
# Largest tool_result returned to the model, in bytes.
_max_result() {
  jq -r 'select(.type=="user") | .message.content[]? | select(.type=="tool_result")
    | (.content | if type=="string" then . else (map(.text // "") | join("")) end) | utf8bytelength' "$1" 2>/dev/null |
    sort -n | tail -n1
}

if $OFFLINE; then
  _skip "live Claude Code checks (--offline)"
elif [ ${#AUTH[@]} -eq 0 ]; then
  _skip "live Claude Code checks (no ANTHROPIC_API_KEY and no persisted login at ${_creds})"
else
  echo "== live Claude Code sessions"
  L="${WORK}/live"
  _repo "$L" $'function bar() { return 1 }\nfunction foo() { return bar() }'
  _run "$L" -- cc-configure-integrations codegraph-init "$L" >/dev/null 2>&1
  big='for i in $(seq 1 30000); do echo "log line $i: some repetitive build output padding padding"; [ $i = 15000 ] && echo "MARKER_B=beta77"; done; echo "MARKER_A=alpha42"'
  printf '%s\n' "$big" >"${L}/big.sh"

  # Unfiltered on purpose: left to itself Claude would pipe through grep and
  # never produce large output for Context Mode to process.
  _claude "$L" "${WORK}/s1.json" -- "Run 'bash ./big.sh' using the Bash tool exactly as written, without any pipes or filtering, and tell me the value of MARKER_A."
  sid="$(jq -r 'select(.type=="result") | .session_id' "${WORK}/s1.json" 2>/dev/null)"
  if [ -z "$sid" ]; then
    _fail "Context Mode execution: session did not run ($(head -c 300 "${WORK}/s1.json.err"))"
  else
    _expect "Context Mode execution: answer correct (alpha42)" grep -q alpha42 <<<"$(_answer "${WORK}/s1.json")"
    m="$(_max_result "${WORK}/s1.json")"
    _expect "Context Mode execution: largest tool result ${m:-?} B < 16 KB (output ~2 MB)" test "${m:-999999}" -lt 16384
    _expect "Context Mode execution: output indexed by Context Mode (ctx_search pointer)" \
      grep -q ctx_search <<<"$(jq -r 'select(.type=="user") | .message.content[]? | select(.type=="tool_result") | .content | tostring' "${WORK}/s1.json")"
    _claude "$L" "${WORK}/s2.json" -- "Use Context Mode's ctx_search tool to look up MARKER_B in the big.sh output indexed earlier in this session, and tell me its value. Do not rerun the script or read files." --resume "$sid"
    _expect "Context Mode retrieval: earlier output searchable (beta77)" grep -q beta77 <<<"$(_answer "${WORK}/s2.json")"
    _expect "Context Mode retrieval: used ctx_search" grep -q ctx_search <<<"$(_tools "${WORK}/s2.json")"
    _expect "Context Mode retrieval: did not rerun big.sh" bash -c '! jq -r "select(.type==\"assistant\") | .message.content[]? | select(.type==\"tool_use\") | .input | tostring" "$1" | grep -q "big.sh"' _ "${WORK}/s2.json"
  fi

  _claude "$L" "${WORK}/s3.json" -- "Run exactly this command: sh -c 'echo diag-XYZ >&2; exit 3' . Reply with its exit code and its stderr text, nothing else."
  ans="$(_answer "${WORK}/s3.json")"
  _expect "failed command: exit code 3 reported" grep -q 3 <<<"$ans"
  _expect "failed command: stderr diagnostics preserved" grep -q diag-XYZ <<<"$ans"

  _claude "$L" "${WORK}/s4.json" -- "Use the CodeGraph tool to find which function calls bar, then use Context Mode's ctx_execute to run 'git log --oneline' . Reply with the caller's name and the commit subject."
  t="$(_tools "${WORK}/s4.json")"
  _expect "combined: a CodeGraph tool was called" grep -q 'codegraph' <<<"$t"
  _expect "combined: a Context Mode tool was called" grep -q 'context-mode' <<<"$t"
  _expect "combined: answer correct (foo, init)" bash -c 'grep -q foo <<<"$1" && grep -qi init <<<"$1"' _ "$(_answer "${WORK}/s4.json")"

  _claude "$L" "${WORK}/s5.json" -e CC_CONTEXT_MODE=0 -e CC_CODEGRAPH=0 -- "Run: echo native-ok"
  _expect "disabled: native Bash works (native-ok)" grep -q native-ok <<<"$(_answer "${WORK}/s5.json")"
  _expect "disabled: no integration tools used" bash -c '! grep -qE "codegraph|context-mode" <<<"$1"' _ "$(_tools "${WORK}/s5.json")"

  if $COMPARE; then
    echo "== comparison (same prompt, integrations off vs on)"
    C="${WORK}/cmp"
    mkdir -p "$C"
    cp -R "$dotdir/ai/claude-code/." "$C/"
    git -C "$C" init -q && git -C "$C" add -A && git -C "$C" -c user.email=v@v -c user.name=v commit -qm snap
    _run "$C" -- cc-configure-integrations codegraph-init "$C" >/dev/null 2>&1
    q="In claude-code-docker.sh, which function adds a host directory to both the docker -v mounts and Claude's --add-dir list? Reply with just the function name."
    printf '%-6s %6s %6s %12s %8s %s\n' mode turns tools input_tok wall_s correct
    for mode in off on; do
      if [ "$mode" = off ]; then o=(-e CC_CONTEXT_MODE=0 -e CC_CODEGRAPH=0); else o=(); fi
      s=$(date +%s)
      _claude "$C" "${WORK}/cmp-${mode}.json" ${o[@]+"${o[@]}"} -- "$q"
      e=$(($(date +%s) - s))
      r="$(jq -c 'select(.type=="result")' "${WORK}/cmp-${mode}.json")"
      printf '%-6s %6s %6s %12s %8s %s\n' "$mode" "$(jq -r .num_turns <<<"$r")" "$(_tools "${WORK}/cmp-${mode}.json" | wc -l | tr -d ' ')" \
        "$(jq -r '.usage | (.input_tokens + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0))' <<<"$r")" \
        "$e" "$(grep -q _mount_extra_dir <<<"$(jq -r .result <<<"$r")" && echo yes || echo no)"
    done
  fi
fi

echo "== ${PASS} passed, ${FAIL} failed, ${SKIP} skipped"
[ "$FAIL" -eq 0 ]
