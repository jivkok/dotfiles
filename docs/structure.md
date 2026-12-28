# Repo Structure

## Top-level layout
- `setup/` — orchestration and shared helpers (authoritative)
- `sh/` — shell environment library, sourced at shell startup via `sh/setenv.sh`. Includes paths, env exports, common aliases and functions
- `osx/` — macOS-specific dotfiles and macOS setup script(s)
- `linux/` — distro-specific package install scripts (Debian/Arch)
- `windows/` — PowerShell environment + Windows-specific config
- `misc/` — dotfiles symlinked into `$HOME` (files starting with `.`)
- `{docker, dotnet, fzf, git, go, nodejs, python, rex, vim, tmux, zsh}/` — component-specific configuration and installers
- `bin/worktrees.sh` (`wt`) — Git worktree tasks with tmux or Rex workspaces; window templates in `bin/wt-templates/`, agents in `bin/wt-agents.conf`, Rex backend in `bin/worktrees-rex.sh` + `rex/wt.lua` — see `docs/worktrees.md`
- `bin/tmux-helper.py` — cross-platform (Linux/macOS/Windows psmux) tmux helper: `status-ip`, `status-cpu`, `status-docker`, `session-save`, `session-restore`. `tmux/.tmux.conf` is shared; `tmux/tmux.unix.conf` / `tmux/tmux.windows.conf` hold OS-specific clipboard settings and the `@th` option (the command that runs the helper: `python3` on unix, `python` on Windows). The fragment is chosen by `TMUX_PLATFORM` (set to `windows` to load `tmux.windows.conf`; unset or any other value loads `tmux.unix.conf`). The `#{?…}` ternary is the one `%if` form both tmux and psmux evaluate identically. The config reaches the fragments and the helper through `$DOTFILES` (defaulting to `~/dotfiles` if tmux was started without it), so neither is linked into `~/bin` or `$HOME`. On Windows, `setup/setup.ps1` generates `~/.psmux.conf` with the absolute repo path written literally (psmux does not expand variables there), `TMUX_PLATFORM=windows`, and a `source-file` of `tmux/.tmux.conf`; the repo is assumed to be at `~/dotfiles`.

## Repo location

Two names, with separate responsibilities:

- **`DOTFILES` — the external setting.** Default `~/dotfiles`. It is the only exported variable and the only one read from outside. Only the shell bootstraps (`bash/.bashrc`, `zsh/.zshrc`) and `setup/setup.ps1` use it.
- **`dotdir` — the internal value: the repo root as the running code knows it.** It is never exported and never read from the environment.
  - *Executables* (`setup/`, the `configure_*.sh` installers, `bin/`) derive it from their own location — `dotdir="$(cd "$(dirname "$0")/.." && pwd)"` — so they work run on their own or from setup, and an external `DOTFILES` never overrides them.
  - *Sourced files* (`sh/`, `bash/`, `zsh/`, `docker/docker.sh`, …) cannot find their own location, so they use `$dotdir`, which the bootstrap sets once from `DOTFILES`: `export DOTFILES="${DOTFILES:-$HOME/dotfiles}"` followed by `dotdir="$DOTFILES"`.

Setup pins the location it ran from: `setup/configure_shell_profiles.sh` (via `set_dotfiles_root`) rewrites those two lines in `~/.bashrc` / `~/.zshrc` with `export DOTFILES="${DOTFILES:-<absolute path>}"`, so a checkout elsewhere works and an exported `DOTFILES` still wins. It also replaces lines left by older versions. `setup/setup.ps1` persists `DOTFILES` as a Windows user variable. Remote VMs stay at `~/dotfiles`.

## How it works (high level)

### Setup

#### Unix (macOS/Linux) — "full" profile
Primary orchestrator:
- `setup/setup.sh`

Flow:
1) Detect OS and applicable OS package script:
   - Debian/Ubuntu: `linux/configure_packages_debian.sh`
   - Arch: `linux/configure_packages_arch.sh`
   - macOS: `osx/configure_osx.sh`
2) Configure OS:
   - shell profiles (Bash, ZSH)
   - symlinks to misc config files (in `misc/`, `osx/`) into `$HOME`
   - configure components: `git/`, `python/`, `vim/`, `zsh/`, `tmux/`, `fzf/`, etc.

##### macOS — headless / SSH-only Macs
`osx/configure_osx.sh` still installs the full CLI toolset (Homebrew formulas, git,
vim, zsh, tmux, etc.) but skips anything GUI-only: Homebrew casks, Mac App Store
(`mas`) apps, browser installs/profile setup (`osx/configure_browsers.sh`), and
font installation into `~/Library/Fonts` (`bin/configure_fonts.sh`).

