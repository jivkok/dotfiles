#!/usr/bin/env bash
# COVERS: rex/configure_rex.sh
# Tests for rex/configure_rex.sh: links the dotfiles-managed Rex Lua into the
# Rex config dir when Rex is installed, preserves the user's own init.lua, is
# idempotent, and is a no-op without Rex.
#
# `rex` is a stub (the real one is not needed, and the Docker test images
# don't have it): it answers `config check` and records its arguments. $HOME
# and XDG_CONFIG_HOME are temporary.
set -uo pipefail

DOTDIR="$(cd "$(dirname "$0")/../.." && pwd -P)"
SCRIPT="$DOTDIR/rex/configure_rex.sh"

# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

ROOT_TMP="$(mktemp -d)"
trap 'rm -rf "$ROOT_TMP"' EXIT
isolate_home "$ROOT_TMP/home"
unset REX_CONFIG

STUB_BIN="$ROOT_TMP/stubbin"
mkdir -p "$STUB_BIN"
write_stub "$STUB_BIN/rex" "echo \"\$*\" >>'$ROOT_TMP/rex-calls'"
WITH_REX_PATH="$STUB_BIN:$PATH"
NO_REX_PATH="$(path_without rex "$ROOT_TMP")"

# same_content <a> <b> -- byte-for-byte equal (no cmp/diff in every image).
same_content() { [ "$(od -An -c "$1")" = "$(od -An -c "$2")" ]; }

run_script() {
  OUT="$(env "$@" bash "$SCRIPT" 2>&1)"
  STATUS=$?
}

# ── Without Rex ──────────────────────────────────────────────────────────────
log_trace "--- without rex ---"

cfg0="$ROOT_TMP/cfg0"
run_script PATH="$NO_REX_PATH" XDG_CONFIG_HOME="$cfg0"
assert_eq "no rex: exits 0" "0" "$STATUS"
assert_contains "no rex: says it skipped" "Rex not installed; skipping" "$OUT"
check_not "no rex: no config dir created" test -e "$cfg0/rex"

# ── With Rex: existing init.lua preserved, idempotent ────────────────────────
log_trace "--- with rex ---"

cfg="$ROOT_TMP/cfg"
mkdir -p "$cfg/rex"
printf '%s\n' '-- my own config' 'rex.bind("ctrl+shift+x", "pane.split")' >"$cfg/rex/init.lua"
cp "$cfg/rex/init.lua" "$ROOT_TMP/init.lua.orig"

run_script PATH="$WITH_REX_PATH" XDG_CONFIG_HOME="$cfg"
assert_eq "first run: exits 0" "0" "$STATUS"
check "first run: wt.lua linked into the Rex config dir" test -L "$cfg/rex/wt.lua"
assert_eq "first run: link points at the repo's rex/wt.lua" "$DOTDIR/rex/wt.lua" "$(readlink "$cfg/rex/wt.lua")"
check "first run: init.lua unchanged" same_content "$cfg/rex/init.lua" "$ROOT_TMP/init.lua.orig"
check "first run: ran rex config check without autostarting a server" \
  grep -qxF -- "--autostart=false config check" "$ROOT_TMP/rex-calls"

snapshot() { find "$cfg/rex" -mindepth 1 | sort; }
before="$(snapshot)"
run_script PATH="$WITH_REX_PATH" XDG_CONFIG_HOME="$cfg"
assert_eq "second run: exits 0" "0" "$STATUS"
assert_eq "second run: no new files (no backups, no duplicates)" "$before" "$(snapshot)"
check "second run: init.lua still unchanged" same_content "$cfg/rex/init.lua" "$ROOT_TMP/init.lua.orig"

# A failing config check is reported, not fatal.
write_stub "$STUB_BIN/rex" "exit 1"
run_script PATH="$WITH_REX_PATH" XDG_CONFIG_HOME="$cfg"
assert_eq "broken user init.lua: still exits 0" "0" "$STATUS"
assert_contains "broken user init.lua: warns" "reported a problem" "$OUT"
write_stub "$STUB_BIN/rex" "exit 0"

# ── macOS: app-bundle rex symlinked into ~/.local/bin ────────────────────────
if [ "$(uname -s)" = Darwin ]; then
  log_trace "--- app-bundle rex (macOS) ---"
  bundle="$ROOT_TMP/bundle"
  mkdir -p "$bundle"
  write_stub "$bundle/rex" "echo \"\$*\" >>'$ROOT_TMP/rex-calls'"
  cfg2="$ROOT_TMP/xdg-bundle"
  run_script PATH="$NO_REX_PATH" XDG_CONFIG_HOME="$cfg2" REX_APP_BIN="$bundle/rex"
  assert_eq "bundle: exits 0" "0" "$STATUS"
  assert_eq "bundle: ~/.local/bin/rex points at the bundle binary" "$bundle/rex" "$(readlink "$HOME/.local/bin/rex")"
  check "bundle: wt.lua linked" test -L "$cfg2/rex/wt.lua"
  run_script PATH="$NO_REX_PATH" XDG_CONFIG_HOME="$cfg2" REX_APP_BIN="$bundle/rex"
  assert_eq "bundle: second run exits 0" "0" "$STATUS"
  assert_eq "bundle: second run keeps the symlink" "$bundle/rex" "$(readlink "$HOME/.local/bin/rex")"
fi

# ── REX_CONFIG elsewhere ─────────────────────────────────────────────────────
log_trace "--- REX_CONFIG ---"

custom="$ROOT_TMP/custom-rex"
run_script PATH="$WITH_REX_PATH" XDG_CONFIG_HOME="$ROOT_TMP/unused" REX_CONFIG="$custom/my.lua"
assert_eq "REX_CONFIG: exits 0" "0" "$STATUS"
check "REX_CONFIG: wt.lua linked next to the configured file" test -L "$custom/wt.lua"
check_not "REX_CONFIG: default config dir left alone" test -e "$ROOT_TMP/unused/rex"
check_not "REX_CONFIG: config file itself not created" test -e "$custom/my.lua"

finish_test
