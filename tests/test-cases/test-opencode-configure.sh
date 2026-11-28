#!/usr/bin/env bash
# COVERS: ai/configure_opencode.sh
# Tests for ai/configure_opencode.sh on Linux:
#   - OpenCode 2 is installed via the v2 install script when `opencode` is
#     missing or is OpenCode 1, and skipped when OpenCode 2 is already present.
#   - ~/.config/opencode/opencode.json is migrated to the v2 format (old v1
#     `provider` key removed, `providers.ollama` + `lsp` written), unrelated
#     user keys are preserved, and a re-run leaves the file unchanged.
# `curl` and `opencode` are stubbed, so nothing is downloaded or installed.
set -euo pipefail

DOTDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="${DOTDIR}/ai/configure_opencode.sh"

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

if [[ "$(uname -s)" != "Linux" ]]; then
  log_trace "Linux-only branch; skipping on $(uname -s)"
  finish_test
  exit 0
fi

home="${tmpdir}/home"
config="${home}/.config/opencode/opencode.json"
stubs="${tmpdir}/stubs"
mkdir -p "$stubs" "$home"
curl_log="${tmpdir}/curl.log"
marker="${tmpdir}/installer-ran"
# curl stub: logs its URL and emits an "installer" that only drops a marker file.
write_stub "${stubs}/curl" "echo \"\${!#}\" >> '$curl_log'; echo 'touch $marker'"
base_path="$(path_without opencode "$tmpdir")"

# Fake `opencode` binaries reporting a v1 and a v2 version.
mkdir -p "${tmpdir}/opencode-v1" "${tmpdir}/opencode-v2"
write_stub "${tmpdir}/opencode-v1/opencode" 'echo "1.4.2"'
write_stub "${tmpdir}/opencode-v2/opencode" 'echo "2.0.1"'

# run_script [extra PATH dir]  — run configure_opencode.sh with the curl stub first on PATH.
run_script() {
  rm -f "$curl_log" "$marker"
  PATH="${stubs}${1:+:$1}:${base_path}" HOME="$home" run_capture bash "$SCRIPT"
}

# ── Installer ─────────────────────────────────────────────────────────────────
log_trace "--- opencode not installed ---"
run_script
assert_eq "not installed: exit code" "0" "$rc"
assert_file_content "$curl_log" "https://opencode.ai/v2/install"
assert_file_exists "$marker"

log_trace "--- OpenCode 1 installed: upgraded to v2 ---"
run_script "${tmpdir}/opencode-v1"
assert_eq "v1 installed: exit code" "0" "$rc"
assert_file_content "$curl_log" "https://opencode.ai/v2/install"
assert_file_exists "$marker"

log_trace "--- OpenCode 2 installed: install skipped ---"
run_script "${tmpdir}/opencode-v2"
assert_eq "v2 installed: exit code" "0" "$rc"
assert_file_absent "$curl_log"
assert_file_absent "$marker"

# ── Config: v1 → v2 migration ─────────────────────────────────────────────────
log_trace "--- config: migrate a v1 config ---"
cat >"$config" <<'EOF'
{
  "theme": "tokyonight",
  "provider": {
    "ollama": {
      "npm": "@ai-sdk/openai-compatible",
      "options": { "baseURL": "http://jmac1:11434/v1" }
    }
  }
}
EOF
run_script "${tmpdir}/opencode-v2"
assert_eq "migrate: exit code" "0" "$rc"
jq_get() { jq -c "$1" "$config"; }
assert_eq "v1 provider key removed" "null" "$(jq_get '.provider')"
assert_eq "user key preserved" '"tokyonight"' "$(jq_get '.theme')"
# shellcheck disable=SC2016  # "$schema" is a literal JSON key in the jq filter
assert_eq "schema set" '"https://opencode.ai/config.json"' "$(jq_get '.["$schema"]')"
assert_eq "lsp enabled" "true" "$(jq_get '.lsp')"
assert_eq "provider name" '"Ollama (ai1)"' "$(jq_get '.providers.ollama.name')"
assert_eq "provider baseURL" '"http://ai1.uv2.kolevsfamily.com:11434/v1"' \
  "$(jq_get '.providers.ollama.settings.baseURL')"
assert_eq "provider timeouts" '[1800000,600000,600000]' \
  "$(jq_get '.providers.ollama.settings | [.timeout, .headerTimeout, .chunkTimeout]')"
assert_eq "model limits" '{"context":65536,"output":16384}' \
  "$(jq_get '.providers.ollama.models["qwen3.8:27b-mlx"].limit')"
assert_eq "model variants" '[["fast","none"],["think","high"]]' \
  "$(jq_get '[.providers.ollama.models["qwen3.8:27b-mlx"].variants[] | [.id, .settings.reasoningEffort]]')"

log_trace "--- config: re-run is a no-op ---"
before="$(cat "$config")"
run_script "${tmpdir}/opencode-v2"
assert_eq "re-run: exit code" "0" "$rc"
assert_eq "re-run leaves config unchanged" "$before" "$(cat "$config")"

log_trace "--- config: created when absent ---"
rm -f "$config"
run_script "${tmpdir}/opencode-v2"
assert_eq "fresh: exit code" "0" "$rc"
assert_eq "fresh config has provider" '"Ollama (ai1)"' "$(jq_get '.providers.ollama.name')"

finish_test
