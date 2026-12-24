#!/usr/bin/env bash
set -uo pipefail
IFS=$'\n\t'
# Run the ai/claude-code Docker image against the current directory.
#
# More flexible than docker compose for this single-container use case:
#   - forwards ANTHROPIC_API_KEY to the container only if it's set on the
#     host (opt-in metered billing); otherwise Claude Code logs into your
#     Claude.ai subscription via its normal browser flow, same as natively
#   - mounts the current directory at its own real host path (not a fixed
#     /workspace) - see the WORKSPACE_DIR comment below for why
#   - accepts extra host directories to mount as CLI arguments
#   - reads a project-local config file for per-project settings (below)
#
# Usage:
#   ai/claude-code/claude-code-docker.sh [-e NAME | -e NAME=value ...] [-r SESSION_ID] [host_path:container_path ...]
#
# Positional arguments are extra host directories to bind-mount, each as
# "host_path:container_path" (host_path may start with ~). Every one of them
# also gets a matching `claude --add-dir container_path`, since Claude Code
# scopes file-tool access to declared directories independently of what the
# container itself can reach - a bind mount alone isn't enough for Claude to
# read/write it. -e/--env (repeatable, see "env:" below) works the same as
# on the CLI as it does in config, and can appear before, after, or mixed in
# with the positional mount arguments.
#
# -r/--resume SESSION_ID (a value is required - see below) resumes a
# previous `claude` conversation instead of starting a new one; it's
# forwarded to the inner `claude` invocation as `--resume SESSION_ID`.
# Session transcripts (~/.claude/projects/<cwd>/<session-id>.jsonl) and
# ~/.claude.json's per-project record both already live under the ~/.claude
# bind mount this script persists across --rm runs (see STATE_DIR below), so
# a session from an earlier run of the same project directory is already
# there to resume - no extra mount is needed to support this.
# Unlike native claude, bare `--resume`/`-r` with no value (which opens an
# interactive picker across every session claude can see) is NOT supported
# here - a value is always required, to keep this wrapper's CLI parsing
# unambiguous against the positional mount arguments above without needing
# lookahead heuristics. A SESSION_ID belonging to a different project
# directory correctly fails to resume (claude reports it as not found),
# since each project directory gets its own session bucket - see the
# WORKSPACE_DIR comment below.
#
# ── Project config: .aiproj / .aiproj.yaml / .aiproj.yml ─────────────────────
# The first of these found in the current directory is read (they are NOT
# merged with each other - pick one). In addition, an .aiproj.local file
# alongside it - meant to be gitignored, for machine-local values such as a
# literal secret or a host-specific volume - is ALSO read whenever it
# exists, independently of whether a primary config file was found. Every
# list below is the concatenation of both files (primary file's items first,
# then .aiproj.local's), not a replace-the-whole-list override.
#
# yq, when installed, parses all of this properly. Without it, a minimal
# fallback line-parser handles the flat "key:\n  - item" list format shown
# below (one list per top-level key, plain scalars, "#" trailing comments
# and matching quotes stripped) - anything fancier (nested maps, multi-line
# values, YAML anchors, ...) needs yq.
#
#   volumes:              # extra host directories to bind-mount, same
#     - ~/repos:/repos    # "host_path:container_path" form as CLI args, and
#                         # also get an --add-dir the same way
#
#   install:              # project dependencies baked into a derived image,
#                         # since the container runs as an arbitrary host
#                         # uid with no root - nothing can be installed at
#                         # run time - it all has to be an image layer.
#                         # Each entry is EITHER:
#     - postgresql-client #   - a plain apt package name (anything with no
#                         #     recipe below), apt-installed as-is; or
#     - uv                #   - one of a small built-in recipe registry (see
#                         #     _recipe_dockerfile) for tools apt doesn't
#                         #     package or ships too stale a version of,
#                         #     which may also need extra ENV/cache setup
#                         #     that a plain "apt install" wouldn't provide.
#                         # Recipes today: uv, docker-cli (see docker: below
#                         # - you normally don't list docker-cli yourself).
#                         # Entries must match ^[a-z0-9][a-z0-9+.-]*$ (valid
#                         # apt package name shape); anything else is
#                         # rejected before it reaches a Dockerfile. Unknown
#                         # non-recipe names still go to apt and fail there
#                         # with apt's own "Unable to locate package" error.
#                         #
#                         # The derived image is tagged
#                         # ai-claude-code-proj:<hash of the generated
#                         # Dockerfile: base tag, sorted apt list and the
#                         # recipes' own text>, and only rebuilt
#                         # when that hash is new - an unchanged project
#                         # starts instantly, while a new Claude Code base
#                         # image (new version, or a bumped BUILD) yields a
#                         # new hash and triggers exactly one rebuild. After
#                         # building a new project image, every other
#                         # project-tagged image that no container uses is
#                         # removed (best-effort); another project's image
#                         # is simply rebuilt on its next run.
#
#   env:                  # env vars for the container; each entry is
#                         # EITHER:
#     - GITHUB_TOKEN      #   - a bare NAME (no "="): passes the HOST's
#                         #     current value through via plain `docker run
#                         #     -e NAME` - this script itself never reads,
#                         #     logs, or stores that value, so it can't leak
#                         #     it. If NAME isn't set on the host at run
#                         #     time, it's silently skipped with a logged
#                         #     warning (naming the var, never a value).
#     - APP_MODE=dev      #   - a NAME=value literal, written to a mode-0600
#                         #     --env-file (removed again on exit via the
#                         #     same trap that cleans up the gitconfig temp
#                         #     file) rather than passed as a -e argument, so
#                         #     the value never appears in argv/`ps` output.
#                         # The last entry per NAME wins (config first,
#                         # then CLI), so a CLI -e overrides config; a bare
#                         # NAME unset on the host is skipped. NAME must be a
#                         # valid shell identifier ([A-Za-z_][A-Za-z0-9_]*)
#                         # and a literal can't contain a newline; anything
#                         # else is rejected.
#                         # Security note: anything passed this way is
#                         # readable by Claude and by anything it runs
#                         # inside the container, which has normal internet
#                         # access - pass narrowly-scoped tokens, not broad
#                         # credentials, and treat this the same as any other
#                         # secret exposed to an agent with shell access.
#
#   docker: true          # Lets Claude run `docker`/`docker compose` INSIDE
#                         # the container against the HOST's own Docker
#                         # engine (installs the docker-cli recipe
#                         # automatically - the client + compose plugin only;
#                         # it expects a working engine + daemon already on
#                         # the host, e.g. for Postgres via
#                         # `docker run`/compose rather than a built-in
#                         # "services:" config option - there isn't one).
#                         # Mechanism: bind-mounts the host's Docker socket
#                         # (/var/run/docker.sock - the default Linux/Docker
#                         # Desktop location; a non-default socket, e.g.
#                         # under Colima or a rootless dockerd, isn't
#                         # detected and needs the script adjusted) and joins
#                         # its group so the container's host-uid user can
#                         # reach it.
#                         # This is ROOT-EQUIVALENT on the host: anything
#                         # started through that socket runs as a peer of
#                         # every other container on the host, can mount any
#                         # host path, and isn't sandboxed by this script in
#                         # any way - a warning is logged every run as a
#                         # reminder. Opt in per project deliberately.
#                         # Because containers started this way are created
#                         # by the HOST daemon, any bind-mount source path
#                         # they use resolves on the HOST's filesystem, not
#                         # inside this container - this is one of the two
#                         # reasons the workspace is always mounted at its
#                         # real host path rather than a fixed /workspace
#                         # (see the WORKSPACE_DIR comment below), so a
#                         # docker-compose.yml's "./:/app"-style mount inside
#                         # it lines up correctly. That real-path mount only
#                         # covers the workspace itself, though: "volumes:"
#                         # entries and CLI-mounted extra directories keep
#                         # whatever container-side path they were given and
#                         # do NOT get host-path-equivalent treatment, so a
#                         # container spawned via this socket generally
#                         # can't usefully bind-mount one of those unless its
#                         # container path happens to equal its host path.
#
#   worktrees: true      # Makes the Git worktree topology (see bin/worktrees.sh)
#                         # valid inside the container while keeping each
#                         # agent scoped to its own checkout. Both mounts are
#                         # at the same absolute path as on the host, since
#                         # git stores absolute paths between a repo and its
#                         # worktrees:
#                         #   - launched from the MAIN repo: mounts
#                         #     $WORKTREES_DIR/<repo> (default
#                         #     ~/worktrees/<repo>; skipped if it doesn't
#                         #     exist yet - it's not created), so
#                         #     the task worktrees exist in the container
#                         #     (git would otherwise see them as stale and
#                         #     `git worktree prune` could drop them) and
#                         #     are readable to Claude (--add-dir). The mount
#                         #     is deliberately read-write: this is the
#                         #     integration container, which runs `rebase`,
#                         #     `done` and `cleanup` on task worktrees
#                         #     (rewriting files / deleting directories).
#                         #   - launched from a LINKED worktree: mounts only
#                         #     the repo's git common dir (`git rev-parse
#                         #     --git-common-dir`), which git needs for
#                         #     refs/objects/config. The main working tree is
#                         #     NOT mounted, and the git dir is plumbing, not
#                         #     an --add-dir: integration into the base
#                         #     branch stays with the main/integration
#                         #     workflow (`worktrees.sh done`).
#                         # Note the common dir is mounted read-write (git
#                         # writes there), including .git/hooks and config.
#                         # Must be launched from the worktree root (only the
#                         # cwd is mounted, so a subdirectory would leave
#                         # .git out); a subdirectory is an error. No-op
#                         # outside a git repo.
#                         # Unset (default) = auto: the LINKED-worktree mount
#                         # only (without it git is unusable there), and a
#                         # subdirectory launch just warns. The main-repo
#                         # mount stays opt-in (true); `false` disables both.
#
#   skills: true         # Default true. Makes the HOST's ~/.claude/skills
#                         # available inside the container (otherwise its
#                         # ~/.claude is a separate state dir, so none of your
#                         # host skills would exist there). Values:
#                         #   true        - all host skills (the default)
#                         #   false       - none
#                         #   a list      - only the named skills, e.g.
#                         #     skills:
#                         #       - channel
#                         #       - my-skill
#                         # Mechanism: at each launch the selected skills are
#                         # copied, with symlinks resolved (cp -L), into
#                         # $STATE_DIR/host-skills, which is bind-mounted
#                         # READ-ONLY at ~/.claude/skills. Resolving matters
#                         # because skills are often symlinks to a checkout
#                         # elsewhere on the host, which would dangle inside
#                         # the container. The copy is a snapshot taken at
#                         # launch (host edits show up on the next start) and
#                         # is rebuilt every time, so removed/deselected
#                         # skills don't linger. Skills contain instructions
#                         # and scripts the agent will follow - use the list
#                         # form to expose only the ones a project needs.
#                         # A later .aiproj.local value replaces an earlier one
#                         # (unlike the additive volumes/install/env lists).
#
#   ssh:                  # Host aliases from the host's ~/.ssh/config that the
#     - gitea-bot         # container may use, e.g. for a remote such as
#                         # git@gitea-bot:owner/repo.git. Additive list;
#                         # entries must match ^[A-Za-z0-9][A-Za-z0-9._-]*$.
#                         # Each launch builds a private 0700 directory (removed
#                         # on exit) mounted READ-ONLY at ~/.ssh, holding only a
#                         # minimal config for the listed aliases (resolved via
#                         # `ssh -G`), their key (copied, 0600) and their
#                         # ~/.ssh/known_hosts lines (a missing one warns with
#                         # the ssh-keyscan fix). Skipped with a warning: an
#                         # undefined alias, one without an explicit
#                         # IdentityFile (default keys are never copied), with
#                         # an unreadable or passphrase-protected key, or using
#                         # ProxyJump/ProxyCommand. Not supported: Include/Match
#                         # resolution, system-wide known_hosts, CertificateFile.
#                         # Security note: Claude can read the copied key and
#                         # use it wherever the container has network access (a
#                         # warning is logged every run) - use a dedicated key
#                         # scoped to just the repos needed.
#
#   context_mode: true    # Context integrations, both on by default; each
#   codegraph: true       # false switches one off for this project (see
#                         # docs/cc-docker-integrations.md for what they do,
#                         # where their state lives and how to troubleshoot):
#                         #   context_mode - Context Mode: sandboxed command
#                         #     execution and indexed retrieval of large
#                         #     output (ctx_* tools); state persisted per host
#                         #     in $STATE_DIR/context-mode, mounted only while
#                         #     it is enabled.
#                         #   codegraph - CodeGraph: structural code index
#                         #     (codegraph_explore); the workspace is indexed
#                         #     in the background at each start, into its own
#                         #     .codegraph/ (hidden via .git/info/exclude).
#                         # Passed to the container as CC_CONTEXT_MODE /
#                         # CC_CODEGRAPH (1|0), so a one-off override works
#                         # too: -e CC_CODEGRAPH=0. Only true/false are
#                         # accepted; a later .aiproj.local value replaces an
#                         # earlier one.
#
# Builds the image automatically the first time it's needed for the current
# ai/claude-code/BUILD number, tagged <claude_code_version>.<build_number>
# (e.g. 2.1.270.1) - the Claude Code version is resolved from
# downloads.claude.ai and pinned into the build so it's reproducible, rather
# than the image silently drifting to whatever Claude Code ships next.
# Bump BUILD and re-run after changing the Dockerfile/entrypoint to force a
# fresh build (which also picks up whatever Claude Code version is current
# at that time). Independently of BUILD, downloads.claude.ai is also
# re-checked at most once a day (stamped in a temp file) and the image is
# rebuilt if a newer Claude Code version is available - see below. (The
# "install:"/"docker:" derived image above is a second, separate layer on
# top of this one, retagged and rebuilt independently per the rules above.)
#
# Runs claude with --permission-mode auto (a classifier judges each action
# against Claude Code's built-in allow/soft_deny/hard_deny rules, rather than
# prompting for everything beyond file edits the way acceptEdits does) plus
# --add-dir for every mounted folder beyond the primary workspace mount,
# since Claude Code scopes file-tool access to declared directories
# independently of what the container itself can reach.
#
# Also, so each run isn't a fresh install:
#   - persists Claude Code's own state (onboarding/trust/theme/settings)
#     across --rm runs, in $XDG_STATE_HOME/ai-claude-code (or
#     ~/.local/state/ai-claude-code)
#   - persists uv's package cache the same way, under the same state
#     directory, whenever the uv recipe is in play (directly listed under
#     install:, or pulled in by another recipe) - otherwise every fresh
#     --rm container would re-download packages uv already fetched before
#   - passes TZ through from the host so container time matches local time

