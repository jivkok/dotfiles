#!/usr/bin/env bash
set -uo pipefail
# Seeds a freshly (or empty) persisted ~/.claude/ — bind-mounted from the
# host by claude-code-docker.sh, so it starts out empty on a new host —
# with this image's build-time defaults (settings.json), snapshotted at build
# time into /opt/claude-defaults. Without this, mounting an empty host
# directory straight onto ~/.claude would silently shadow them away.
# Runs only once per host (skipped once settings.json exists there).
if [ -d /opt/claude-defaults ] && [ ! -e "$HOME/.claude/settings.json" ]; then
  mkdir -p "$HOME/.claude"
  cp -a /opt/claude-defaults/. "$HOME/.claude/"
fi

# ssh aborts for a uid with no passwd entry ("No user exists for uid") and reads
# its config from the passwd home, not $HOME - both wrong here, since the
# container runs as the host's uid (which may even collide with an image user,
# e.g. "ubuntu" at 1000). So when the launcher mounted an ssh config (ssh: in
# .aiproj), put our entry first in a copy of the real passwd/group via
# nss_wrapper; root and system users still resolve. Skipped otherwise, to keep
# LD_PRELOAD out of everyone else's way.
if [ -f "$HOME/.ssh/config" ] &&
  [ "$(getent passwd "$(id -u)" | cut -d: -f6)" != "$HOME" ]; then
  for _nss_lib in /usr/lib/*/libnss_wrapper.so; do :; done
  if [ -e "$_nss_lib" ]; then
    { echo "claude:x:$(id -u):$(id -g):claude:${HOME}:/bin/bash"; cat /etc/passwd; } >/tmp/nss-passwd
    cp /etc/group /tmp/nss-group
    getent group "$(id -g)" >/dev/null || echo "claude:x:$(id -g):" >>/tmp/nss-group
    export NSS_WRAPPER_PASSWD=/tmp/nss-passwd NSS_WRAPPER_GROUP=/tmp/nss-group
    export LD_PRELOAD="${_nss_lib}${LD_PRELOAD:+:$LD_PRELOAD}"
  fi
fi

# Context integrations (docs/cc-docker-integrations.md): migrate persisted
# config left by older images (RTK), then load the enabled integrations into
# this `claude` invocation as session-only plugins. CC_CONTEXT_MODE /
# CC_CODEGRAPH (set by claude-code-docker.sh from .aiproj) switch them off.
# cc-configure-integrations never fails; a broken integration is skipped with
# a warning so claude still starts.
if [ "${1:-}" = "claude" ] && command -v cc-configure-integrations >/dev/null 2>&1; then
  _cc_args=()
  while IFS= read -r _a; do [ -n "$_a" ] && _cc_args+=("$_a"); done \
    < <(cc-configure-integrations)
  shift
  set -- claude ${_cc_args[@]+"${_cc_args[@]}"} "$@"
  # Index (or refresh) the workspace's CodeGraph in the background: claude
  # starts immediately; the MCP server picks the index up once it exists.
  case "${CC_CODEGRAPH:-1}" in
    0 | false | no | off) ;;
    *) (setsid cc-configure-integrations codegraph-init "$PWD" </dev/null >/dev/null 2>&1 &) ;;
  esac
fi

exec "$@"