This is controlled by `_skip_gui` (`sh/helpers.sh`): auto-detected from an active
SSH session (`$SSH_CONNECTION`/`$SSH_TTY`), overridable with `DOT_SKIP_GUI=1`
(force skip) or `DOT_SKIP_GUI=0` (force GUI installs even over SSH). The gating
lives centrally in `install_cask_package`/`install_or_upgrade_cask_package`
(`setup/setup_functions.sh`) and `install_mas_package`
(`osx/configure_osx_packages.sh`), so individual install call sites don't need
per-line guards.

#### Linux remote VMs — "minimal" profile
Two scripts handle the minimal workflow:
- `setup/setup-remote-vm.sh` — on-VM entrypoint. Runs directly on the target Linux system (Linux-only; exits with error on macOS). Installs the minimal package set, sets up bash profiles (no zsh), home symlinks, locale, and tmux config. The tmux status/session helpers are a single Python script, `bin/tmux-helper.py` (stdlib only), so the remote VM needs `python3`.
- `setup/deploy-remote-vm.sh <user@host>` — local orchestrator. Rsyncs the minimal-relevant dotfiles subset (including `docker/`, since remote machines are typically servers that run Docker) to the remote host, then invokes `setup-remote-vm.sh` via SSH. Supports `-p <port>` for non-default SSH ports.

Minimal package scripts: `linux/configure_packages_minimal_debian.sh` and `linux/configure_packages_minimal_arch.sh` (auto-generated — see `docs/development.md`).

**Full vs minimal profile comparison:**

| Component | Full profile | Minimal profile |
|-----------|:------------:|:---------------:|
| Bash profile | ✓ | ✓ |
| ZSH + oh-my-zsh + Starship (`starship/`, `bin/configure_starship.sh`; see `docs/starship-prompt.md`) | ✓ | ✗ |
| Git config/identity | ✓ | ✗ |
| Vim + plugins | ✓ | ✗ |
| Tmux | ✓ (config + plugins) | ✓ (config only) |
| FZF | ✓ | ✗ |
| Python toolchain | ✓ | ✗ |
| Node.js | ✓ | ✗ |
| Go tools | ✓ | ✗ |
| Home symlinks (`misc/`) | ✓ | ✓ |
| Locale setup | ✓ | ✓ |
| Home bin (full) | ✓ | bat/fd symlinks only |
| `git pull` on run | ✓ (`DOT_PULL_DOTFILES=1`) | ✗ (rsync, no repo on VM) |
| Supported OS | macOS, Linux | Linux only |

#### Windows
Primary orchestrator: `setup/setup.ps1`

Flow:
- Install Chocolatey + packages
- Clone/pull dotfiles
- Ensure PowerShell `$PROFILE` sources `windows/SetEnv.ps1`
- Create shortcuts and apply a few system tweaks

### Shell environment bootstrapping

Bash: `bash/.bashrc`, `bash/_bash_profile`;
ZSH: `zsh/.zshrc`
Powershell: `windows/SetEnv.ps1`
DOS: `windows/SetEnv.cmd`


## Orchestration invariants

1. There are two Unix entry points:
- `setup/setup.sh` — full profile (full developer workstation). OS selection and component invocation happen here.
- `setup/setup-remote-vm.sh` — minimal profile (minimal Linux VM). Invoked remotely by `setup/deploy-remote-vm.sh`.
- Both scripts should stay readable and “glue-only”.

2. Shared helpers live in `setup/setup_functions.sh` - All scripts should source it (directly or indirectly) if they want:
- logging (`log_error`, `log_warning`, `log_info`, `log_trace`) — controlled by `LOG_LEVEL` (default: 2/info)
- package management (`install_*` for bulk scripts, `install_or_upgrade_*` for tool configure scripts)
- file operations (`download_file`, `backup_file_if_exists`, `backup_folder_if_exists`)
- symlink helpers (`make_symlink`, `make_dotfiles_symlinks`)
- `append_or_merge_file` (no duplication)
- clone/pull helper for external repos (`clone_or_update_repo`)
- OS/command detection (`_is_osx`, `_is_linux`, `_is_arch`, `_is_debian`, `_has`) — sourced from `sh/helpers.sh`

3. Shell profiles are merged, not replaced
- `setup/configure_shell_profiles.sh` merges bootstrap snippets into:
  - `~/.bash_profile`, `~/.bashrc`, `~/.zshrc`
- Do not switch this to a symlink approach unless you redesign the repo’s “local customization” story.

4. Home symlinks are restricted to dotfiles
- `setup/configure_home_symlinks.sh` links `misc/.*` into `$HOME`.
- Keep `misc/` limited to files that are safe to globally link.

5. Component scripts should be runnable in isolation
- Each `*/configure_*.sh` should:
  - detect OS
  - install dependencies
  - link or merge configs
  - exit cleanly if unsupported

## Where to add things
- New OS-only setup? Put it in `osx/`, `linux/`, or `windows/` and call it from orchestrator.
- New cross-platform component? Create `toolname/configure_toolname.sh` and invoke it from `setup/setup.sh`.
- New global dotfile? Add to `misc/` (only if it’s a `.*` file intended for `$HOME`).
