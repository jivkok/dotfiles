#!/usr/bin/env bash
# REQUIRES: starship git
# shellcheck disable=SC1007,SC2016,SC2043  # STARSHIP_SHELL= (empty on purpose); single-quoted literals are Starship format strings
# COVERS: sh/prompt-separator.sh starship/base.toml bin/configure_starship.sh starship/select.sh bin/font-has-glyphs.py bash/prompt.sh zsh/prompt.sh
# Starship prompt: generated configs (explicit module lists, no unknown keys), OS icons, Git status
# rendering, exit code / duration, profile selection precedence, native fallback, and static checks of
# the Windows PowerShell integration (runtime PowerShell 5.1/7 is not exercisable on Linux).
set -euo pipefail

DOTDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../testlib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
isolate_home "$tmp/home"
gen="$tmp/generated"
export DOTFILES_STARSHIP_GENERATED_DIR="$gen"
TUX=$''; APPLE=$''; WIN=$''

# render <config> [starship prompt args...] — prompt text without ANSI escapes
render() {
  local cfg="$1"; shift
  # shellcheck source=../../sh/prompt-separator.sh
  source "$DOTDIR/sh/prompt-separator.sh"
  STARSHIP_CONFIG="$cfg" STARSHIP_SHELL= starship prompt "$@" 2>&1 | sed -E $'s/\x1b\\[[0-9;]*m//g'
}
fmt_of() { grep -E '^format = ' "$1" | head -1; }
render_right() { STARSHIP_CONFIG="$1" STARSHIP_SHELL= starship prompt --right 2>&1 | sed -E $'s/\x1b\\[[0-9;]*m//g'; }

# ── Generation ─────────────────────────────────────────────────────────────────
log_trace "--- generation ---"
run_capture "$DOTDIR/bin/configure_starship.sh"
assert_eq "generate: exit code" "0" "$rc"
for v in left zsh; do for p in default dev infra; do assert_file_exists "$gen/$v-$p.toml"; done; done
check "generate: --check is clean after generation" "$DOTDIR/bin/configure_starship.sh" --check
before="$(cksum <"$gen/left-default.toml")"; touch -t 200101010000 "$gen/left-default.toml"
"$DOTDIR/bin/configure_starship.sh"
assert_eq "generate: idempotent (content unchanged on re-run)" "$before" "$(cksum <"$gen/left-default.toml")"
check "generate: re-run refreshes mtime of an unchanged file" test "$(stat -c %Y "$gen/left-default.toml" 2>/dev/null || stat -f %m "$gen/left-default.toml")" -gt 1000000000
echo "# stale" >> "$gen/left-default.toml"
check_not "generate: --check detects stale output" "$DOTDIR/bin/configure_starship.sh" --check
"$DOTDIR/bin/configure_starship.sh"
check "generate: stale output repaired" "$DOTDIR/bin/configure_starship.sh" --check

