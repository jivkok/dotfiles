# Starship prompt

Starship is the primary prompt on macOS, Linux and Windows. The native prompts (bash `precmd`, zsh `PROMPT`, PowerShell `prompt`) remain as fallbacks and are used when `starship`, a generated config, or its init is unavailable. The Rex separator requires a Nerd Font. Otherwise the native prompts have no Nerd Font dependency and do not aim at feature parity.

## Layout

```
starship/base.toml          canonical module settings (single source of truth)
starship/profiles/<p>.toml  optional overlay; first line `# modules: $a$b` lists the extra modules
starship/select.sh          sourced by bash/prompt.sh and zsh/prompt.sh: picks the config once at startup
bin/configure_starship.sh   assembles starship/generated/{left,zsh}-<profile>.toml (gitignored)
windows/SetEnv.ps1          PowerShell: same selection rules, `starship init powershell`
```

`configure_starship.sh` writes `format` explicitly (never `$all`) so only the listed modules are evaluated, and `right_format` for zsh. It runs from `setup/setup.sh`, `setup/setup.ps1` (via Git for Windows bash) and, if the generated files are missing, once at shell startup. It never runs per prompt. `--check` exits 1 if outputs are stale.

| Variant | Used by | Git information |
|---|---|---|
| `left-*.toml` | bash, PowerShell | left prompt |
| `zsh-*.toml` | zsh | `right_format` (as before) |

Default prompt: `user @ <os-icon>host : dir <git> <duration> <exit-code>` then `$`. Modules: username, hostname, os, directory, git_branch, git_commit (detached HEAD), git_state, git_status, cmd_duration (≥ 5 s), status (non-zero only), env_var `DOTFILES_ELEVATED` (set by `SetEnv.ps1` in an Administrator shell), line_break, character.

Git status symbols (only non-zero counts): `=` conflicted, `✘` deleted, `»` renamed, `±` modified, `+` staged, `?` untracked, `$` stashed, `⇡`/`⇣` ahead/behind (diverged shows both). Operations: `(MERGING)`, `(REBASING 2/5)`, … from `git_state`.

### Context-aware separator

The separator replaces `@` when the shell detects Rex or SSH. One character in the terminal’s default foreground keeps the layout consistent. Use exactly one space on each side and keep the OS icon flush with the hostname. Native prompts omit the icon.

```text
jivko @ macbook : ~/dotfiles
jivko ⇄ oc1 : ~/dotfiles
jivko 󱙝 macbook : ~/dotfiles
jivko 󱙝 oc1 : ~/dotfiles
```

The first matching row wins. Empty variables count as absent.

| Context | Nonempty variable | Separator |
|---|---|---|
| Rex, including Rex with SSH variables | `REX_BLOCK` | `󱙝` U+F165D (Material Ghost Outline) |
| SSH | `SSH_CONNECTION`, `SSH_CLIENT` or `SSH_TTY` | `⇄` U+21C4 |
| Default | None of the above | `@` U+0040 |

**Connecting to a Rex server over SSH.** The [Rex server](https://www.superlogical.com/rex/docs/what-is-rex) owns the shell and keeps it running across client disconnects. Clients can reconnect over [different transports](https://www.superlogical.com/rex/docs/linux/remote-access). SSH variables cannot reliably identify the current connection, so [`REX_BLOCK`](https://www.superlogical.com/rex/docs/automate/cli) takes precedence.

**Running `ssh oc1` inside Rex.** The remote login shell normally receives SSH variables without the local `REX_BLOCK`, so it shows `⇄`. The hostname identifies the machine running the shell in either case.

Bash and Zsh source `sh/prompt-separator.sh` at startup. PowerShell applies the same rules in `windows/SetEnv.ps1`. Each shell recomputes `DOTFILES_PROMPT_SEPARATOR` using built-ins and shares it with Starship and the native prompt. Starship defaults to `@` if the variable is absent.

### OS icon

OS icon (Nerd Font, exactly three), placed directly in front of the hostname without a space (`user @ host` → `user @ <icon>host`; over SSH `user ⇄ <icon>host`): macOS U+F179, Linux U+F17C (every distro, and anything unknown), Windows U+F17A. The `os` module reports the machine the shell runs on, so SSH sessions show the remote OS.

## Prompt colors

The default prompt uses named ANSI colors so each terminal theme supplies its own yellow and green. The alternative below matches the standard 256-color indices used by the Bash prompt. Those shades varied in contrast across the themes we tried, so we kept the named colors as defaults.

| Prompt element | Default Starship style | ai2 alternative |
| --- | --- | --- |
| Username (non-root), OS icon, hostname | `bold yellow` | `bold 136` |
| Directory | `bold green` | `bold 64` |

To try the alternative, edit `username.style_user`, the style inside `hostname.format`, `os.style`, and `directory.style` in `starship/base.toml`. Run `bin/configure_starship.sh` to regenerate the profiles. The divider and its markers use the terminal’s default foreground in either palette.

## Profiles

| Scope | Selected by | Precedence |
|---|---|---|
| Session | `DOTFILES_PROMPT_PROFILE=<name>` in the shell environment | 1 (highest) |
| Machine | one word in `~/.config/dotfiles/prompt-profile` | 2 |
| Default | nothing | 3 |
| Explicit `STARSHIP_CONFIG` set by the user | untouched by the dotfiles (a value the dotfiles exported themselves, tracked in `DOTFILES_STARSHIP_CONFIG`, is re-evaluated so nested shells work) | wins over all |

| Profile | Extra modules (beyond default) |
|---|---|
| `default` | none |
| `dev` | python, nodejs, dotnet, golang, rust, java (Starship's own file/extension detection decides when they show) |
| `infra` | kubernetes, azure, aws, docker_context |

Unknown or malformed names (anything but `[A-Za-z0-9_-]`) print a one-line warning and use `default`. Switching a profile applies to new shells: `DOTFILES_PROMPT_PROFILE=dev zsh`, or `export DOTFILES_PROMPT_PROFILE=dev; exec $SHELL`. Troubleshooting: `echo $STARSHIP_CONFIG` names the file in use; `starship timings` shows per-module cost.

Add a profile by dropping `starship/profiles/<name>.toml` (with the `# modules:` header) and running `bin/configure_starship.sh`.

