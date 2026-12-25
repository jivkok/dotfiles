# Task: Cross-Platform Starship Prompt Modernization

**Status**: done
**Priority**: medium
**Created**: 2026-12-06

## Description

Modernize and standardize the terminal prompt across macOS, Linux and Windows using Starship as the primary prompt engine, while preserving native fallback prompts.

Goals:
- Consistent appearance and functionality across operating systems and shells.
- Improved Git and command execution awareness.
- Reduced duplication and maintenance overhead.
- Lightweight default prompt with optional context-specific capabilities.
- Compatibility with Inconsolata Nerd Font.

Review existing repository conventions, setup scripts, shell initialization, font provisioning and testing infrastructure before making changes.

### P0 — Core functionality

#### 1. OS identification

Display an OS icon immediately after the hostname.

Use exactly three OS icons:

- macOS: Apple (`U+F179`)
- Linux: Tux (`U+F17C`)
- Windows: Windows (`U+F17A`)

Map all supported Linux distributions to the same Linux icon using Starship's native OS module.

Preserve existing username, hostname, SSH indicator, directory formatting and color conventions.

For remote sessions, display the OS of the machine on which the shell is executing.

#### 2. Windows Starship support

- Integrate Starship installation into the existing Windows provisioning workflow.
- Initialize Starship from `windows/SetEnv.ps1` when available.
- Support Windows PowerShell 5.1 and PowerShell 7.
- Preserve the existing native prompt as the fallback.
- Preserve window title updates, administrator indication, local profile overrides and zoxide integration.
- Ensure compatibility with existing posh-git, PSReadLine, PSFzf and psmux configurations.
- Avoid duplicate Git status rendering.
- Do not remove posh-git if it remains useful for Git completion.

#### 3. Configuration consolidation

Consolidate the existing Bash and Zsh Starship configurations and the new PowerShell configuration into a shared configuration architecture.

Prefer a single canonical configuration source. Allow thin shell-specific variations where technically necessary.

Account for differences in right-prompt support:

- Preserve the existing Zsh right-side Git information.
- Preserve Git visibility in Bash and PowerShell.
- Do not introduce additional shell frameworks solely to support right-side prompts.
- Consider Starship's `fill` module as an alternative where appropriate.

Use explicit module ordering to control both prompt appearance and which modules are evaluated.

Follow existing repository conventions for configuration paths, environment variables, local overrides and deployment.

#### 4. Native fallback prompts

Retain existing native Bash, Zsh and PowerShell fallback implementations.

- Fallback prompts must work without Starship.
- Preserve essential existing functionality.
- Do not attempt feature parity with Starship.
- Do not introduce Nerd Font dependencies into native fallback prompts.
- Ensure minimal Linux deployments continue working without Starship.

### P1 — Enhanced default prompt

#### 5. Git status

Enhance Git information using Starship's native modules.

Display the following when applicable:

| Information | Preferred representation |
|---|---|
| Branch | Existing branch symbol and branch name |
| Modified files | `±<count>` |
| Staged files | `+<count>` |
| Untracked files | `?<count>` |
| Deleted files | `✘<count>` |
| Renamed files | `»<count>` |
| Conflicting files | `=<count>` |
| Ahead of upstream | `⇡<count>` |
| Behind upstream | `⇣<count>` |
| Diverged from upstream | Both ahead and behind counts |
| Stashed changes | `$<count>` |
| Git operations | Merge, rebase, cherry-pick, revert, bisect |

Preserve the existing Git color conventions where practical.

Do not display zero counts or unnecessary indicators for clean repositories.

Ensure correct behavior in Git worktrees, detached HEAD states and repositories without upstream branches.

Keep the prompt compact.

#### 6. Command execution status

- Preserve the existing visual distinction between successful and failed commands.
- Display the previous command's exit code when it fails.
- Do not display exit codes for successful commands.
- Preserve exit status correctly across shell initialization and prompt hooks.

#### 7. Command duration

- Enable Starship's command duration module.
- Display duration only for commands taking at least 5 seconds.
- Keep the representation compact.
- Ensure compatibility across supported shells.

#### 8. Nerd Font provisioning

Standardize on Inconsolata Nerd Font compatibility across platforms.

- Preserve Inconsolata as the preferred font family.
- Identify the appropriate Nerd Font-patched Inconsolata variant, preferably a monospaced variant.
- Review the existing `bin/configure_fonts.sh` implementation and associated fonts repository.
- Integrate Windows font provisioning into the existing Windows setup mechanism.
- Verify support for all selected OS, Git and prompt symbols.
- Preserve existing headless and VM font-installation exclusions.
- Do not require fonts to be installed on remote headless machines.
- Document any required terminal font selection changes.

