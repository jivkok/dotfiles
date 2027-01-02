# shellcheck shell=bash
# Sourced by Bash and Zsh, including minimal deployments without Starship.
# Recompute in each shell so an inherited separator cannot override its context.
if [ -n "${REX_BLOCK:-}" ]; then
  DOTFILES_PROMPT_SEPARATOR='󱙝'
elif [ -n "${SSH_CONNECTION:-}${SSH_CLIENT:-}${SSH_TTY:-}" ]; then
  DOTFILES_PROMPT_SEPARATOR='⇄'
else
  DOTFILES_PROMPT_SEPARATOR='@'
fi
export DOTFILES_PROMPT_SEPARATOR