dotdir="$(cd "$(dirname "$0")/../.." && pwd)"
source "$dotdir/setup/setup_functions.sh"

# ── Command line ─────────────────────────────────────────────────────────────
# -r/--resume <session-id> resumes a previous `claude` conversation instead
# of starting a new one, forwarded as `claude ... --resume <session-id>`
# below. Its transcript (~/.claude/projects/<cwd>/<session-id>.jsonl) and
# ~/.claude.json's per-project record both live under the ~/.claude bind
# mount this script already persists (see STATE_DIR below), so a session
# from an earlier run of this same project directory is already there to
# resume - no extra mount needed. A value is always required (unlike native
# claude, where --resume alone opens an interactive picker across every
# session claude can see): this wrapper doesn't support the bare/picker
# form, both to keep CLI parsing unambiguous against the positional mount
# arguments below, and because every project run without docker: true
# currently shares one project bucket (see the WORKSPACE_DIR/docker: true
# comment above) - a picker there would list unrelated projects' sessions
# together, not just this one's.
_usage() {
  cat <<'EOF'
Usage: claude-code-docker.sh [-e NAME | -e NAME=value ...] [-r SESSION_ID] [--name NAME] [host_path:container_path ...]

  -e, --env NAME[=value]    pass a host env var through, or set a literal (repeatable)
  -r, --resume SESSION_ID   resume a previous claude conversation
  --name NAME               name the claude session (claude --name), e.g. a wt task branch
  -h, --help                show this help
  host_path:container_path  extra directory to bind-mount (also an --add-dir)

Per-project settings: .aiproj[.yaml|.yml] and .aiproj.local (see the script header).
EOF
}