Do not switch to a different font family without user approval.

### P2 — Context-specific prompt profiles

Evaluate how Starship configuration can be extended or selected based on context before implementing additional modules.

#### Requirements

The default prompt must remain lightweight and must not evaluate unnecessary language, development or infrastructure modules.

Support the concept of optional prompt profiles applicable at different scopes:

| Scope | Example |
|---|---|
| Default | All machines; P0/P1 functionality only |
| Machine | Development workstation or infrastructure management machine |
| Session | Explicitly enabled for a terminal session |
| Project | Specific repository or project directory |

Potential optional capabilities:

- Development runtime versions: .NET, Python, Node.js, Go, Rust, Java, etc.
- Python virtual environments.
- Azure subscription/account context.
- Kubernetes context and namespace.
- AWS context.
- Docker context.

#### Evaluation

Investigate the current Starship capabilities and limitations regarding:

- Multiple configuration files.
- Configuration inheritance and overlays.
- Project-local configuration.
- `STARSHIP_CONFIG` switching.
- Conditional module evaluation.
- Environment-based module activation.
- Explicit module allowlists versus `$all`.
- Shell-specific configuration requirements.

Evaluate at least these approaches:

1. Selecting complete Starship configurations using `STARSHIP_CONFIG`.
2. Maintaining a shared base configuration with optional overlays, generating effective configurations outside the prompt execution path.
3. Context-based configuration selection using machine settings, session environment variables or trusted project configuration.
4. Native Starship module detection where it satisfies both functional and performance requirements.

Prefer native Starship capabilities where sufficient.

#### Architectural constraints

- Single canonical source for common configuration.
- Avoid manually maintained duplication across profiles.
- No unnecessary module evaluation in the default profile.
- No configuration generation on every prompt invocation.
- No expensive filesystem traversal or subprocess execution on every prompt invocation.
- Avoid overriding explicit user-selected configurations.
- Project configuration must not introduce arbitrary code execution from untrusted repositories.
- Preserve compatibility with all supported shells.
- Keep profile selection understandable, deterministic and easy to troubleshoot.
- Automatically restore the applicable default or machine profile when leaving a project, if project-level switching is implemented.

Produce a short evaluation documenting the alternatives, trade-offs, recommended architecture and activation mechanism.

If a low-complexity solution satisfies these requirements, implement the profile infrastructure and provide representative development and infrastructure profiles.

If supporting project-level profiles requires substantial custom machinery, document the proposed design and defer that portion for user approval. Do not compromise default prompt performance to implement it.

## Acceptance Criteria

### P0 — Core functionality

- [x] Starship displays the appropriate OS icon immediately after the hostname on macOS, Linux and Windows.
- [x] All supported Linux distributions use the same Linux icon.
- [x] SSH indicators remain functional.
- [x] Existing username, hostname, directory and color conventions are preserved: a baseline of `bash/starship.toml` and `zsh/starship.toml` segments/styles is captured before changes, and a test asserts the new canonical config renders the same user/host/ssh/directory text and ANSI styles (via `starship prompt` with fixed env) outside Git.
- [x] Windows provisioning installs Starship idempotently.
- [x] `windows/SetEnv.ps1` guards Starship init with `Get-Command starship` and uses only syntax valid in PowerShell 5.1 (no `?.`, `??`, ternary); verified by static review/lint on Linux, with 5.1/7 runtime verification reported as not performed.
- [x] Native fallback prompts remain functional when Starship is unavailable.
- [x] Administrator indication, window-title updates, zoxide, posh-git, PSReadLine, PSFzf and psmux settings in `windows/SetEnv.ps1` remain present and ordered so Starship init does not clobber the `prompt` function fallback or zoxide hook (static check; runtime reported unverified).
- [x] Window title updates are preserved.
- [x] Shared Starship settings are maintained from a canonical configuration source.
- [x] Git information remains visible across all supported shells.
- [x] Zsh retains its existing right-side Git presentation.
- [x] Minimal Linux deployments continue working without Starship.

### P1 — Enhanced default prompt

