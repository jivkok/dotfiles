#!/usr/bin/env bash
# Configure Rex (https://rex.sh) for the dotfiles' worktree workflow.
#
# Rex itself is not installed here: it is a preview release that needs an
# account login, so installing it stays a deliberate, documented step (see
# docs/worktrees.md). On a machine with Rex this links the dotfiles-managed
# Lua into Rex's configuration directory; without Rex it does nothing and tmux
# keeps working as before. Never reinstalls or upgrades Rex, and never touches
# the user's own init.lua (the wt backend runs rex/wt.lua by path with
# `rex do`, so no init.lua hook is needed).
#
# On macOS the app keeps `rex` inside its bundle and only puts it on PATH in
# terminals Rex itself starts, so this also symlinks it into ~/.local/bin to
# make it (and so `wt`) work in every terminal.
#
# Not run by setup.sh: run it by hand once Rex is installed.
# Idempotent: re-running leaves an already-correct symlink alone.

dotdir="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$dotdir/setup/setup_functions.sh"

# macOS: expose the app-bundle binary on PATH (see header). Overridable for tests.
rex_app_bin="${REX_APP_BIN:-$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex}"
if $_is_osx && [ -x "$rex_app_bin" ]; then
  make_symlink "$rex_app_bin" "$HOME/.local/bin" rex
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$PATH:$HOME/.local/bin" ;; esac
fi

if ! _has rex; then
  log_info "Rex not installed; skipping Rex configuration (tmux is unaffected). Install: https://rex.sh"
  exit 0
fi

log_info "Configuring Rex ..."

# Rex reads $REX_CONFIG when set, else rex/init.lua under $XDG_CONFIG_HOME or
# ~/.config (macOS and Linux alike) -- keep our files next to that file.
if [ -n "${REX_CONFIG:-}" ]; then
  rex_config_dir="$(dirname -- "$REX_CONFIG")"
else
  rex_config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
fi

make_symlink "$dotdir/rex/wt.lua" "$rex_config_dir"

# Reads the config file only; no server needed (and none is started).
if rex --autostart=false config check >/dev/null 2>&1; then
  log_trace "Rex config check passed."
else
  log_warning "'rex config check' reported a problem with your Rex init.lua (not managed by dotfiles)."
fi

log_info "Configuring Rex done."