CLI_ENV=()
CLI_MOUNTS=()
RESUME_ID=""
SESSION_NAME=""
# Shared by both --resume forms below: a session ID that looks like a flag
# means the next argument was swallowed by mistake (e.g. a missing value).
_validate_resume_id() {
  if [[ "$RESUME_ID" == -* ]]; then
    log_error "claude-code-docker.sh: --resume value \"${RESUME_ID}\" looks like a flag, not a session ID."
    exit 1
  fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    -e | --env)
      if [ $# -lt 2 ]; then
        log_error "claude-code-docker.sh: $1 needs a NAME or NAME=value argument."
        exit 1
      fi
      CLI_ENV+=("$2")
      shift 2
      ;;
    --env=*)
      CLI_ENV+=("${1#--env=}")
      shift
      ;;
    -r | --resume)
      if [ $# -lt 2 ]; then
        log_error "claude-code-docker.sh: $1 needs a session-id argument (the bare/picker form isn't supported - see the script header)."
        exit 1
      fi
      RESUME_ID="$2"
      _validate_resume_id
      shift 2
      ;;
    --resume=*)
      RESUME_ID="${1#--resume=}"
      _validate_resume_id
      shift
      ;;
    --name)
      if [ $# -lt 2 ] || [[ "$2" == -* ]]; then
        log_error "claude-code-docker.sh: --name needs a NAME argument."
        exit 1
      fi
      SESSION_NAME="$2"
      shift 2
      ;;
    --name=*)
      SESSION_NAME="${1#--name=}"
      shift
      ;;
    -h | --help)
      _usage
      exit 0
      ;;
    -*)
      log_error "claude-code-docker.sh: unknown option \"$1\"."
      _usage >&2
      exit 1
      ;;
    *:*)
      CLI_MOUNTS+=("$1")
      shift
      ;;
    *)
      log_error "claude-code-docker.sh: \"$1\" is not a host_path:container_path mount."
      _usage >&2
      exit 1
      ;;
  esac
done

IMAGE_DIR="$dotdir/ai/claude-code"
IMAGE_NAME="ai-claude-code"
BUILD_N="$(<"$IMAGE_DIR/BUILD")"
CONFIG_CANDIDATES=(".aiproj" ".aiproj.yaml" ".aiproj.yml")

# Reuse whatever image is already tagged for this BUILD number - picking the
# highest Claude Code version if more than one is somehow tagged for it -
# then decide whether it's still worth asking downloads.claude.ai for
# something newer. That check only actually runs (a) when no image exists
# yet for this BUILD number at all, or (b) at most once a day otherwise,
# tracked via a per-user stamp file in the temp dir (so a reboot, a cleared
# /tmp, or a new day all naturally trigger a re-check). This keeps every
# other run - already checked today - network-independent.
IMAGE_TAG="$(docker images "$IMAGE_NAME" --format '{{.Repository}}:{{.Tag}}' 2>/dev/null \
  | grep -E "^${IMAGE_NAME}:[0-9]+\.[0-9]+\.[0-9]+\.${BUILD_N}\$" \
  | sort -t: -k2 -V | tail -n1)"

VERSION_CHECK_STAMP="${TMPDIR:-/tmp}/ai-claude-code-version-check-$(id -u)"
_today="$(date +%Y-%m-%d)"
_last_checked="$(cat "$VERSION_CHECK_STAMP" 2>/dev/null || true)"