## Evaluation of context-specific configuration (P2)

Starship 1.27 facts: one config file only (no include/inherit/overlay); `STARSHIP_CONFIG` is read on every invocation; modules only render when listed in `format` (explicit list vs `$all`) and when their detection (files, env vars) matches; there is no project-local config and no per-directory switching.

| Approach | Pros | Cons |
|---|---|---|
| 1. Complete hand-written configs per profile via `STARSHIP_CONFIG` | Simple, native | Duplicates the common settings; drift |
| 2. Shared base + overlay, generated outside the prompt path | One canonical source, deterministic, zero prompt cost, easy to inspect (plain TOML) | A generation step; changes need a re-run |
| 3. Selection by machine file / session env / project file | Covers all four scopes | Project scope needs a directory hook (runs on every `cd`/prompt) and a trust model |
| 4. Native module detection only (put all modules in `format`) | Nothing custom | Every module's detection runs on every prompt: violates "no unnecessary evaluation" |

**Recommendation (implemented): 2 + 3 for machine and session scope.** Profiles are overlays assembled by `configure_starship.sh`; selection happens once at shell startup; within a profile Starship's native detection (4) keeps language modules hidden outside matching projects. Default evaluates only the listed modules.

**Project scope: deferred (needs approval).** Proposed design: a trusted-directory list (`~/.config/dotfiles/prompt-trust`, absolute paths added explicitly by the user — never read from the repository) mapped to a *profile name* (not config content, so a repository cannot inject code or arbitrary Starship config), switched by a `chpwd`/`PROMPT_COMMAND`/PowerShell location hook that does an O(depth) string prefix match against that list (no filesystem walk, no subprocess) and swaps `STARSHIP_CONFIG` between the precomputed generated files; leaving the directory restores the session/machine/default profile. Costs: a per-prompt hook in three shells, nested-directory and conflict rules, and a trust UX. Not implemented because it is custom machinery that touches every prompt.

## Fonts

Terminals must use **Inconsolata Nerd Font** (family `Inconsolata Nerd Font`, the non-Mono Nerd Fonts flavor: icons keep their full size and may overflow their one-cell advance, so they need a free cell after them). The files (`InconsolataNerdFont-{Regular,Bold}.ttf`) live in the `jivkok/fonts` GitHub repo, which also holds the other Nerd Fonts and documents how they are fetched: `bin/configure_fonts.sh` syncs that repo into `fonts/` and installs under the existing rules (macOS: not when headless/`DOT_SKIP_GUI`; Linux: bare metal only or `DOTFILES_FORCE_FONTS_INSTALL=1`; remote headless machines need no font). On Windows `setup/setup.ps1` downloads the two files from the same repo and installs them. After installing, select the font in the terminal (macOS Terminal/iTerm profile, GNOME Terminal/Konsole profile, Windows Terminal `font.face`, VS Code `terminal.integrated.fontFamily`).

Glyph coverage in the font (verified with `bin/font-has-glyphs.py`): OS icons U+F179/U+F17C/U+F17A, branch U+E0A0, clock U+F017, Rex ghost U+F165D, `± + ? ✘ » = $ ✗` — present. **Not in the font:** `⇡` `⇣` (ahead/behind, as specified) and `⇄` (SSH). Terminals draw them from a fallback font, so they render but may differ in width/weight.

## Performance

Measured with `starship prompt` (median of 30 runs, ms; Linux, Starship 1.27). Before = previous `bash/starship.toml` (implicit `$all`).

| Scenario | Before (bash cfg) | After default | After dev | After infra |
|---|---|---|---|---|
| Outside a repo | 10 | 22 | 22 | 22 |
| Repo, 6000 files, 1 untracked | 35 | 34 | 34 | 34 |
| Linked worktree of that repo | 367 | 380 | 375 | 367 |

zsh renders the left prompt without Git and the right prompt separately (before 12, after 22 for the left side outside a repo; Git cost is paid on the right side, as before).

The +12 ms outside a repo is the `os` module: on Debian/Ubuntu the OS detection library runs `lsb_release` on every prompt (`starship timings`: os ≈ 14 ms). This is the cost of the requested native OS module; hosts without `lsb_release` (Arch, macOS, Windows) do not pay it. If it proves too slow, a follow-up is to compute the icon once at shell startup and show it via `env_var` instead. The large worktree number is dominated by Git itself (untracked scan) and is unchanged by this work.

## Not verified here

Windows PowerShell 5.1 / 7 runtime behaviour (init, window title, elevation marker, posh-git/PSReadLine/PSFzf/psmux/zoxide, `Registry:` locations), macOS, Arch and WSL were not run: the dev host is Debian-family Linux. Static checks cover the PowerShell scripts (`tests/test-cases/test-starship-config.sh`; a PowerShell parse check runs when `pwsh` is installed).