- [x] Git status displays relevant file and commit counts.
- [x] Git operation state is displayed when applicable.
- [x] Clean repositories do not display unnecessary status indicators.
- [x] A test using temp repos asserts: in a linked worktree the branch name is shown; in detached HEAD the short commit hash is shown instead of a branch; with no upstream no `⇡`/`⇣` is shown.
- [x] Failed commands display their exit code.
- [x] Successful commands do not display exit codes.
- [x] Commands taking at least 5 seconds display their duration.
- [x] A test/script verifies via the font's cmap (fontTools, skipped if unavailable) that U+F179, U+F17C, U+F17A and the branch symbol exist in the selected Inconsolata Nerd Font Mono file, and that the Git symbols `± + ? ✘ » = ⇡ ⇣ $` are either in the font or in a documented fallback.
- [x] Font provisioning follows existing repository conventions and platform exclusions.

### P2 — Context-specific profiles

- [x] Evaluation of context-specific configuration alternatives is documented.
- [x] Recommended architecture covers default, machine, session and project scopes.
- [x] Default configuration explicitly limits the modules evaluated.
- [x] Optional development and infrastructure modules are not evaluated by default.
- [x] Machine and session profiles are implemented via a shared base config plus overlays merged by a script run at setup/on-demand (never per prompt), with outputs under `~/.config/starship/`; project-scope switching is documented as a design only and deferred for user approval.
- [x] Any deferred functionality is documented with rationale and proposed next steps.
- [x] Profile selection and precedence are documented.

### Quality and validation