if [ -z "$IMAGE_TAG" ] || [ "$_last_checked" != "$_today" ]; then
  if [ -z "$IMAGE_TAG" ]; then
    log_info "No image found for build ${BUILD_N}; resolving current Claude Code version ..."
  else
    log_trace "Daily check: resolving current Claude Code version (last checked ${_last_checked:-never}) ..."
  fi

  claude_code_version="$(curl -fsSL https://downloads.claude.ai/claude-code-releases/latest)"
  if [[ "$claude_code_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    # Only stamp today's date on a successful check - a network hiccup
    # should retry next run, not silently wait out the rest of the day.
    echo "$_today" >"$VERSION_CHECK_STAMP"
    _resolved_tag="${IMAGE_NAME}:${claude_code_version}.${BUILD_N}"
    if [ "$_resolved_tag" != "$IMAGE_TAG" ]; then
      log_info "${IMAGE_TAG:+Newer Claude Code version found; }Building ${_resolved_tag} ..."
      docker build --build-arg CLAUDE_CODE_VERSION="$claude_code_version" \
        -t "$_resolved_tag" -t "${IMAGE_NAME}:latest" "$IMAGE_DIR"
      # Drop the now-superseded version tag for this BUILD number so images
      # don't quietly pile up on every upstream release; best-effort only,
      # e.g. a container still using it shouldn't block this run.
      [ -n "$IMAGE_TAG" ] && docker rmi "$IMAGE_TAG" >/dev/null 2>&1
      IMAGE_TAG="$_resolved_tag"
    fi
  elif [ -z "$IMAGE_TAG" ]; then
    log_error "claude-code-docker.sh: couldn't resolve the current Claude Code version (got \"${claude_code_version}\")."
    exit 1
  else
    log_warning "claude-code-docker.sh: couldn't check for a newer Claude Code version (got \"${claude_code_version}\"); using cached image ${IMAGE_TAG}."
  fi
fi

_gitconfig_tmp=""
_env_file=""
_ssh_dst=""
_cleanup() {
  rm -f "$_gitconfig_tmp" "$_env_file"
  [ -n "$_ssh_dst" ] && rm -rf "$_ssh_dst"
}
trap _cleanup EXIT

# ── Project config (.aiproj[.yaml|.yml] + optional .aiproj.local) ───────────
# Trims trailing " # comment", surrounding whitespace and matching quotes
# from a list item (fallback parser only; yq does this natively).
_strip_item() {
  local v="$1"
  v="$(printf '%s' "$v" | sed -E 's/[[:space:]]+#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//')"
  if [[ "$v" =~ ^\"(.*)\"$ ]] || [[ "$v" =~ ^\'(.*)\'$ ]]; then
    v="${BASH_REMATCH[1]}"
  fi
  printf '%s\n' "$v"
}

# _cfg_list <file> <key>: prints the items of a top-level list, one per line.
_cfg_list() {
  local file="$1" key="$2" line val in_list=false
  if _has yq; then
    yq -r ".${key}[]?" "$file" 2>/dev/null
    return 0
  fi
  # Minimal fallback for the flat "key:\n  - item" format, used without yq.
  # The key line itself may carry a trailing "# comment" (the script's own
  # header examples are written that way, e.g. "install:  # system deps").
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^${key}:[[:space:]]*(\#.*)?$ ]]; then
      in_list=true
    elif $in_list; then
      if [[ "$line" =~ ^[[:space:]]+-[[:space:]]*(.+)$ ]]; then
        val="$(_strip_item "${BASH_REMATCH[1]}")"
        [ -n "$val" ] && printf '%s\n' "$val"
      elif [[ ! "$line" =~ ^[[:space:]]*(#.*)?$ ]]; then
        in_list=false
      fi
    fi
  done <"$file"
}

# _cfg_scalar <file> <key>: prints a top-level scalar value (empty if absent).
# YAML 1.1 boolean spellings (True/yes/on/... ) are normalized to lowercase
# true/false, since the only consumers (docker:/worktrees:) compare with
# `= "true"`.
_cfg_scalar() {
  local file="$1" key="$2" line val
  if _has yq; then
    # Not `.key // ""`: `//` also replaces a literal false, so an .aiproj.local
    # `docker: false` couldn't override the primary file's `docker: true`.
    yq -r ".${key} | select(. != null)" "$file" 2>/dev/null
    return 0
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^${key}:[[:space:]]*(.+)$ ]]; then
      val="$(_strip_item "${BASH_REMATCH[1]}")"
      case "$val" in
        [Tt][Rr][Uu][Ee] | [Yy][Ee][Ss] | [Oo][Nn] | 1) val="true" ;;
        [Ff][Aa][Ll][Ss][Ee] | [Nn][Oo] | [Oo][Ff][Ff] | 0) val="false" ;;
      esac
      printf '%s\n' "$val"
    fi
  done <"$file"
}

_config_files=()
for candidate in "${CONFIG_CANDIDATES[@]}"; do
  if [ -f "$candidate" ]; then
    _config_files+=("$candidate")
    break
  fi
done
if [ -f ".aiproj.local" ]; then
  _config_files+=(".aiproj.local")
fi

CFG_VOLUMES=()
CFG_INSTALL=()
CFG_ENV=()
CFG_DOCKER=false
CFG_WORKTREES= # true | false | empty (auto, see the header comment)
CFG_SKILLS_MODE=true # true | false | list
CFG_SKILLS=()
CFG_SSH=()
CFG_CONTEXT_MODE=true
CFG_CODEGRAPH=true
# ${arr[@]+"${arr[@]}"} (used wherever an array that may be empty is expanded):
# a plain quoted expansion of an empty array is an "unbound variable" error under
# `set -u` on bash <4.4 (macOS's /bin/bash is 3.2); this expands to nothing.
# Deliberately unquoted outside, so an empty array yields zero words, not "".
for _f in ${_config_files[@]+"${_config_files[@]}"}; do
  log_trace "Reading project config: ${_f}"
  while IFS= read -r _v; do [ -n "$_v" ] && CFG_VOLUMES+=("$_v"); done < <(_cfg_list "$_f" volumes)
  while IFS= read -r _v; do [ -n "$_v" ] && CFG_INSTALL+=("$_v"); done < <(_cfg_list "$_f" install)
  while IFS= read -r _v; do [ -n "$_v" ] && CFG_ENV+=("$_v"); done < <(_cfg_list "$_f" env)
  while IFS= read -r _v; do [ -n "$_v" ] && CFG_SSH+=("$_v"); done < <(_cfg_list "$_f" ssh)
  _v="$(_cfg_scalar "$_f" docker)"
  [ -n "$_v" ] && CFG_DOCKER="$_v"
  _v="$(_cfg_scalar "$_f" worktrees)"
  [ -n "$_v" ] && CFG_WORKTREES="$_v"
  _v="$(_cfg_scalar "$_f" context_mode)"
  [ -n "$_v" ] && CFG_CONTEXT_MODE="$_v"
  _v="$(_cfg_scalar "$_f" codegraph)"
  [ -n "$_v" ] && CFG_CODEGRAPH="$_v"
  _v="$(_cfg_scalar "$_f" skills)"
  case "$_v" in
    true | false)
      CFG_SKILLS_MODE="$_v"
      CFG_SKILLS=()
      ;;
    *)
      # A list replaces (not extends) whatever an earlier file chose.
      _skills_found=()
      while IFS= read -r _v; do [ -n "$_v" ] && _skills_found+=("$_v"); done < <(_cfg_list "$_f" skills)
      if [ "${#_skills_found[@]}" -gt 0 ]; then
        CFG_SKILLS_MODE=list
        CFG_SKILLS=(${_skills_found[@]+"${_skills_found[@]}"})
      fi
      ;;
  esac
done

# context_mode:/codegraph: are on/off switches; reject anything else (e.g. a
# typo) before any slow image build rather than guess what was meant.
for _k in context_mode:"$CFG_CONTEXT_MODE" codegraph:"$CFG_CODEGRAPH"; do
  case "${_k#*:}" in
    true | false) ;;
    *)
      log_error "claude-code-docker.sh: invalid ${_k%%:*} value \"${_k#*:}\" (expected true or false)."
      exit 1
      ;;
  esac
done

