#!/usr/bin/env bash
# Configuring Docker
set -uo pipefail

dotdir="$(cd "$(dirname "$0")/.." && pwd)"
source "$dotdir/setup/setup_functions.sh"

# Runs a shared install_or_upgrade_* helper and exits on real failure.
# The helpers return 0 (installed/upgraded), 1 (already current) or >=2 (error).
ensure_package() {
  local result=0
  "$@" || result=$?
  if ((result > 1)); then
    log_error "Failed to install or upgrade: ${*:2}"
    exit "$result"
  fi
}

# Writes the Docker apt repository (deb822 format) and its signing key.
# https://docs.docker.com/engine/install/debian/ and .../ubuntu/
configure_apt_repository() {
  local distro suite arch key_file legacy sources entry
  # shellcheck disable=SC1091
  source /etc/os-release
  case "$ID" in
    ubuntu) distro=ubuntu; suite="${UBUNTU_CODENAME:-$VERSION_CODENAME}" ;;
    debian) distro=debian; suite="$VERSION_CODENAME" ;;
    *)
      if [[ -n "${UBUNTU_CODENAME:-}" ]]; then
        distro=ubuntu
        suite="$UBUNTU_CODENAME"
      else
        log_error "Cannot determine the Docker repository for distro: $ID"
        exit 1
      fi
      ;;
  esac
  arch="$(dpkg --print-architecture)"
  key_file=/etc/apt/keyrings/docker.asc
  legacy=/etc/apt/sources.list.d/docker.list
  sources=/etc/apt/sources.list.d/docker.sources
  entry="deb [arch=$arch signed-by=$key_file] https://download.docker.com/linux/$distro $suite stable"

  # Only migrate the single entry written by the previous installer.
  if [[ -f "$legacy" && "$(cat "$legacy")" != "$entry" ]]; then
    log_error "$legacy has custom content. Move it aside (or delete it) so the managed $sources is the only Docker repository, then rerun."
    exit 1
  fi

  sudo install -m 0755 -d /etc/apt/keyrings || exit 1
  if [[ ! -s "$key_file" ]]; then
    curl -fsSL "https://download.docker.com/linux/$distro/gpg" -o "$workdir/docker.asc" || exit 1
    sudo install -m 0644 "$workdir/docker.asc" "$key_file" || exit 1
  fi
  sudo chmod a+r "$key_file"

  if [[ ! -s "$sources" ]]; then
    cat > "$workdir/docker.sources" <<EOF
Types: deb
URIs: https://download.docker.com/linux/$distro
Suites: $suite
Components: stable
Architectures: $arch
Signed-By: $key_file
EOF
    sudo install -m 0644 "$workdir/docker.sources" "$sources" || exit 1
  fi
  if [[ -f "$legacy" ]]; then
    sudo mv --backup=numbered "$legacy" "$legacy.bak"
  fi
}

install_debian_docker() {
  local pkg
  local -a engine=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  local -a conflicts=()

  # Unofficial packages that conflict with Docker's own (from the Docker docs).
  for pkg in docker.io docker-compose docker-compose-v2 docker-doc docker-buildx podman-docker containerd runc; do
    if [[ "$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null)" == installed ]]; then
      conflicts+=("$pkg")
    fi
  done

  sudo apt-get update -qq
  ensure_package install_or_upgrade_apt_package ca-certificates
  ensure_package install_or_upgrade_apt_package curl
  configure_apt_repository
  sudo apt-get update -qq || exit 1

  if ((${#conflicts[@]})); then
    # One apt transaction (`pkg-` removes pkg): if the install cannot be
    # resolved or downloaded, nothing is removed and the host keeps its engine.
    log_trace "Replacing conflicting packages: ${conflicts[*]}"
    local -a removals=()
    for pkg in "${conflicts[@]}"; do removals+=("${pkg}-"); done
    sudo apt-get install -y -qq "${engine[@]}" "${removals[@]}" || exit 1
  fi

  # Install what is missing and upgrade what is present.
  for pkg in "${engine[@]}"; do
    ensure_package install_or_upgrade_apt_package "$pkg"
  done
}

# https://docs.docker.com/engine/install/linux-postinstall/
configure_linux_docker() {
  local current_user primary_group root_owned
  docker --version || exit 1
  docker compose version || exit 1
  docker buildx version || exit 1

  if _has systemctl && [[ -d /run/systemd/system ]]; then
    sudo systemctl enable --now containerd.service docker.service || exit 1
    sudo docker info >/dev/null || exit 1
  else
    log_info "Systemd is unavailable. Skipping service activation and Docker daemon verification."
  fi

  current_user="$(id -un)"
  primary_group="$(id -gn)"
  sudo groupadd -f docker
  if [[ " $(id -nG "$current_user") " != *" docker "* ]]; then
    log_warning "Adding $current_user to the docker group grants root-equivalent access."
    sudo usermod -aG docker "$current_user"
    log_info "Log out and back in to use Docker without sudo."
  fi
  if [[ -d "$HOME/.docker" && ! -L "$HOME/.docker" ]]; then
    root_owned="$(sudo find "$HOME/.docker" -user root -print -quit)"
    if [[ -n "$root_owned" ]]; then
      sudo chown -R "$current_user:$primary_group" "$HOME/.docker"
      sudo chmod -R g+rwX "$HOME/.docker"
    fi
  fi
}

log_info "Configuring Docker ..."

if $_is_debian; then
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' EXIT
  log_trace "Installing Docker (Debian/Ubuntu) ..."
  install_debian_docker

elif $_is_arch; then
  log_trace "Installing Docker (Arch) ..."
  ensure_package install_or_upgrade_pacman_package docker
  ensure_package install_or_upgrade_pacman_package docker-compose
  ensure_package install_or_upgrade_pacman_package docker-buildx

elif $_is_osx; then
  log_trace "Installing Docker (macOS) ..."
  # `docker` is a deprecated alias of the `docker-desktop` cask.
  ensure_package install_or_upgrade_cask_package docker-desktop

else
  log_error "Unsupported OS: ${_OS}"
  exit 1
fi

if $_is_linux; then
  configure_linux_docker
fi

log_info "Configuring Docker done."