- [x] Existing setup and configuration scripts remain idempotent.
- [x] Relevant automated tests are added or updated.
- [x] TOML configurations parse successfully without unknown configuration keys or modules.
- [x] Tests verify that optional modules are excluded from the default prompt.
- [x] Prompt performance is measured before and after implementation (see docs/prompt.md#performance).
- [x] Default-prompt median render time (`starship prompt`, ≥20 runs) is measured before and after in: no-repo dir, typical repo, large repo, worktree; the after-median is ≤ 1.25× before + 10 ms per scenario, or the excess is attributed to the new Git status module and documented.
- [x] `docs/os-matrix.md`, `docs/structure.md`, `docs/testing.md` (if tests/ENV change) and `README.md` Starship mentions are updated; a new `docs/prompt.md` documents config architecture, profile precedence, per-profile modules, font requirements, performance numbers and deferred items.
- [x] Relevant tests and the full regression suite are executed according to repository conventions.
- [x] Any platform-specific verification that cannot be performed is explicitly reported.

## Out of Scope

- Replacing Inconsolata with another font family.
- Redesigning the prompt's overall visual style.
- Adding feature parity to native fallback prompts.
- Enabling all available Starship modules by default.
- Introducing a new shell framework.
- Changing unrelated shell aliases, functions or tooling.
- Installing Starship on intentionally minimal Linux deployments.
- Introducing complex project-level configuration machinery without approval.

## Edge Cases / Test Scenarios

Validate the following where applicable:

### Platforms and shells

- macOS Bash and Zsh.
- Debian/Ubuntu Bash and Zsh.
- Arch Linux.
- Windows PowerShell 5.1 and PowerShell 7.
- Windows Git Bash, if supported by the existing repository.
- WSL.
- Remote SSH sessions.
- Elevated PowerShell sessions and Linux root sessions.
- Minimal Linux environments without Starship.
- Missing or incompatible terminal fonts.

### Git

- Outside a Git repository.
- Clean and dirty repositories.
- Multiple simultaneous change types.
- Ahead, behind and diverged branches.
- Repositories without upstream branches.
- Detached HEAD.
- Git worktrees.
- Merge and rebase in progress.
- Large repositories.
- Windows-mounted repositories accessed from WSL.

### Command and shell behavior

- Successful and failed commands.
- Failed PowerShell cmdlets and native executables.
- Commands below and above the duration threshold.
- PowerShell non-filesystem locations, such as `Registry:`.
- Window title updates.
- zoxide hooks.
- Repeated profile initialization.
- Existing user-specific profile overrides.
- Starship unavailable or configuration missing.

### Optional profiles

- Default profile on an ordinary machine.
- Machine-specific development profile.
- Explicit session-level profile selection.
- Entering and leaving a project directory.
- Nested project directories.
- Conflicting profile selections.
- Missing or malformed optional configuration.
- Untrusted project-local configuration.
- Changing profiles without opening a new terminal, if supported.

### Performance

Measure representative prompt rendering times before and after implementation:

- Outside a Git repository.
- Inside a typical Git repository.
- Inside a large Git repository.
- Inside a Git worktree.
- With the default profile.
- With optional profiles enabled, if implemented.

Use available Starship diagnostics, including `starship timings`, and separate shell-hook overhead from Starship rendering time where practical.

## Assumptions

- Scope stays one task, implemented in phases P0 → P1 → P2; the implementer stops after documenting the project-scope design (the only approval gate). Machine/session profiles are implemented only if the evaluation shows a low-complexity merge script suffices.
- Canonical config: one shared `starship/starship.toml` (new dir, deployed like the existing `STARSHIP_CONFIG` pattern in `bash/prompt.sh`/`zsh/prompt.sh`), with thin per-shell files only for Zsh `right_format` vs. Bash/PowerShell Git placement (via `fill`/inline). Existing `bash/starship.toml` and `zsh/starship.toml` are the baseline for "preserved conventions".
- Local overrides follow the repo pattern: if `STARSHIP_CONFIG` is already set by the user, it is not overridden.
- Custom Git symbols in the table replace Starship defaults (`±` modified, `»` renamed, `=` conflicted); only non-zero counts display. Zsh right prompt keeps Git branch/status; Bash/PowerShell show it inline on the left.
- Supported-shell matrix is bash, zsh, PowerShell 5.1/7. Git Bash and WSL are not given dedicated work; WSL is treated as Linux (Tux icon), Git Bash is checked only if already referenced in the repo.
- Font: `Inconsolata Nerd Font Mono` (Nerd Fonts patched, monospaced) added to the existing `jivkok/fonts` repo flow and `bin/configure_fonts.sh`; same family so no approval needed. Windows font install is added to the existing Windows setup (BoxStarter.psm1/SetEnv flow), keeping VM/headless exclusions on Linux. Adding the font files to the fonts repo, if outside this repo, is reported rather than done.
- Windows (PS 5.1/7), macOS and Arch runtime behavior cannot be verified on this Linux host; it is covered by static checks and reported explicitly. Docker test envs cover Debian/Arch Linux.
- Machine profile is selected by an env var/file in the existing local-override mechanism (e.g. `DOTFILES_PROMPT_PROFILE`), session profile by the same var exported in the shell; session overrides machine, which overrides default. Selection is read once at shell startup.
- "Substantial custom machinery" means any per-prompt hook, directory-change hook or trust store; those are deferred.
- Default config uses an explicit `format` allowlist (no `$all`), so language/cloud modules are not evaluated.

## Implementation Notes

- Canonical config is `starship/base.toml`; `bin/configure_starship.sh` generates `starship/generated/{left,zsh}-<profile>.toml` (gitignored) with an explicit `format`. Old `bash/starship.toml` and `zsh/starship.toml` removed (baseline copies were used for the perf comparison).
- Machine/session profiles (`dev`, `infra`) implemented via overlays; selection at shell startup only (`starship/select.sh`). **Project-scope profiles deferred for approval**: design in `docs/prompt.md`.
- The native `os` module spawns `lsb_release` on Debian/Ubuntu on every prompt (~12 ms). Kept as the task requires the native module; follow-up option (compute icon once, show via `env_var`) is documented.
- Elevated PowerShell shows `# $` (red `#` marker via `DOTFILES_ELEVATED`, then the normal `$`), not a replacement of `$`.
- Glyph check: Inconsolata Nerd Font Mono lacks `⇡ ⇣ ⇄` (ahead/behind as specified, and the existing SSH symbol); they fall back to another font. Duration icon changed from ⏱ (missing) to U+F017.
- The fonts repo (jivkok/fonts) only has the Powerline variant and was not modified (external). `bin/configure_fonts.sh` and `setup/setup.ps1` fetch `InconsolataNerdFontMono-{Regular,Bold}.ttf` from the Nerd Fonts release; the Linux/macOS install path reuses the existing VM/headless exclusions.
- **Not verified (no hardware/OS here):** Windows PowerShell 5.1 and 7 runtime, `Registry:` locations, posh-git/PSReadLine/PSFzf/psmux/zoxide interplay, macOS, Arch/WSL runtime. Only static checks (and a pwsh parse check when `pwsh` exists; it was not installed). Git Bash/WSL got no dedicated work. Windows: posh-git stays installed; its status is turned off via `EnablePromptStatus = $false`.
- Tests: new `tests/test-cases/test-starship-config.sh`; full suite 56 passed, 1 failed. The failure is `test-lint.sh` in the Arch Docker env: newer shellcheck flags 11 files this task did not touch (e.g. `bin/worktrees.sh`, `setup/setup_functions.sh`). I fixed the findings my files had (including the existing SC2337 in `bin/configure_fonts.sh`).