# ssh: entries become ssh config Host names and file names below; validated
# here so a bad one fails before any slow image build.
for _s in ${CFG_SSH[@]+"${CFG_SSH[@]}"}; do
  if [[ ! "$_s" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    log_error "claude-code-docker.sh: invalid ssh entry \"${_s}\" (expected a Host alias from ~/.ssh/config)."
    exit 1
  fi
done

# ── install: apt packages + built-in recipes -> derived image ────────────────
# Names with a recipe below get that recipe (for tools apt lacks or ships
# stale, plus the env/cache setup they need); everything else is an apt
# package. The container runs as an arbitrary host uid with no root, so
# nothing can be installed at run time - it has to be baked into an image.
INSTALL_APT=()
INSTALL_RECIPES=()

_uses_recipe() {
  local r
  for r in ${INSTALL_RECIPES[@]+"${INSTALL_RECIPES[@]}"}; do
    [ "$r" = "$1" ] && return 0
  done
  return 1
}
_add_recipe() { _uses_recipe "$1" || INSTALL_RECIPES+=("$1"); }

# Dockerfile fragment (run as root) for a recipe.
_recipe_dockerfile() {
  case "$1" in
    uv)
      # System-wide (not ~/.local) so any uid can run it; its cache dir is
      # a host-owned bind mount added below, as the image's home isn't
      # writable by the host uid.
      cat <<'DFEOF'
RUN curl -LsSf https://astral.sh/uv/install.sh | env UV_UNMANAGED_INSTALL=/usr/local/bin sh
ENV UV_CACHE_DIR=/home/claude/.cache/uv
DFEOF
      ;;
    docker-cli)
      # Client + compose plugin only; the engine is the host's (docker: true).
      cat <<'DFEOF'
RUN install -m 0755 -d /etc/apt/keyrings \
  && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
  && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable" >/etc/apt/sources.list.d/docker.list \
  && apt-get update -qq \
  && apt-get install -y -qq --no-install-recommends docker-ce-cli docker-compose-plugin \
  && rm -rf /var/lib/apt/lists/*
DFEOF
      ;;
  esac
}

# docker: true implies the docker-cli recipe - no need to list it.
[ "$CFG_DOCKER" = "true" ] && _add_recipe docker-cli
for _item in ${CFG_INSTALL[@]+"${CFG_INSTALL[@]}"}; do
  # Interpolated into a Dockerfile: allow only valid package-name characters.
  if [[ ! "$_item" =~ ^[a-z0-9][a-z0-9+.-]*$ ]]; then
    log_error "claude-code-docker.sh: invalid install entry \"${_item}\" (expected an apt package name or a recipe name)."
    exit 1
  fi
  case "$_item" in
    uv | docker-cli) _add_recipe "$_item" ;;
    *) INSTALL_APT+=("$_item") ;;
  esac
done

_sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; }

if [ "${#INSTALL_APT[@]}" -gt 0 ] || [ "${#INSTALL_RECIPES[@]}" -gt 0 ]; then
  _apt_sorted="$(printf '%s\n' ${INSTALL_APT[@]+"${INSTALL_APT[@]}"} | sed '/^$/d' | sort -u | tr '\n' ' ')"
  _recipes="$(printf '%s\n' ${INSTALL_RECIPES[@]+"${INSTALL_RECIPES[@]}"} | sed '/^$/d' | sort -u)"
  _recipes_sorted="$(printf '%s' "$_recipes" | tr '\n' ' ')"
  # pipefail: a recipe's `curl ... | sh` must fail the build when the download
  # fails, not install nothing and get cached under this hash as a good image.
  _dockerfile="FROM ${IMAGE_TAG}
USER root
SHELL [\"/bin/bash\", \"-o\", \"pipefail\", \"-c\"]
"
  if [ -n "$_apt_sorted" ]; then
    _dockerfile+="RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends ${_apt_sorted}&& rm -rf /var/lib/apt/lists/*
"
  fi
  while IFS= read -r _r; do
    [ -n "$_r" ] && _dockerfile+="$(_recipe_dockerfile "$_r")
"
  done <<<"$_recipes"
  _dockerfile+="USER claude
"
  # The tag hashes the generated Dockerfile itself: it names the base tag (a
  # new Claude Code release or BUILD bump rebuilds), the apt list, and every
  # recipe's text (editing a recipe rebuilds); an unchanged project starts
  # instantly.
  _proj_hash="$(printf '%s' "$_dockerfile" | _sha256 | cut -c1-12)"
  _proj_tag="${IMAGE_NAME}-proj:${_proj_hash}"
  if ! docker images "${IMAGE_NAME}-proj" --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep -xF "$_proj_tag" >/dev/null; then
    log_info "Building project image ${_proj_tag} (apt: ${_apt_sorted:-none}; recipes: ${_recipes_sorted:-none}) ..."
    if ! printf '%s' "$_dockerfile" | docker build -t "$_proj_tag" -; then
      log_error "claude-code-docker.sh: building the project image failed."
      exit 1
    fi
    # A new hash was just built, so older ones may have been superseded:
    # drop every other project image no container (running or stopped) uses.
    # Best-effort; one still in use makes `docker rmi` fail and is kept.
    _in_use="$(docker ps -a --format '{{.Image}}' 2>/dev/null)"
    while IFS= read -r _old; do
      [ -z "$_old" ] || [ "$_old" = "$_proj_tag" ] && continue
      grep -qxF "$_old" <<<"$_in_use" && continue
      docker rmi "$_old" >/dev/null 2>&1 && log_info "Removed unused project image ${_old}"
    done < <(docker images "${IMAGE_NAME}-proj" --format '{{.Repository}}:{{.Tag}}' 2>/dev/null)
  fi
  IMAGE_TAG="$_proj_tag"
fi

# The workspace is mounted at its own real host path (e.g.
# /home/you/homelab), not a fixed /workspace, for two independent reasons:
#   - Claude Code keys everything project-scoped - session transcripts
#     (~/.claude/projects/<cwd-with-/-as-->/<id>.jsonl) and per-project
#     settings in ~/.claude.json (trust dialog, allowed tools, MCP servers)
#     - by the literal container cwd string. A fixed /workspace would make
#     every project this script is ever run against look like the SAME
#     project to Claude Code, sharing one another's session history and
#     settings; a real, distinct-per-project path keeps them isolated,
#     matching how native (non-Docker) claude already behaves per directory.
#     (This is a separate, container-local ~/.claude store, though - see
#     STATE_DIR below - so it doesn't merge with a host-native claude
#     install's own history even when the path happens to match.)
#   - With docker: true, bind-mount sources in `docker`/`docker compose`
#     commands run inside the container resolve on the HOST, so the project
#     must be visible at its real host path or e.g. `.:/app` would mount the
#     wrong directory (see the docker: true entry above).
# TERM to give the container. Rex terminals set TERM=xterm-rex, whose terminfo
# entry exists only where Rex is installed - not in the image - so programs in
# the container would fall back to a dumb terminal. Rex is xterm-compatible
# with 256 colors (and truecolor, forwarded via COLORTERM below), so map it.
_container_term() {
  case "$1" in
    "") printf 'xterm-256color' ;;
    xterm-rex*) printf 'xterm-256color' ;;
    *) printf '%s' "$1" ;;
  esac
}

WORKSPACE_DIR="$(pwd)"
WORKSPACE_MOUNT="$(pwd):${WORKSPACE_DIR}"

docker_args=(run --rm)

if [ -t 0 ] && [ -t 1 ]; then
  docker_args+=(-it)
else
  docker_args+=(-i)
fi

