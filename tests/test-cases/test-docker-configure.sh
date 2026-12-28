#!/usr/bin/env bash
# REQUIRES: docker
# COVERS: docker/configure_docker.sh
set -euo pipefail

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

# ── Runtime ────────────────────────────────────────────────────────────────────
log_trace "--- configure_docker.sh: runtime ---"

assert_cmd docker

# ── Docker version ─────────────────────────────────────────────────────────────
log_trace "--- configure_docker.sh: docker version ---"

docker_version=$(docker --version 2>/dev/null | sed 's/Docker version //' | cut -d',' -f1)
docker_major=$(echo "$docker_version" | cut -d. -f1)
if [[ "$docker_major" -ge 20 ]]; then
  ok "docker version is acceptable: ${docker_version}"
else
  fail "docker version is too old (expected >= 20): ${docker_version}"
fi

# ── Docker Compose plugin ──────────────────────────────────────────────────────
log_trace "--- configure_docker.sh: docker compose plugin ---"

if docker compose version >/dev/null 2>&1; then
  ok "docker compose plugin available"
else
  fail "docker compose plugin not available"
fi

# ── Linux post-install ─────────────────────────────────────────────────────────
if [[ "$(uname -s)" = "Linux" ]]; then
  log_trace "--- configure_docker.sh: linux post-install ---"

  if docker buildx version >/dev/null 2>&1; then
    ok "docker buildx plugin available"
  else
    fail "docker buildx plugin not available"
  fi

  if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
    for service in containerd.service docker.service; do
      if systemctl is-enabled --quiet "$service" && systemctl is-active --quiet "$service"; then
        ok "$service enabled and active"
      else
        fail "$service must be enabled and active"
      fi
    done
    if docker info >/dev/null 2>&1 || sudo -n docker info >/dev/null 2>&1; then
      ok "Docker daemon reachable"
    else
      fail "Docker daemon unreachable. Check service status and refresh group membership."
    fi
  fi

  # Opt in because the image may need to be pulled from Docker Hub.
  if [[ "${DOTFILES_TEST_DOCKER_HELLO_WORLD:-0}" == 1 ]]; then
    if docker run --rm hello-world; then
      ok "Docker ran hello-world"
    else
      fail "Docker could not run hello-world"
    fi
  fi

  if getent group docker >/dev/null 2>&1; then
    ok "docker group exists"
  else
    fail "docker group not found"
  fi

  if id -nG "${USER:-$(id -un)}" | grep -w docker >/dev/null; then
    ok "user is in docker group"
  else
    fail "user is not in docker group"
  fi
fi

# ── Summary ───────────────────────────────────────────────────────────────────
finish_test
