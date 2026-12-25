# shellcheck shell=bash
# Sourced by bash/prompt.sh and zsh/prompt.sh. Works in bash and zsh.
# Picks the effective Starship config once at shell startup (never per prompt).
#
# Profile precedence (first match wins):
#   1. DOTFILES_PROMPT_PROFILE   session (exported in the shell or set before launching it)
#   2. ~/.config/dotfiles/prompt-profile   machine (one word, e.g. "dev")
#   3. default
# An already-set STARSHIP_CONFIG that this file did not export is a user choice and is kept.
#
# _dotfiles_starship_init <left|zsh>  -> exports STARSHIP_CONFIG; returns 1 if no usable config

_dotfiles_starship_init() {
  local variant="$1" dir="${dotdir}/starship" profile cfg pfile src stale gen_err

  if [ -n "${STARSHIP_CONFIG:-}" ] && [ "${STARSHIP_CONFIG}" != "${DOTFILES_STARSHIP_CONFIG:-}" ]; then
    return 0
  fi

  profile="${DOTFILES_PROMPT_PROFILE:-}"
  pfile="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/prompt-profile"
  if [ -z "$profile" ] && [ -r "$pfile" ]; then
    IFS= read -r profile <"$pfile" || true
  fi
  case "$profile" in
    "" | *[!A-Za-z0-9_-]*) profile=default ;;
  esac

  # (Re)generate when missing or older than any canonical source (first shell after checkout/pull);
  # setup normally does it.
  cfg="${dir}/generated/${variant}-default.toml"
  stale=0
  if [ ! -f "$cfg" ]; then
    stale=1
  else
    for src in "${dir}/base.toml" "${dir}"/profiles/*.toml; do
      [ "$src" -nt "$cfg" ] && stale=1 && break
    done
  fi
  if [ "$stale" = 1 ]; then
    if ! gen_err="$("${dotdir}/bin/configure_starship.sh" 2>&1 >/dev/null)"; then
      echo "prompt: could not regenerate Starship configs: ${gen_err}" >&2
    fi
  fi

  cfg="${dir}/generated/${variant}-${profile}.toml"
  if [ ! -f "$cfg" ]; then
    echo "prompt: unknown profile '${profile}', using default" >&2
    cfg="${dir}/generated/${variant}-default.toml"
  fi
  [ -f "$cfg" ] || return 1

  export STARSHIP_CONFIG="$cfg"
  export DOTFILES_STARSHIP_CONFIG="$cfg"
}