docker_args+=(
  -v "$WORKSPACE_MOUNT"
  -w "$WORKSPACE_DIR"
  # Run as the host's own uid:gid, not the image's baked-in claude user, so
  # writes to the host-owned state directories mounted below (persistence)
  # actually succeed instead of silently failing on a uid mismatch — see
  # the Dockerfile's matching comment for why that mismatch happens at all.
  --user "$(id -u):$(id -g)"
  # Without a correct TERM, Claude Code can misdetect terminal capabilities
  # (including which clipboard integration path to use).
  -e "TERM=$(_container_term "${TERM:-}")"
)
# Truecolor support is advertised separately from TERM (Rex and most modern
# terminals set COLORTERM=truecolor); without it Claude Code drops to 256 colors.
[ -n "${COLORTERM:-}" ] && docker_args+=(-e "COLORTERM=${COLORTERM}")

# Only forward ANTHROPIC_API_KEY if it's actually set in the host shell -
# it's deliberately not required. Setting it switches Claude Code to
# pay-per-token API billing (credits) instead of a logged-in Claude.ai
# subscription (Pro/Max/Team), which is almost certainly not what you want
# for everyday use. Leave it unset and Claude Code falls back to its normal
# browser-based account login on first run inside the container, same as a
# native install; that login persists into $STATE_DIR/claude/.credentials.json
# below (already covered by the ~/.claude bind mount, no extra mount needed)
# so you only log in once. Only export ANTHROPIC_API_KEY before running this
# script if you specifically want metered API billing for this session.
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  docker_args+=(-e "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}")
fi

# docker: true - let the container drive the host's Docker engine (CLI and
# compose plugin come from the docker-cli recipe). This mounts the host
# socket, which is root-equivalent on the host: Claude can start privileged
# containers and mount any host path. Opt-in per project for that reason.
if [ "$CFG_DOCKER" = "true" ]; then
  _sock=/var/run/docker.sock
  if [ ! -S "$_sock" ]; then
    log_error "claude-code-docker.sh: docker: true needs the host Docker socket at ${_sock}."
    exit 1
  fi
  log_warning "claude-code-docker.sh: docker: true gives the container full control of the host Docker engine (root-equivalent)."
  docker_args+=(-v "${_sock}:${_sock}")
  # The container runs as the host uid, so join the socket's group to reach it.
  _sock_gid="$(stat -c %g "$_sock" 2>/dev/null || stat -f %g "$_sock" 2>/dev/null || true)"
  [ -n "$_sock_gid" ] && docker_args+=(--group-add "$_sock_gid")
fi

