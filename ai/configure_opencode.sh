#!/usr/bin/env bash
set -uo pipefail
IFS=$'\n\t'
# Configure OpenCode 2 (macOS / Linux).
#
# Installs the OpenCode 2 CLI (https://opencode.ai) — replacing an OpenCode 1
# install if present — and points it at the Ollama server's Qwen3.8 27B MLX
# model over its OpenAI-compatible API.
# Fully idempotent — safe to re-run at any time.

dotdir="$(cd "$(dirname "$0")/.." && pwd)"
source "$dotdir/setup/setup_functions.sh"

OLLAMA_HOST_NAME="ai1"
OLLAMA_BASE_URL="http://${OLLAMA_HOST_NAME}.uv2.kolevsfamily.com:11434/v1"
OPENCODE_MODEL="qwen3.8:27b-mlx"
OPENCODE_BREW_FORMULA="anomalyco/tap/opencode-v2"
OPENCODE_INSTALL_URL="https://opencode.ai/v2/install"
OPENCODE_CONFIG_DIR="${HOME}/.config/opencode"
OPENCODE_CONFIG="${OPENCODE_CONFIG_DIR}/opencode.json"

if ! $_is_osx && ! $_is_linux; then
  log_trace "configure_opencode.sh: skipping (unsupported OS: ${_OS})."
  exit 0
fi

# Major version of the installed `opencode` binary (empty if not installed).
_opencode_major_version() {
  _has opencode || return 0
  opencode --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n1 | cut -d. -f1
}

log_info "Configuring OpenCode ..."

if $_is_osx; then
  # OpenCode 1 (core `opencode` formula) ships the same binary name — remove it.
  if brew list --versions --formula opencode >/dev/null 2>&1; then
    log_trace "Removing OpenCode 1 (brew formula 'opencode') ..."
    brew uninstall --formula opencode
  fi
  install_or_upgrade_brew_package "$OPENCODE_BREW_FORMULA"
elif [ "$(_opencode_major_version)" = "2" ]; then
  log_trace "OpenCode 2 already installed."
else
  log_trace "Installing OpenCode 2 via the official install script ..."
  curl -fsSL "$OPENCODE_INSTALL_URL" | bash
fi

if ! _has jq; then
  log_error "configure_opencode.sh: 'jq' is required to update ${OPENCODE_CONFIG}."
  exit 1
fi

mkdir -p "$OPENCODE_CONFIG_DIR"
if [ ! -f "$OPENCODE_CONFIG" ]; then
  echo '{}' >"$OPENCODE_CONFIG"
fi

_provider_json=$(
  cat <<EOF
{
  "name": "Ollama (${OLLAMA_HOST_NAME})",
  "settings": {
    "baseURL": "${OLLAMA_BASE_URL}",
    "timeout": 1800000,
    "headerTimeout": 600000,
    "chunkTimeout": 600000
  },
  "models": {
    "${OPENCODE_MODEL}": {
      "limit": { "context": 65536, "output": 16384 },
      "variants": [
        { "id": "fast", "settings": { "reasoningEffort": "none" } },
        { "id": "think", "settings": { "reasoningEffort": "high" } }
      ]
    }
  }
}
EOF
)

_tmp="$(mktemp)"
jq --argjson provider "$_provider_json" \
  '.["$schema"] = "https://opencode.ai/config.json"
   | del(.provider)
   | .providers.ollama = $provider
   | .lsp = true' \
  "$OPENCODE_CONFIG" >"$_tmp"

if diff -q "$_tmp" "$OPENCODE_CONFIG" >/dev/null 2>&1; then
  log_trace "OpenCode config already up to date."
  rm -f "$_tmp"
else
  mv -f "$_tmp" "$OPENCODE_CONFIG"
  log_trace "Updated OpenCode config at ${OPENCODE_CONFIG}."
fi

log_info "Configuring OpenCode done."
