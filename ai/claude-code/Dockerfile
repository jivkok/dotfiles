# Claude Code CLI sandbox image.
#
# Installs Claude Code via its native installer, plus two context
# integrations loaded into every `claude` session by the entrypoint (see
# docs/cc-docker-integrations.md): Context Mode (sandboxed execution and
# indexed retrieval of large tool output) and CodeGraph (a structural code
# index exposed over MCP). Both are npm packages pinned below, so the image
# carries Node.js 24 (the one major both packages' engines accept; Claude
# Code itself doesn't need it). Intended to be run
# via ai/claude-code/claude-code-docker.sh, which builds this image on first
# use and mounts a project directory at its own real host path, not a fixed
# /workspace (see that script's WORKSPACE_DIR comment for why: it keeps
# Claude Code's per-project session history/settings distinct between
# projects, and lines up bind-mount sources for docker: true). /workspace
# below is only the image's own default WORKDIR, used as-is for a manual
# `docker run` of this image directly.
#
# Image tag = <claude_code_version>.<build_number>, e.g. 2.1.270.1:
#   - the first three numbers are the exact Claude Code CLI version pinned
#     into this build via CLAUDE_CODE_VERSION (below) — resolved by
#     claude-code-docker.sh from downloads.claude.ai before building, so the
#     tag is known upfront and the build is reproducible (same args in,
#     same image out), rather than always silently installing "latest".
#   - the fourth number is the BUILD file alongside this Dockerfile, bumped
#     by hand whenever this image's own recipe changes (packages, tweaks,
#     etc.) — bump it and re-run claude-code-docker.sh to force a fresh
#     build (which also picks up whatever Claude Code version is latest at
#     that time).
#
# Build (normally automatic):
#   docker build --build-arg CLAUDE_CODE_VERSION=<x.y.z> \
#     -t ai-claude-code:<x.y.z>.$(cat BUILD) ai/claude-code
# Run: ai/claude-code/claude-code-docker.sh
#
# tzdata is installed so the TZ env var (set by claude-code-docker.sh from
# the host's timezone) is honored; without it glibc/date would silently
# stay on UTC regardless of TZ.
#
# claude-code-docker.sh also runs the container as the host's uid:gid (not
# this image's baked-in claude user, whose uid ubuntu:24.04's pre-existing
# "ubuntu" user at uid 1000 usually pushes to 1001) so it can actually write
# to the host-owned state directories it bind-mounts onto ~/.claude(.json)
# for persistence — a uid mismatch there fails writes silently (reads still
# succeed, since those files stay world-readable). HOME is set explicitly
# above since that --user override has no /etc/passwd entry for Docker to
# infer it from.
#
# procps (for `ps`) is installed because ccmux's Claude hook scripts walk the
# process tree with `ps` to find the agent's pid; this base image has none,
# and without it the hook records a short-lived wrapper pid instead.
#
# tmux is installed so that, when claude-code-docker.sh is itself run from
# inside a host tmux session, Claude Code's own tmux-aware clipboard
# integration (mouse selection -> "Copied N chars to tmux buffer") works the
# same as it does natively: the script bridges the host's tmux server socket
# and $TMUX into the container so this image's tmux client can reach it.

FROM ubuntu:24.04