# env: NAME passes the host's value through (docker reads it itself from
# `-e NAME` - this script never expands, logs or stores it); NAME=value is a
# literal, written to a 0600 env-file rather than argv so it stays out of
# `ps`. Docker applies every --env-file before any -e, whatever their order,
# so precedence is resolved here instead: each NAME reaches docker once.
# The integration switches go first, so an env: entry or a CLI -e of the same
# NAME overrides them like any other.
_b01() { if [ "$1" = "true" ]; then echo 1; else echo 0; fi; }
_env_all=(
  "CC_CONTEXT_MODE=$(_b01 "$CFG_CONTEXT_MODE")"
  "CC_CODEGRAPH=$(_b01 "$CFG_CODEGRAPH")"
  ${CFG_ENV[@]+"${CFG_ENV[@]}"} ${CLI_ENV[@]+"${CLI_ENV[@]}"}
)
for _e in ${_env_all[@]+"${_env_all[@]}"}; do
  _name="${_e%%=*}"
  if [[ ! "$_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    log_error "claude-code-docker.sh: invalid env entry name \"${_name}\"."
    exit 1
  fi
  # An env-file holds one NAME=value per line: a newline would inject a line.
  if [[ "$_e" == *$'\n'* ]]; then
    log_error "claude-code-docker.sh: env ${_name}: values can't contain a newline."
    exit 1
  fi
done
# Newest first, so the first entry seen for a NAME is the one that wins.
_env_seen=" "
_i=${#_env_all[@]}
while [ "$_i" -gt 0 ]; do
  _i=$((_i - 1))
  _e="${_env_all[$_i]}"
  _name="${_e%%=*}"
  case "$_env_seen" in *" ${_name} "*) continue ;; esac
  if [[ "$_e" == *=* ]]; then
    [ -n "$_env_file" ] || _env_file="$(mktemp)"
    printf '%s\n' "$_e" >>"$_env_file"
  elif [ -n "${!_name+x}" ]; then
    docker_args+=(-e "$_name")
  else
    # Unset on the host: nothing to pass, and an earlier entry still applies.
    log_warning "claude-code-docker.sh: env ${_name} is not set on the host; not passing it."
    continue
  fi
  _env_seen+="${_name} "
done
[ -n "$_env_file" ] && docker_args+=(--env-file "$_env_file")

# Claude Code's fullscreen TUI (enabled by default in this image) captures
# mouse events for its own use — including, when it detects $TMUX, writing
# a mouse selection straight to the tmux clipboard buffer ("Copied N chars
# to tmux buffer"), which this repo's own tmux config then mirrors out to
# the host clipboard via OSC 52. That only works if the container can reach
# the *same* tmux server: bridge its socket and $TMUX through when present.
# Without tmux to bridge through, mouse capture just hijacks the terminal's
# native click-and-drag selection with nowhere for it to go — disable mouse
# clicks instead so that native selection (and whatever clipboard handling
# your terminal does on its own) works, at the cost of click/drag/hover
# within Claude Code itself; scroll-wheel support is unaffected either way.
if [ -n "${TMUX:-}" ] && [ -S "${TMUX%%,*}" ]; then
  docker_args+=(-e "TMUX=${TMUX}" -v "${TMUX%%,*}:${TMUX%%,*}")
  # Also name the pane. tmux sets $TMUX_PANE, and a host-side tool watching
  # this container (ccmux) can read it from the container process's environ:
  # the container's own tty number (pts/0, in its private devpts) can't be
  # matched against host panes, so this is how it knows which pane hosts it.
  [ -n "${TMUX_PANE:-}" ] && docker_args+=(-e "TMUX_PANE=${TMUX_PANE}")
else
  docker_args+=(-e "CLAUDE_CODE_DISABLE_MOUSE_CLICKS=1")
fi

# ccmux (a tmux agent-session tracker) learns an agent's state from marker
# files that Claude Code hooks write into <CCMUX_HOME or ~/.config/ccmux>/
# session-pids. The hooks run inside this container, so share that directory
# (at the container user's default location, where the hook looks) or the
# session would never show up. Only when ccmux is set up on the host - the
# directory is created by it - so this stays out of the way for everyone else.
_ccmux_markers="${CCMUX_HOME:-$HOME/.config/ccmux}/session-pids"
if [ -d "$_ccmux_markers" ]; then
  docker_args+=(-v "${_ccmux_markers}:/home/claude/.config/ccmux/session-pids")
fi
unset _ccmux_markers

# Pass through the host's effective git identity (user.name / user.email,
# resolved the same way any git command run outside Docker would resolve
# them for this directory - i.e. respecting a repo-local override) as a
# minimal global .gitconfig inside the container, so Claude can create
# commits without extra setup. Written as a *global* config, not
# GIT_AUTHOR_NAME/EMAIL env vars, so precedence still matches normal git
# behavior: the mounted repo's own local config (e.g. a per-project identity
# override) continues to win over this default, whereas env vars would
# incorrectly override even that. Only user.name/email are propagated -
# deliberately not the rest of the host's ~/.gitconfig (credential helpers,
# GPG signing, core.editor, etc.), since those commonly point at host-only
# binaries/keys that don't exist in this ephemeral container and would
# break git operations rather than help them. Regenerated fresh on every
# run (not persisted in STATE_DIR below) so it always reflects the host's
# current config.
_git_user_name="$(git config user.name 2>/dev/null || true)"
_git_user_email="$(git config user.email 2>/dev/null || true)"
if [ -n "$_git_user_name" ] || [ -n "$_git_user_email" ]; then
  _gitconfig_tmp="$(mktemp)"
  {
    echo "[user]"
    [ -n "$_git_user_name" ] && printf '\tname = %s\n' "$_git_user_name"
    [ -n "$_git_user_email" ] && printf '\temail = %s\n' "$_git_user_email"
  } >"$_gitconfig_tmp"
  docker_args+=(-v "$_gitconfig_tmp:/home/claude/.gitconfig:ro")
else
  log_warning "claude-code-docker.sh: no git user.name/email configured on the host; commits made inside the container won't have an author identity unless set manually."
fi

# Match the container's clock to the host's (the image otherwise defaults to
# UTC). /etc/localtime is a symlink into the IANA zoneinfo tree on both
# Linux and macOS, so this works cross-platform without relying on
# Linux-only tools like /etc/timezone or timedatectl.
_host_tz="$(readlink /etc/localtime 2>/dev/null | sed -n 's#.*/zoneinfo/##p')"
if [ -n "$_host_tz" ]; then
  docker_args+=(-e "TZ=${_host_tz}")
fi

# Persist Claude Code's own state (onboarding/trust-dialog/theme, in
# ~/.claude.json; settings/plugins/custom-themes in ~/.claude/) across --rm
# runs. Kept separate from any host Claude Code install — its own state
# directory, not shared with $HOME/.claude(.json). /home/claude must match
# the image's CLAUDE_USER (Dockerfile ARG, default "claude").
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/ai-claude-code"
mkdir -p "$STATE_DIR/claude"
# An empty file isn't valid JSON — claude.json must start as "{}", or
# Claude Code fails immediately with "JSON Parse error: Unexpected EOF".
[ -s "$STATE_DIR/claude.json" ] || echo '{}' >"$STATE_DIR/claude.json"
docker_args+=(
  -v "$STATE_DIR/claude.json:/home/claude/.claude.json"
  -v "$STATE_DIR/claude:/home/claude/.claude"
)
# skills: see the header comment. Snapshot with symlinks resolved, mounted
# read-only over the container's ~/.claude/skills.
if [ "$CFG_SKILLS_MODE" != "false" ] && [ -d "$HOME/.claude/skills" ]; then
  _skills_src="$HOME/.claude/skills"
  _skills_dst="$STATE_DIR/host-skills"
  rm -rf "$_skills_dst"
  mkdir -p "$_skills_dst"
  _skill_names=()
  if [ "$CFG_SKILLS_MODE" = "list" ]; then
    for _s in ${CFG_SKILLS[@]+"${CFG_SKILLS[@]}"}; do
      if [[ ! "$_s" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        log_error "claude-code-docker.sh: invalid skills entry \"${_s}\" (expected a skill directory name)."
        exit 1
      fi
      if [ -e "$_skills_src/$_s" ]; then
        _skill_names+=("$_s")
      else
        log_warning "claude-code-docker.sh: skill \"${_s}\" not found in ${_skills_src}; skipping."
      fi
    done
  else
    for _s in "$_skills_src"/* "$_skills_src"/.[!.]*; do
      [ -e "$_s" ] && _skill_names+=("${_s##*/}")
    done
  fi
  for _s in ${_skill_names[@]+"${_skill_names[@]}"}; do
    log_trace "Syncing host skill: ${_s}"
    cp -RL "$_skills_src/$_s" "$_skills_dst/$_s" 2>/dev/null ||
      log_warning "claude-code-docker.sh: couldn't copy skill \"${_s}\" (broken symlink?); skipping."
  done
  docker_args+=(-v "$_skills_dst:/home/claude/.claude/skills:ro")
fi

# ssh: see the header comment. _ssh_snapshot fills a directory with a minimal
# ssh config, the referenced keys and their known_hosts lines; returns 0 if any
# alias was usable.
_ssh_skip() { log_warning "claude-code-docker.sh: ssh: $1: $2; skipping."; }

_ssh_snapshot() {
  local dst="$1" src="$HOME/.ssh" name g k v host port user proxy ids key kname n kh found defaults
  shift
  if [ ! -f "$src/config" ]; then
    log_warning "claude-code-docker.sh: ssh: ${src}/config not found; skipping ssh:."
    return 1
  fi
  mkdir "$dst/keys"
  # What `ssh -G` reports for a host with no IdentityFile of its own: the
  # default key names (~/.ssh/id_ed25519, ...), which must never be copied.
  defaults="$(ssh -F /dev/null -G no-such-host.invalid 2>/dev/null | sed -n 's/^identityfile //p')"
  for name in "$@"; do
    g="$(ssh -F "$src/config" -G "$name" 2>/dev/null || true)"
    host="" port="" user="" proxy="" ids=""
    while IFS=' ' read -r k v; do
      case "$k" in
        hostname) [ -n "$host" ] || host="$v" ;;
        port) port="$v" ;;
        user) user="$v" ;;
        proxyjump | proxycommand) proxy=1 ;;
        identityfile) ids="${ids:+$ids$'\n'}$v" ;;
      esac
    done <<<"$g"
    # `ssh -G` answers for any name (hostname = the name itself, default keys),
    # so an alias that isn't a defined Host would silently pick up a default key.
    if [ -z "$host" ] || { [ "$host" = "$name" ] &&
      ! grep -Eiq "^[[:space:]]*Host[[:space:]=].*(^|[[:space:]=])${name//./\\.}([[:space:]]|\$)" "$src/config"; }; then
      _ssh_skip "$name" "no such Host in ${src}/config"
      continue
    fi
    if [ -n "$proxy" ]; then
      _ssh_skip "$name" "ProxyJump/ProxyCommand is not supported"
      continue
    fi
    if [ -n "$defaults" ] && [ "$ids" = "$defaults" ]; then
      _ssh_skip "$name" "no explicit IdentityFile (refusing to copy a default key)"
      continue
    fi
    key=""
    while IFS= read -r k; do
      k="${k/#\~/$HOME}"
      if [ -f "$k" ]; then
        key="$k"
        break
      fi
    done <<<"$ids"
    if [ -z "$key" ]; then
      _ssh_skip "$name" "no readable IdentityFile"
      continue
    fi
    # ssh can't prompt for a passphrase in the container.
    if ! ssh-keygen -y -P "" -f "$key" >/dev/null 2>&1; then
      _ssh_skip "$name" "key ${key} is passphrase-protected or unreadable; ssh can't prompt in the container"
      continue
    fi
    # Copies are named after the key's basename; an identical key already
    # copied (shared by aliases) is reused, a different one gets a suffix.
    kname="${key##*/}"
    n=1
    while [ -e "$dst/keys/$kname" ] && [ "$(cat "$key")" != "$(cat "$dst/keys/$kname")" ]; do
      n=$((n + 1))
      kname="${key##*/}-${n}"
    done
    if [ ! -e "$dst/keys/$kname" ]; then
      cp "$key" "$dst/keys/$kname"
      chmod 600 "$dst/keys/$kname"
    fi
    {
      printf 'Host %s\n' "$name"
      printf '    HostName %s\n' "$host"
      printf '    Port %s\n' "$port"
      printf '    User %s\n' "$user"
      printf '    IdentityFile /home/claude/.ssh/keys/%s\n' "$kname"
      printf '    IdentitiesOnly yes\n'
      printf '    StrictHostKeyChecking yes\n\n'
    } >>"$dst/config"
    if [ "$port" = "22" ]; then kh="$host"; else kh="[${host}]:${port}"; fi
    found="$(ssh-keygen -F "$kh" -f "$src/known_hosts" 2>/dev/null | grep -v '^#' || true)"
    if [ -n "$found" ]; then
      printf '%s\n' "$found" >>"$dst/known_hosts"
    else
      log_warning "claude-code-docker.sh: ssh: ${name}: no known_hosts entry for ${kh}; the first connection will fail. Run: ssh-keyscan -p ${port} ${host} >> ~/.ssh/known_hosts (or ssh to it once on the host)."
    fi
  done
  [ -s "$dst/config" ]
}