# ── Config validity and module allowlists ──────────────────────────────────────
log_trace "--- config validity ---"
for f in "$gen"/*.toml; do
  name="$(basename "$f")"
  run_capture env STARSHIP_CONFIG="$f" starship prompt
  assert_eq "$name: renders" "0" "$rc"
  assert_not_contains "$name: no warnings/unknown keys" "arning" "$out"
  assert_not_contains "$name: no unknown keys" "nknown" "$out"
done
for v in left zsh; do
  fmt="$(fmt_of "$gen/$v-default.toml")"
  assert_not_contains "$v default: format is an explicit list (no \$all)" '$all' "$fmt"
  for m in python nodejs dotnet golang rust java kubernetes azure aws docker_context; do
    assert_not_contains "$v default: optional module $m excluded" "\$$m" "$fmt"
  done
  assert_contains "$v dev: includes \$python" '$python' "$(fmt_of "$gen/$v-dev.toml")"
  assert_not_contains "$v dev: excludes \$kubernetes" '$kubernetes' "$(fmt_of "$gen/$v-dev.toml")"
  assert_contains "$v infra: includes \$kubernetes" '$kubernetes' "$(fmt_of "$gen/$v-infra.toml")"
done
# Disabled-by-default modules must not appear in the default config at all
check_not "default config does not configure aws/azure/kubernetes" grep -E '^\[(aws|azure|kubernetes)\]' "$gen/left-default.toml"
check "zsh config has right_format with git modules" grep -q '^right_format = ".*git_status' "$gen/zsh-default.toml"
check_not "left config has no right_format" grep -q '^right_format' "$gen/left-default.toml"

# ── OS icons ───────────────────────────────────────────────────────────────────
log_trace "--- OS icons ---"
icons="$(awk '/^\[os.symbols\]/{f=1;next} /^\[/{f=0} f&&/^[A-Za-z]+ = /{split($0,a,"\"");print a[2]}' "$DOTDIR/starship/base.toml" | LC_ALL=C sort -u)"
assert_eq "os.symbols: exactly three distinct icons" "3" "$(printf "%s\n" "$icons" | grep -c .)"
for i in "$TUX" "$APPLE" "$WIN"; do assert_contains "os.symbols: icon $(printf '%s' "$i" | od -An -tx1 | tr -d ' \n') present" "$i" "$icons"; done
assert_eq "os.symbols: Macos is Apple" "$APPLE" "$(grep -E '^Macos = ' "$DOTDIR/starship/base.toml" | cut -d'"' -f2)"
assert_eq "os.symbols: Windows is Windows" "$WIN" "$(grep -E '^Windows = ' "$DOTDIR/starship/base.toml" | cut -d'"' -f2)"
for d in Ubuntu Debian Arch Fedora Alpine NixOS Raspbian Linux Unknown; do
  assert_eq "os.symbols: $d is Tux" "$TUX" "$(grep -E "^$d = " "$DOTDIR/starship/base.toml" | cut -d'"' -f2)"
done
unset SSH_CONNECTION SSH_CLIENT SSH_TTY REX_BLOCK
for v in left zsh; do
  cfg="$gen/$v-default.toml"
  local_prompt="$(render "$cfg")"
  ssh_prompt="$(SSH_CONNECTION="192.0.2.1 1234 192.0.2.2 22" render "$cfg")"
  host_re="[^[:space:]] @ [$TUX$APPLE$WIN][^[:space:]]"
  if [[ "$local_prompt" =~ $host_re ]]; then
    ok "$v: OS icon directly precedes hostname"
  else
    fail "$v: unexpected local layout: $local_prompt"
  fi
  assert_eq "$v: SSH divider" "${local_prompt/ @ / ⇄ }" "$ssh_prompt"
  assert_eq "$v: SSH_CLIENT" "$ssh_prompt" "$(SSH_CLIENT="192.0.2.1 1234 22" render "$cfg")"
  assert_eq "$v: SSH_TTY" "$ssh_prompt" "$(SSH_TTY=/dev/pts/1 render "$cfg")"
  assert_eq "$v: Rex divider" "${local_prompt/ @ / 󱙝 }" "$(REX_BLOCK=block1 render "$cfg")"
  assert_eq "$v: SSH and Rex" "${local_prompt/ @ / 󱙝 }" "$(SSH_CONNECTION=test REX_BLOCK=block1 render "$cfg")"
done

# ── Git status ─────────────────────────────────────────────────────────────────
log_trace "--- git ---"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
repo="$tmp/repo"; origin="$tmp/origin.git"
git init -q --bare -b main "$origin"
git init -q -b main "$repo"; cd "$repo"
echo a > a; echo b > b; echo c > c; git add -A; git commit -qm init
git remote add origin "$origin"; git push -q -u origin main
L="$gen/left-default.toml"

out="$(render "$L" --status=0)"
assert_contains "clean repo: branch shown" ":main" "$out"
for sym in '±' '?' '✘' '»' '=' '⇡' '⇣' '+1' '$1' '✗'; do assert_not_contains "clean repo: no '$sym'" "$sym" "$out"; done

echo x >> a; echo n > new; git rm -q c; git mv b b2; echo y >> b2; git add b2
echo z >> a
git stash -q; echo x >> a; echo n > new; git stash -q -u 2>/dev/null || true
echo q >> a; echo n > new; git rm -q c 2>/dev/null || true; git add new; echo u > untracked
out="$(render "$L")"
assert_contains "dirty: modified count" "±1" "$out"
assert_contains "dirty: staged count" "+" "$out"
assert_contains "dirty: untracked count" "?1" "$out"
assert_contains "dirty: stash count" '$' "$out"
git reset -q --hard; git clean -qfd; git stash clear

echo m > m; git add m; git commit -qm local
out="$(render "$L")"
assert_contains "ahead: ⇡1" "⇡1" "$out"
git push -q
git clone -q "$origin" "$tmp/other"; (cd "$tmp/other"; echo o > o; git add o; git commit -qm other; git push -q)
git fetch -q
out="$(render "$L")"
assert_contains "behind: ⇣1" "⇣1" "$out"
echo l > l; git add l; git commit -qm l2
out="$(render "$L")"
assert_contains "diverged: ahead count" "⇡1" "$out"
assert_contains "diverged: behind count" "⇣1" "$out"

git checkout -q -b noup
out="$(render "$L")"
assert_contains "no upstream: branch shown" ":noup" "$out"
assert_not_contains "no upstream: no ahead" "⇡" "$out"
assert_not_contains "no upstream: no behind" "⇣" "$out"

git checkout -q --detach
out="$(render "$L")"
assert_contains "detached HEAD: short hash shown" "($(git rev-parse --short HEAD))" "$out"
git checkout -q main

git worktree add -q "$tmp/wt" -b wtbranch
out="$(cd "$tmp/wt" && render "$L")"
assert_contains "worktree: branch shown" ":wtbranch" "$out"

git checkout -q -b conf1; echo 1 > a; git commit -qam c1
git checkout -q main; echo 2 > a; git commit -qam c2
git merge conf1 >/dev/null 2>&1 || true
out="$(render "$L")"
assert_contains "merge: state shown" "MERGING" "$out"
assert_contains "merge: conflicted count" "=1" "$out"
git merge --abort
cd "$DOTDIR"

# ── Exit status and duration ───────────────────────────────────────────────────
log_trace "--- exit status / duration ---"
cd "$tmp"
assert_contains "failed command shows exit code" "✗ 2" "$(render "$L" --status=2)"
assert_not_contains "successful command shows no exit code" "✗" "$(render "$L" --status=0)"
assert_contains "duration >= 5s shown" "7s" "$(render "$L" --cmd-duration=7000)"
assert_not_contains "duration < 5s hidden" "4s" "$(render "$L" --cmd-duration=4000)"
assert_contains "exit marker: elevated shows #" "#" "$(DOTFILES_ELEVATED=1 render "$L")"

# ── zsh right-side Git ─────────────────────────────────────────────────────────
log_trace "--- zsh right prompt ---"
cd "$repo"
assert_contains "zsh: git on the right" ":main" "$(render_right "$gen/zsh-default.toml")"
assert_not_contains "zsh: git not on the left" ":main" "$(render "$gen/zsh-default.toml")"
cd "$DOTDIR"

# ── Profile selection (starship/select.sh) ─────────────────────────────────────
log_trace "--- profile selection ---"
select_cfg() { # select_cfg <variant> [env assignments...]; prints the chosen STARSHIP_CONFIG basename
  local variant="$1"; shift
  env -i HOME="$HOME" PATH="$PATH" DOTFILES_STARSHIP_GENERATED_DIR="$gen" "$@" \
    bash -c "dotdir='$DOTDIR'; source '$DOTDIR/starship/select.sh'; _dotfiles_starship_init $variant 2>&1; basename \"\${STARSHIP_CONFIG:-none}\""
}
assert_eq "default profile" "left-default.toml" "$(select_cfg left)"
assert_eq "zsh variant" "zsh-default.toml" "$(select_cfg zsh)"
mkdir -p "$HOME/.config/dotfiles"; echo dev > "$HOME/.config/dotfiles/prompt-profile"
assert_eq "machine profile" "left-dev.toml" "$(select_cfg left)"
assert_eq "session overrides machine" "left-infra.toml" "$(select_cfg left DOTFILES_PROMPT_PROFILE=infra)"
assert_contains "unknown profile warns" "unknown profile 'nope'" "$(select_cfg left DOTFILES_PROMPT_PROFILE=nope)"
assert_eq "unknown profile falls back to default" "left-default.toml" "$(select_cfg left DOTFILES_PROMPT_PROFILE=nope | tail -1)"
assert_eq "malformed profile name falls back" "left-default.toml" "$(select_cfg left 'DOTFILES_PROMPT_PROFILE=../x' | tail -1)"
echo "../../etc" > "$HOME/.config/dotfiles/prompt-profile"
assert_eq "malformed machine profile falls back" "left-default.toml" "$(select_cfg left)"
rm -f "$HOME/.config/dotfiles/prompt-profile"
assert_eq "explicit user STARSHIP_CONFIG is kept" "mine.toml" "$(select_cfg left STARSHIP_CONFIG=/x/mine.toml)"
assert_eq "own exported config is re-selected (nested shell)" "left-infra.toml" \
  "$(select_cfg left STARSHIP_CONFIG="$gen/left-default.toml" DOTFILES_STARSHIP_CONFIG="$gen/left-default.toml" DOTFILES_PROMPT_PROFILE=infra)"
# generated dir missing: generated on first use
rm -rf "$gen"
assert_eq "missing generated configs are created at startup" "left-default.toml" "$(select_cfg left)"

# ── Native fallback without starship ───────────────────────────────────────────
log_trace "--- fallback ---"
nostar="$tmp/nostar"; mkdir -p "$nostar"
for t in bash env uname tput which dirs cat dirname basename sed; do p="$(command -v "$t" 2>/dev/null || true)"; [[ -x "$p" ]] && ln -sf "$p" "$nostar/$t"; done
run_capture env -i HOME="$HOME" PATH="$nostar" DOTFILES_STARSHIP_GENERATED_DIR="$gen" \
  "$nostar/bash" -c "dotdir='$DOTDIR'; source '$DOTDIR/bash/prompt.sh'; echo \"PC=\${PROMPT_COMMAND:-}\"; precmd >/dev/null; echo \"PS1=\$PS1\""
assert_contains "bash without starship: native prompt command installed" "PC=precmd" "$out"
assert_contains "bash without starship: PS1 built" "PS1=" "$out"
assert_not_contains "bash without starship: no Nerd Font glyph" "$TUX" "$out"

assert_contains "local bash divider" " @ " "$out"
run_capture env -i HOME="$HOME" PATH="$nostar" SSH_TTY=/dev/pts/1 REX_BLOCK=block1 TERM=xterm \
  "$nostar/bash" -c 'dotdir=$1; source "$dotdir/bash/prompt.sh"; precmd >/dev/null; echo "$PS1"' _ "$DOTDIR"
assert_contains "SSH and Rex bash divider" " 󱙝 " "$out"

if command -v zsh >/dev/null 2>&1; then
  for theme in plain omz; do
    for marker in '' '⇄' '󱙝' '⇄󱙝'; do
      run_capture env -i HOME="$HOME" PATH="$nostar" SSH_CLIENT="${marker%󱙝}" REX_BLOCK="${marker#⇄}" "$(command -v zsh)" -fc '
        dotdir=$1
        if [[ $2 == omz ]]; then
          ZSH=$HOME ZSH_CACHE_DIR=$HOME ZSH_CUSTOM=$HOME SHORT_HOST=test
        fi
        source "$dotdir/zsh/prompt.sh"
        print -r -- "$PROMPT"
        print -r -- "$RPROMPT"
      ' _ "$DOTDIR" "$theme"
      case "$marker" in
        *󱙝) expected=󱙝 ;;
        ⇄) expected=⇄ ;;
        *) expected=@ ;;
      esac
      assert_contains "zsh $theme divider" " $expected " "$out"
      assert_not_contains "zsh $theme right prompt has no SSH marker" "⇄" "${out##*$'\n'}"
    done
  done
fi

# ── Glyph checker ──────────────────────────────────────────────────────────────
log_trace "--- font glyph checker ---"
if command -v python3 >/dev/null 2>&1; then
  run_capture python3 -I "$DOTDIR/bin/font-has-glyphs.py"
  assert_eq "font-has-glyphs: usage exit code" "2" "$rc"
  for f in /usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf; do
    if [[ -f "$f" ]]; then
      check "font-has-glyphs: finds ASCII in a real font" python3 -I "$DOTDIR/bin/font-has-glyphs.py" "$f" A '$'
      check_not "font-has-glyphs: reports a missing glyph" python3 -I "$DOTDIR/bin/font-has-glyphs.py" "$f" U+F17C
    fi
  done
  nf="${DOTFILES_FONTS_DIR:-$DOTDIR/fonts}/InconsolataNerdFont-Regular.ttf"
  if [[ -f "$nf" ]]; then
    check "Nerd Font has OS, branch, clock and Rex glyphs" python3 -I "$DOTDIR/bin/font-has-glyphs.py" "$nf" U+F179 U+F17C U+F17A U+E0A0 U+F017 U+F165D ± ✘ »
  else
    log_trace "SKIP: $nf not installed; glyph coverage not checked"
  fi
fi

# ── Windows PowerShell integration (static) ────────────────────────────────────
log_trace "--- windows (static) ---"
ps="$DOTDIR/windows/SetEnv.ps1"; sp="$DOTDIR/setup/setup.ps1"
assert_file_content "$ps" 'DOTFILES_PROMPT_SEPARATOR'
assert_file_content "$ps" "Get-Command starship"
assert_file_content "$ps" "starship init powershell"
assert_file_content "$ps" "function prompt {"
assert_file_content "$ps" "Invoke-Starship-PreCommand"
assert_file_content "$ps" "WindowTitle"
assert_file_content "$ps" "DOTFILES_ELEVATED"
assert_file_content "$ps" "EnablePromptStatus = \$false"
check_not "SetEnv.ps1: no PowerShell 7-only operators (5.1 compatible)" grep -nE '\?\?|\?\.|\) \? ' "$ps"
starship_line="$(grep -n 'starship init powershell' "$ps" | head -1 | cut -d: -f1)"
zoxide_line="$(grep -n 'zoxide init' "$ps" | head -1 | cut -d: -f1)"
if [[ "$starship_line" -lt "$zoxide_line" ]]; then ok "Starship init precedes zoxide hook"; else fail "zoxide must be initialised after Starship"; fi
assert_file_content "$sp" "InstallChocolateyPackage 'starship'"
assert_file_content "$sp" "InconsolataNerdFont-Regular.ttf"
assert_file_content "$sp" "Write-StarshipConfig"
assert_file_content "$sp" "InstallChocolateyPackage 'poshgit'"
if command -v pwsh >/dev/null 2>&1; then
  for f in "$ps" "$sp"; do
    run_capture pwsh -NoProfile -Command "\$e=\$null; [void][System.Management.Automation.Language.Parser]::ParseFile('$f',[ref]\$null,[ref]\$e); if(\$e){\$e|Out-String; exit 1}"
    assert_eq "$(basename "$f"): parses in PowerShell" "0" "$rc"
  done
else
  log_trace "SKIP: pwsh not available; PowerShell parse check not run"
fi