ARG CLAUDE_USER=claude
# Pinned by claude-code-docker.sh to the exact version it resolved before
# building, so the image (and its tag) are reproducible. Defaults to
# "latest" for manual/direct `docker build` runs of this Dockerfile.
ARG CLAUDE_CODE_VERSION=latest
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update -qq && \
  apt-get install -y -qq --no-install-recommends \
  ca-certificates \
  curl \
  git \
  jq \
  libnss-wrapper \
  openssh-client \
  procps \
  python3 \
  tmux \
  tzdata \
  unzip \
  && rm -rf /var/lib/apt/lists/*

# /workspace is created (and owned by the non-root user) before the bind
# mount from claude-code-docker.sh replaces its contents at container start.
# Home dir made world-traversable (o+rx): claude-code-docker.sh runs the
# container as the host's uid, which owns none of this image's users, so
# without it that uid couldn't even reach the state paths bind-mounted
# inside ~/claude/ (useradd's default 750 blocks non-owner/non-group
# traversal entirely, regardless of the mounted content's own ownership).
RUN useradd --create-home --shell /bin/bash "${CLAUDE_USER}" \
  && chmod o+rx "/home/${CLAUDE_USER}" \
  && mkdir -p /workspace \
  && chown "${CLAUDE_USER}:${CLAUDE_USER}" /workspace

USER ${CLAUDE_USER}
# Set explicitly (not just implied by useradd) so it still resolves
# correctly when claude-code-docker.sh runs the container as an arbitrary
# --user override (see below) with no matching /etc/passwd entry.
ENV HOME=/home/${CLAUDE_USER}
ENV PATH="${HOME}/.local/bin:${PATH}"
WORKDIR ${HOME}

# Claude Code CLI — native installer, not npm. Pinned to CLAUDE_CODE_VERSION
# (see ARG above) rather than letting the installer silently grab whatever
# is latest, so this build is reproducible.
RUN curl -fsSL https://claude.ai/install.sh | bash -s "${CLAUDE_CODE_VERSION}"

# Default to Claude Code's fullscreen (alternate-screen) TUI rather than the
# inline default, matching the user's own native settings — otherwise
# interactive use hits the "switch to fullscreen?" prompt every time on a
# fresh container until manually accepted.
RUN mkdir -p "${HOME}/.claude" \
  && { cat "${HOME}/.claude/settings.json" 2>/dev/null || echo '{}'; } \
  | jq '. + {"tui": "fullscreen"}' >/tmp/settings.json \
  && mv /tmp/settings.json "${HOME}/.claude/settings.json"

USER root

# ── Context integrations (docs/cc-docker-integrations.md) ────────────────────
# Versions are pinned here and changed only by editing them and bumping
# BUILD, like the rest of this recipe; nothing is installed or upgraded at
# container start (the runtime uid can't write here anyway, so the tools'
# own self-upgrade commands are deliberately unavailable).
ARG NODE_MAJOR=24
ARG CONTEXT_MODE_VERSION=2.2.4
ARG CODEGRAPH_VERSION=1.6.4
# Anonymous usage stats are on by default in CodeGraph; Context Mode has
# none. Local-only processing is the point of both.
ENV CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - \
  && apt-get install -y -qq --no-install-recommends nodejs \
  && rm -rf /var/lib/apt/lists/* \
  && npm i -g --no-fund --no-audit \
    "context-mode@${CONTEXT_MODE_VERSION}" \
    "@colbymchenry/codegraph@${CODEGRAPH_VERSION}" \
  && npm cache clean --force \
  && rm -rf /root/.npm
# /opt/cc-integrations holds one Claude Code plugin per integration, which
# the entrypoint loads per session with `claude --plugin-dir` (nothing is
# written into the persisted ~/.claude, so disabling one = not loading it):
#   context-mode/ - the npm package itself, which ships as a Claude Code
#                   plugin (`context-mode setup` installs exactly this dir).
#   codegraph/    - ours (plugins/codegraph): CodeGraph's MCP server and
#                   prompt hook, i.e. what `codegraph install` would write
#                   into the global config, plus its CLAUDE.md guidance,
#                   extracted here from that same installer so it tracks
#                   the pinned version.
COPY plugins/ /opt/cc-integrations/
RUN ln -s "$(npm root -g)/context-mode" /opt/cc-integrations/context-mode \
  && export HOME=/tmp/cg-install && mkdir -p "$HOME" && echo '{}' >"$HOME/.claude.json" \
  && codegraph install --yes --target=claude --location=global --no-permissions >/dev/null \
  && sed -n '/<!-- CODEGRAPH_START -->/,/<!-- CODEGRAPH_END -->/p' "$HOME/.claude/CLAUDE.md" \
    | sed '1d;$d' >/opt/cc-integrations/codegraph/instructions.md \
  && grep -q codegraph_explore /opt/cc-integrations/codegraph/instructions.md \
  && jq -e '.mcpServers.codegraph.args == ["serve","--mcp"]' "$HOME/.claude.json" >/dev/null \
  && jq -e '[.hooks.UserPromptSubmit[].hooks[].command] | index("codegraph prompt-hook")' \
    "$HOME/.claude/settings.json" >/dev/null \
  && rm -rf "$HOME" \
  && chmod -R a+rX /opt/cc-integrations
COPY configure-integrations.sh /usr/local/bin/cc-configure-integrations

# Snapshot the resulting ~/.claude/ (default settings) so the entrypoint can
# re-seed it into a persisted (initially empty) host mount at that same path
# — otherwise that mount would shadow it away permanently. Made
# world-readable (a+rX): it's a static local template, not sensitive, and
# the entrypoint reads it as whatever arbitrary uid the host runs the
# container as (see claude-code-docker.sh), not necessarily this image's
# own claude user.
RUN mkdir -p /opt/claude-defaults \
  && cp -a "${HOME}/.claude/." /opt/claude-defaults/ \
  && chown -R "${CLAUDE_USER}:${CLAUDE_USER}" /opt/claude-defaults \
  && chmod -R a+rX /opt/claude-defaults
COPY entrypoint.sh /usr/local/bin/claude-entrypoint.sh
RUN chmod +x /usr/local/bin/claude-entrypoint.sh /usr/local/bin/cc-configure-integrations
USER ${CLAUDE_USER}

WORKDIR /workspace

# --permission-mode auto runs every action (file edits, Bash, WebFetch, ...)
# past Claude Code's built-in classifier instead of prompting for it, since
# only explicitly bind-mounted folders are reachable here anyway; the
# classifier's own hard-deny rules (credential exfiltration, destructive ops
# outside project scope, force-pushes, etc.) still apply, unlike
# --dangerously-skip-permissions (considered and rejected: it bypasses those
# checks too, and its own docs recommend it only for sandboxes with no
# internet access — this container has normal internet access, by earlier
# explicit choice). claude-code-docker.sh overrides this default with the
# same flag plus --add-dir for every mounted folder beyond /workspace, since
# Claude Code scopes file-tool access to declared directories regardless of
# what the container itself can reach.
ENTRYPOINT ["/usr/local/bin/claude-entrypoint.sh"]
CMD ["claude", "--permission-mode", "auto"]