if [ "${#CFG_SSH[@]}" -gt 0 ]; then
  # Private per launch (concurrent sessions must not wipe each other's mounted
  # keys); removed on exit by _cleanup. mktemp -d already creates it mode 0700.
  _ssh_dst="$(mktemp -d "$STATE_DIR/host-ssh.XXXXXX")"
  if _ssh_snapshot "$_ssh_dst" ${CFG_SSH[@]+"${CFG_SSH[@]}"}; then
    log_warning "claude-code-docker.sh: ssh: private key(s) are copied into the container; Claude can read them and use them wherever the container has network access. Keep them scoped to the repos needed."
    docker_args+=(-v "$_ssh_dst:/home/claude/.ssh:ro")
  fi
fi

if _uses_recipe uv; then
  mkdir -p "$STATE_DIR/uv-cache"
  docker_args+=(-v "$STATE_DIR/uv-cache:/home/claude/.cache/uv")
fi

# Context Mode keeps one SQLite index per project under ~/.context-mode; the
# image's home isn't writable by the host uid, and --rm would lose it anyway.
# Mounted only when Context Mode is on (its effective CC_CONTEXT_MODE value,
# after env:/-e overrides; a passthrough reads the host's value).
_cm_value=""
for _e in ${_env_all[@]+"${_env_all[@]}"}; do
  case "$_e" in
    CC_CONTEXT_MODE=*) _cm_value="${_e#*=}" ;;
    CC_CONTEXT_MODE) [ -n "${CC_CONTEXT_MODE+x}" ] && _cm_value="$CC_CONTEXT_MODE" ;;
  esac
done
case "$_cm_value" in
  0 | false | no | off) ;;
  *)
    mkdir -p "$STATE_DIR/context-mode"
    docker_args+=(-v "$STATE_DIR/context-mode:/home/claude/.context-mode")
    ;;
esac

# CLAUDE_ADD_DIRS tracks the container-side path of every mount beyond the
# primary workspace mount, so Claude Code's own directory scoping (via
# --add-dir) matches exactly what's bind-mounted into the container.
CLAUDE_ADD_DIRS=()

_mount_extra_dir() {
  docker_args+=(-v "$1")
  local _rest="${1#*:}"
  CLAUDE_ADD_DIRS+=("${_rest%%:*}")
}

for extra_dir in ${CLI_MOUNTS[@]+"${CLI_MOUNTS[@]}"}; do
  extra_dir="${extra_dir/#\~/$HOME}"
  log_trace "Mounting extra directory (CLI): ${extra_dir}"
  _mount_extra_dir "$extra_dir"
done

for _vol in ${CFG_VOLUMES[@]+"${CFG_VOLUMES[@]}"}; do
  _vol="${_vol/#\~/$HOME}"
  log_trace "Mounting extra directory (config): ${_vol}"
  _mount_extra_dir "$_vol"
done

# worktrees: - see the header comment. Same-path mounts, because git records
# absolute host paths in both directions (.git file <-> .git/worktrees).
# Unset = auto: only the linked-worktree half (the git common dir), since a
# linked worktree's git is otherwise unusable in the container.
_wt_mode="${CFG_WORKTREES:-auto}"
if [ "$_wt_mode" != "true" ] && [ "$_wt_mode" != "auto" ]; then
  : # worktrees: false (or anything else): off
elif _git_dir="$(git rev-parse --path-format=absolute --git-dir 2>/dev/null)"; then
  _common_dir="$(git rev-parse --path-format=absolute --git-common-dir)"
  if [ "$_wt_mode" = "true" ] || [ "$_git_dir" != "$_common_dir" ]; then
    # Only the cwd is mounted, so from a subdirectory the worktree's .git
    # (dir or file) would be missing in the container and git would break.
    _toplevel="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -z "$_toplevel" ] || [ ! "$_toplevel" -ef . ]; then
      if [ "$_wt_mode" = "true" ]; then
        log_error "claude-code-docker.sh: worktrees: true must be launched from the worktree root${_toplevel:+ (${_toplevel})}."
        exit 1
      fi
      log_warning "claude-code-docker.sh: not launched from the worktree root${_toplevel:+ (${_toplevel})}; git won't work in the container."
    elif [ "$_git_dir" != "$_common_dir" ]; then
      # Linked worktree: git needs the common dir, not the main working tree.
      # Infrastructure only - deliberately no --add-dir.
      log_trace "Mounting git common dir (worktrees: ${_wt_mode}): ${_common_dir}"
      docker_args+=(-v "${_common_dir}:${_common_dir}")
    else
      # Main repo (explicit true only): expose the task worktrees. Named
      # after the main working tree, as bin/worktrees.sh does.
      _wt_root="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"
      _wt_dir="${WORKTREES_DIR:-$HOME/worktrees}/${_wt_root##*/}"
      # Not created here: without it there are no task worktrees to expose
      # (and docker would create a missing bind source root-owned).
      if [ -d "$_wt_dir" ]; then
        _wt_dir="$(cd -P -- "$_wt_dir" && pwd -P)"
        log_trace "Mounting task worktrees (worktrees): ${_wt_dir}"
        _mount_extra_dir "${_wt_dir}:${_wt_dir}"
      else
        log_trace "No task worktrees at ${_wt_dir}; not mounting it."
      fi
    fi
  fi
elif [ "$_wt_mode" = "true" ]; then
  log_warning "claude-code-docker.sh: worktrees: true but ${WORKSPACE_DIR} is not a git repository; ignoring."
fi

docker_args+=("$IMAGE_TAG" claude --permission-mode auto)
for add_dir in ${CLAUDE_ADD_DIRS[@]+"${CLAUDE_ADD_DIRS[@]}"}; do
  docker_args+=(--add-dir "$add_dir")
done
# Validated at parse time (above), before any slow image build runs.
[ -n "$RESUME_ID" ] && docker_args+=(--resume "$RESUME_ID")
[ -n "$SESSION_NAME" ] && docker_args+=(--name "$SESSION_NAME")

log_info "Launching ${IMAGE_TAG} ..."
docker "${docker_args[@]}"
