#!/usr/bin/env bash
# Fork extensions (ain3sh/worktree-cli), appended to the standalone build after
# all upstream code. Layers fork behavior over upstream functions by renaming
# the upstream definition and redefining the public name:
#
#   new     dirty-change carryover into the new worktree, automatic
#           --from-current, and repair + repository setup + verify (--no-setup)
#   rm      delete the local branch along with the worktree by default
#           (--keep-branch opts out); remote refs are never touched
#   go      PR-number shorthand: resolve an open PR to its head-branch worktree
#   break / repair / verify / setup
#           run the worktree-setup skill scripts in the current directory
#   update  self-update from the fork's GitHub releases
#   init    zsh completion extras for the commands and flags above
#   cfg_bool
#           fix the --worktree probe so unset keys reach their documented
#           default in multi-worktree repos without extensions.worktreeConfig
#
# Written for Bash 3.2 (upstream's floor) and safe under the bundle's `set -e`.

GTR_EXT_RELEASE_REPO="ain3sh/worktree-cli"
GTR_EXT_SETUP_SCRIPTS="$HOME/.agents/skills/worktree-setup/scripts"

# Copy function $1 to name $2 so the original stays callable after redefinition.
_gtr_ext_rename() {
  if ! declare -f "$1" >/dev/null 2>&1; then
    echo "worktree-cli extension error: missing upstream function: $1" >&2
    exit 1
  fi
  eval "$(printf '%s ()' "$2"; declare -f "$1" | tail -n +2)"
}

_gtr_ext_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# ── config: fix cfg_bool worktree probe ─────────────────────────────────────
# Upstream's cfg_bool only tolerates status 3 (unrecognized option) from the
# --worktree probe, but git exits 128 in any multi-worktree repo without
# extensions.worktreeConfig — i.e. every normal setup this tool creates.
# _cfg_read_bool maps that to status 2, which upstream treats as an explicit
# false: an unset key never reaches its documented default (sparse.inherit is
# silently off) and lower-precedence sources are never consulted. Redefine
# cfg_bool so a failed worktree probe always falls through.
cfg_bool() {
  local key="$1" default="${2:-false}" source candidate value status
  local file_key="" config_file=""
  local args=()

  for source in worktree local file global system; do
    candidate="$key"
    case "$source" in
      worktree) args=(--worktree) ;;
      local) args=(--local) ;;
      file)
        file_key=$(cfg_map_to_file_key "$key")
        [ -n "$file_key" ] || continue
        config_file=$(_gtrconfig_path)
        [ -f "$config_file" ] || continue
        candidate="$file_key"
        args=(-f "$config_file")
        ;;
      global) args=(--global) ;;
      system) args=(--system) ;;
    esac
    if value=$(_cfg_read_bool "$candidate" "${args[@]}"); then
      [ "$value" = "true" ]
      return
    else
      status=$?
      [ "$source" = "worktree" ] && continue
      [ "$status" -eq 2 ] && return 1
    fi
  done

  case "$default" in
    [tT][rR][uU][eE]|[yY][eE][sS]|1|[oO][nN]) return 0 ;;
  esac
  return 1
}

# ── worktree-setup integration (break / repair / verify / setup) ────────────

_gtr_ext_setup_script() {
  local script="$GTR_EXT_SETUP_SCRIPTS/$1.py"
  shift
  if [ ! -f "$script" ]; then
    log_error "Missing worktree setup script: $script"
    return 1
  fi
  command uv run --no-project python "$script" "$@"
}

_gtr_ext_setup_in_dir() {
  local dir="$1" mode="$2"
  shift 2
  case "$mode" in
    break|repair|verify)
      (cd "$dir" && _gtr_ext_setup_script "$mode" "$@")
      ;;
    setup)
      local hook_status
      (cd "$dir" && _gtr_ext_setup_script repair "$@") || return $?
      (cd "$dir" && _gtr_ext_repo_setup) || return $?
      (cd "$dir" && _gtr_ext_setup_script verify "$@")
      ;;
  esac
}

# Repository hooks override discovery, including untrusted hooks: never run a
# guessed command in place of a deliberately configured one.
_gtr_ext_repo_setup() {
  local dir="${1:-$PWD}" allow_auto="${2:-1}"
  local repo_root branch
  repo_root=$(cd "$dir" && discover_repo_root) || return $?
  branch=$(cd "$dir" && get_current_branch) || return $?
  if declare -F _hooks_phase_status >/dev/null; then
    hook_status=$(cd "$dir" && _hooks_phase_status postCreate) || return $?
    if [ "$hook_status" != "none" ]; then
      run_hooks_in postCreate "$dir" REPO_ROOT="$repo_root" WORKTREE_PATH="$dir" BRANCH="$branch"
      return
    fi
  else
    # New upstream resolves and executes trusted hooks in one pass and
    # reports the result through this dynamically scoped variable.
    local _gtr_hook_status="none"
    run_hooks_in postCreate "$dir" REPO_ROOT="$repo_root" WORKTREE_PATH="$dir" BRANCH="$branch" || return $?
    hook_status="$_gtr_hook_status"
    [ "$hook_status" = "none" ] || return 0
  fi
  if [ "$allow_auto" -eq 1 ]; then
    (cd "$dir" && _gtr_ext_auto_setup)
  fi
}

# Only invoke declared root setup tasks. The repository owns orchestration of
# its packages; we neither recurse into them nor install dependencies.
_gtr_ext_auto_setup() {
  command uv run --no-project python - <<'PY'
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

commands = []
manifest = Path("package.json")
if manifest.is_file():
    package = json.loads(manifest.read_text())
    if package.get("scripts", {}).get("setup"):
        manager = package.get("packageManager", "").split("@", 1)[0]
        if not manager:
            locks = {
                "npm": ("package-lock.json", "npm-shrinkwrap.json"),
                "pnpm": ("pnpm-lock.yaml",),
                "yarn": ("yarn.lock",),
                "bun": ("bun.lock", "bun.lockb"),
            }
            managers = [name for name, files in locks.items()
                        if any(Path(file).is_file() for file in files)]
            if len(managers) > 1:
                sys.exit("Multiple package-manager lockfiles; declare packageManager or configure gtr.hook.postCreate")
            manager = managers[0] if managers else "npm"
        if manager not in ("npm", "pnpm", "yarn", "bun"):
            sys.exit(f"Unsupported packageManager {manager!r}; configure gtr.hook.postCreate")
        commands.append([manager, "run", "setup"])

# Literal root targets only. Dynamic/imported targets can use explicit hooks.
for names, pattern, runner in (
    (("GNUmakefile", "makefile", "Makefile"), r"^setup\s*:(?!=)", "make"),
    (("justfile", ".justfile", "Justfile"), r"^setup\s*:", "just"),
):
    task_file = next((Path(name) for name in names if Path(name).is_file()), None)
    if task_file and re.search(pattern, task_file.read_text(), re.MULTILINE):
        commands.append([runner, "--file", str(task_file), "setup"])

if len(commands) > 1:
    sys.exit("Multiple declared setup tasks; select one with gtr.hook.postCreate")
if commands:
    command = commands[0]
    print(f"==> Repository setup: {shlex.join(command)}", file=sys.stderr, flush=True)
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=sys.stderr)
    except FileNotFoundError:
        sys.exit(f"Setup runner not found: {command[0]}")
    sys.exit(result.returncode if result.returncode >= 0 else 1)
PY
}

# ── new: dirty carryover + automatic setup ──────────────────────────────────

_gtr_ext_dirty_capture() {
  local src="$1" state="$2" file

  mkdir -p "$state/untracked" || return 1
  git -C "$src" diff --binary > "$state/unstaged.patch" || return 1
  git -C "$src" diff --binary --cached > "$state/staged.patch" || return 1
  git -C "$src" ls-files --others --exclude-standard -z > "$state/untracked.zlist" || return 1

  local unmerged
  unmerged="$(git -C "$src" diff --name-only --diff-filter=U 2>/dev/null)" || true
  if [ -n "$unmerged" ]; then
    echo "Not carrying over unmerged/conflicted path(s); resolve them in the source worktree:" >&2
    printf '%s\n' "$unmerged" | sed 's/^/  /' >&2
  fi

  while IFS= read -r -d '' file; do
    [ -n "$file" ] || continue
    mkdir -p -- "$state/untracked/$(dirname -- "$file")" || return 1
    cp -a -- "$src/$file" "$state/untracked/$file" || return 1
  done < "$state/untracked.zlist"
}

_gtr_ext_dirty_apply() {
  local dest="$1" state="$2" file patch applied=0

  for patch in staged unstaged; do
    [ -s "$state/$patch.patch" ] || continue
    # Probe first: a patch that cannot apply at all is skipped, not fatal.
    git -C "$dest" apply --numstat "$state/$patch.patch" >/dev/null 2>&1 || continue
    git -C "$dest" apply --3way "$state/$patch.patch" || return 1
    applied=1
  done
  if [ "$applied" -eq 1 ]; then
    git -C "$dest" reset --mixed >/dev/null || return 1
  fi

  while IFS= read -r -d '' file; do
    [ -n "$file" ] || continue
    if [ -e "$dest/$file" ]; then
      echo "Refusing to overwrite existing untracked path in new worktree: $file" >&2
      return 1
    fi
  done < "$state/untracked.zlist"

  if [ -s "$state/untracked.zlist" ]; then
    cp -a -- "$state/untracked/." "$dest/" || return 1
  fi
}

_gtr_ext_rename cmd_create _gtr_upstream_cmd_create
cmd_create() {
  local _ext_arg _ext_no_setup=0 _ext_has_from=0
  local _ext_pass=()
  for _ext_arg in "$@"; do
    case "$_ext_arg" in
      --no-setup) _ext_no_setup=1 ;;
      --from|--from-current) _ext_has_from=1; _ext_pass[${#_ext_pass[@]}]="$_ext_arg" ;;
      *) _ext_pass[${#_ext_pass[@]}]="$_ext_arg" ;;
    esac
  done

  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    _gtr_upstream_cmd_create ${_ext_pass[@]+"${_ext_pass[@]}"}
    return
  fi

  local _ext_state _ext_has_dirty=0 _ext_source
  _ext_source="$(git rev-parse --show-toplevel)"
  _ext_state="$(mktemp -d "${TMPDIR:-/tmp}/gtr-dirty.XXXXXX")"
  # shellcheck disable=SC2064  # expand now: upstream create exits on failure
  trap "rm -rf -- '$_ext_state'" EXIT

  _gtr_ext_dirty_capture "$_ext_source" "$_ext_state" || exit 1

  if [ -s "$_ext_state/staged.patch" ] || [ -s "$_ext_state/unstaged.patch" ] || [ -s "$_ext_state/untracked.zlist" ]; then
    _ext_has_dirty=1
  fi
  if [ "$_ext_has_dirty" -eq 1 ] && [ "$_ext_has_from" -eq 0 ]; then
    _ext_pass[${#_ext_pass[@]}]="--from-current"
  fi

  _gtr_upstream_cmd_create ${_ext_pass[@]+"${_ext_pass[@]}"}
}

# Called by the bundled create handler after copying and before success output
# or editor/AI launch. cmd_create's locals supply the carryover state.
_gtr_ext_post_create() {
  local dir="$1" skip_hooks="$2"
  if [ "$_ext_has_dirty" -eq 1 ]; then
    if ! _gtr_ext_dirty_apply "$dir" "$_ext_state"; then
      log_error "Created worktree, but dirty change carryover failed: $dir"
      return 1
    fi
    log_info "Carried dirty changes into $dir"
  fi

  if [ "$_ext_no_setup" -eq 0 ]; then
    _gtr_ext_setup_in_dir "$dir" repair --from "$_ext_source" >&2 || return $?
  fi
  if [ "$skip_hooks" -eq 0 ]; then
    local allow_auto=1
    [ "$_ext_no_setup" -eq 0 ] || allow_auto=0
    _gtr_ext_repo_setup "$dir" "$allow_auto" >&2 || return $?
  fi
  if [ "$_ext_no_setup" -eq 0 ]; then
    _gtr_ext_setup_in_dir "$dir" verify --from "$_ext_source" >&2 || return $?
  fi
}

# ── rm: delete the local branch by default ──────────────────────────────────
# Upstream keeps the branch unless --delete-branch is passed, so finished
# worktrees leave stale local branches behind and a later 'new <name>'
# silently reuses one with its long-gone base. Fork default: delete the
# local branch along with the worktree; --keep-branch opts out. Local
# branches only — remote refs are never touched.
_gtr_ext_rename cmd_remove _gtr_upstream_cmd_remove
cmd_remove() {
  local _ext_arg _ext_keep=0
  for _ext_arg in "$@"; do
    if [ "$_ext_arg" = "--keep-branch" ]; then
      _ext_keep=1
    fi
  done

  local _ext_pass=()
  for _ext_arg in "$@"; do
    case "$_ext_arg" in
      --keep-branch) ;;
      --delete-branch)
        if [ "$_ext_keep" -eq 0 ]; then
          _ext_pass[${#_ext_pass[@]}]="$_ext_arg"
        fi
        ;;
      *) _ext_pass[${#_ext_pass[@]}]="$_ext_arg" ;;
    esac
  done
  if [ "$_ext_keep" -eq 0 ]; then
    _ext_pass[${#_ext_pass[@]}]="--delete-branch"
  fi
  _gtr_upstream_cmd_remove ${_ext_pass[@]+"${_ext_pass[@]}"}
}

_gtr_ext_rename _help_rm _gtr_upstream_help_rm
_help_rm() {
  _gtr_upstream_help_rm
  cat <<'EOF'

Fork additions:
  --keep-branch       Keep the local branch after removing the worktree

Default behavior:
  The local branch is deleted along with the worktree (upstream requires an
  explicit --delete-branch). Remote branches are never touched. Each branch
  deletion still asks for confirmation unless --yes is passed.
EOF
}

# ── go: PR-number shorthand ──────────────────────────────────────────────────

# Resolve an open PR number to the worktree checked out on its head branch.
# Returns 0 with the path on stdout, 1 on ambiguity (reported), 2 to fall
# through to upstream resolution.
_gtr_ext_pr_worktree() {
  local pr="$1" head_ref line path branch
  local matches=() labels=()

  command -v gh >/dev/null 2>&1 || return 2

  head_ref="$(gh pr view "$pr" --json headRefName --jq '.headRefName' 2>/dev/null)" || return 2
  [ -n "$head_ref" ] || return 2

  path=""
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) path="${line#worktree }" ;;
      "branch refs/heads/"*)
        branch="${line#branch refs/heads/}"
        if [ -n "$path" ] && [ "$branch" = "$head_ref" ]; then
          matches[${#matches[@]}]="$path"
          labels[${#labels[@]}]="$branch	$path"
        fi
        ;;
    esac
  done <<EOF
$(git worktree list --porcelain 2>/dev/null)
EOF

  case "${#matches[@]}" in
    0) return 2 ;;
    1)
      echo "PR #$pr: $head_ref" >&2
      printf '%s\n' "${matches[0]}"
      return 0
      ;;
    *)
      echo "PR shorthand '$pr' matched multiple worktrees:" >&2
      printf '  %s\n' "${labels[@]}" >&2
      return 1
      ;;
  esac
}

_gtr_ext_rename cmd_go _gtr_upstream_cmd_go
cmd_go() {
  if [ "$#" -eq 1 ]; then
    case "$1" in
      ''|1|*[!0-9]*) ;;
      *)
        local _ext_dir _ext_status=0
        _ext_dir="$(_gtr_ext_pr_worktree "$1")" || _ext_status=$?
        if [ "$_ext_status" -eq 0 ]; then
          printf '%s\n' "$_ext_dir"
          return 0
        elif [ "$_ext_status" -eq 1 ]; then
          exit 1
        fi
        ;;
    esac
  fi
  _gtr_upstream_cmd_go "$@"
}

# ── update: self-update from fork releases ───────────────────────────────────

cmd_update() {
  parse_args "--check
--force" "$@"

  if ! command -v gh >/dev/null 2>&1; then
    log_error "worktree-cli update requires the GitHub CLI (gh)"
    exit 1
  fi

  local tag latest current="$GTR_VERSION"
  tag="$(gh release view -R "$GTR_EXT_RELEASE_REPO" --json tagName --jq '.tagName')" || exit 1
  latest="${tag#v}"

  echo "installed: $current"
  echo "latest:    $latest"

  if [ "${_arg_check:-}" = "1" ]; then
    return 0
  fi
  if [ "$current" = "$latest" ] && [ "${_arg_force:-}" != "1" ]; then
    echo "worktree-cli is already up to date"
    return 0
  fi

  local bin_dir="$HOME/.local/bin" tmp name digest expected staged
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/worktree-cli-update.XXXXXX")"
  # shellcheck disable=SC2064
  trap "rm -rf -- '$tmp'" EXIT

  gh release download "$tag" -R "$GTR_EXT_RELEASE_REPO" -D "$tmp" \
    -p worktree-cli -p git-gtr -p worktree-cli.sha256 || exit 1

  mkdir -p "$bin_dir"
  for name in worktree-cli git-gtr; do
    digest="$(_gtr_ext_sha256 "$tmp/$name")"
    expected="$(awk -v n="$name" '{sub(/^\*/, "", $2)} $2 == n {print $1}' "$tmp/worktree-cli.sha256")"
    if [ -z "$expected" ] || [ "$digest" != "$expected" ]; then
      log_error "Checksum mismatch for $name: expected ${expected:-none}, got $digest"
      exit 1
    fi
    # Stage beside the destination so the final install is an atomic rename.
    staged="$bin_dir/.$name.new"
    cp "$tmp/$name" "$staged"
    chmod 755 "$staged"
    mv -f "$staged" "$bin_dir/$name"
    echo "installed $bin_dir/$name"
  done

  rm -f "${XDG_CACHE_HOME:-$HOME/.cache}/gtr/init-"* 2>/dev/null || true
  echo "updated worktree-cli to $latest"
}

# ── init: zsh completion extras ──────────────────────────────────────────────

_gtr_ext_rename cmd_init _gtr_upstream_cmd_init
cmd_init() {
  local shell="" func_name="gtr" arg prev=""
  for arg in "$@"; do
    if [ "$prev" = "--as" ]; then
      func_name="$arg"
      prev=""
      continue
    fi
    case "$arg" in
      --as) prev="--as" ;;
      -*) ;;
      *) [ -z "$shell" ] && shell="$arg" ;;
    esac
  done

  _gtr_upstream_cmd_init "$@" || return $?
  [ "$shell" = "zsh" ] || return 0

  # Not cached with the upstream init output: appended fresh on every init so
  # fork updates never serve stale extras.
  sed "s/__FUNC__/$func_name/g" <<'EXTRAS'

# worktree-cli fork extras: completion for helper commands and flags
if (( $+functions[___FUNC___completion] )); then
  (( $+functions[___FUNC___upstream_completion] )) || functions[___FUNC___upstream_completion]=$functions[___FUNC___completion]
  ___FUNC___completion() {
    ___FUNC___upstream_completion
    local _gtr_current_word="${words[CURRENT]:-}"
    if (( CURRENT == 2 )); then
      local -a _gtr_helper_commands=(
        'break:Detach the current worktree from main shared state'
        'repair:Repair the current worktree environment'
        'verify:Verify the current worktree environment'
        'setup:Repair, run repository setup, and verify the worktree'
        'update:Update worktree-cli to the latest release'
      )
      _describe 'worktree-cli helpers' _gtr_helper_commands
    fi
    if [[ "${words[2]}" == "new" && "$_gtr_current_word" == -* ]]; then
      compadd -- --no-setup
    fi
    if [[ "${words[2]}" == "rm" && "$_gtr_current_word" == -* ]]; then
      compadd -- --keep-branch
    fi
    if [[ "${words[2]}" == (repair|verify|setup) && "$_gtr_current_word" == -* ]]; then
      compadd -- --from
    fi
    if [[ "${words[2]}" == "update" && "$_gtr_current_word" == -* ]]; then
      compadd -- --check --force
    fi
  }
  compdef ___FUNC___completion __FUNC__
fi
EXTRAS
}

# ── help extras ──────────────────────────────────────────────────────────────

_gtr_ext_rename _help_full _gtr_upstream_help_full
_help_full() {
  _gtr_upstream_help_full
  cat <<'EOF'

────────────────────────────────────────────────────────────────────────────────

FORK EXTENSIONS (ain3sh/worktree-cli):

  new additions:
         Dirty staged, unstaged, and untracked changes are carried from the
         invoking worktree into the new one (--from-current is added
         automatically when needed), then repair, repository setup, and verify.
         --no-setup: skip repair, auto-detected setup, and verify
         --no-hooks: skip repository commands, keeping repair + verify

  rm additions:
         The local branch is deleted along with the worktree by default;
         --keep-branch retains it. Remote branches are never touched.

  break        Detach the current worktree from main's shared environment
  repair [--from WORKTREE]
               Repair the current worktree from a registered source worktree
  verify [--from WORKTREE]
               Verify the current worktree against the same source contract
  setup [--from WORKTREE]
               Repair, run repository setup, then verify the current worktree
  update [--check|--force]
               Update worktree-cli from the latest GitHub release

  go PR shorthand:
         'worktree-cli go <pr-number>' (and 'gtr cd <pr-number>' with shell
         integration) resolves an open PR to the worktree for its head branch
         via the GitHub CLI.
EOF
}

_gtr_ext_rename _help_new _gtr_upstream_help_new
_help_new() {
  _gtr_upstream_help_new
  cat <<'EOF'

Fork additions:
  --no-setup          Skip repair, auto-detected setup, and verify

Default behavior:
  Dirty staged, unstaged, and untracked changes are carried over from the
  invoking worktree, and --from-current is added automatically when carrying
  dirty changes. After dependency repair, explicit postCreate hooks override
  auto-detected root setup tasks (package.json, Makefile, or justfile).
  --no-hooks skips repository commands but keeps dependency repair + verify.
  No dependency install command is added. Setup tasks must be safe for shared
  dependencies; override tasks that install or patch dependencies with hooks.
  worktree-setup scripts run through:
  uv run --no-project python <script>
EOF
}

_help_break() {
  cat <<'EOF'
worktree-cli break - Detach the current worktree from main's shared environment

Usage: worktree-cli break

Runs the worktree-setup skill's break.py in the current directory.
EOF
}

_help_repair() {
  cat <<'EOF'
worktree-cli repair - Repair the current worktree environment

Usage: worktree-cli repair [--from WORKTREE]

Repairs the current worktree from the primary worktree by default. --from
accepts a registered worktree path, directory name, or branch.
EOF
}

_help_verify() {
  cat <<'EOF'
worktree-cli verify - Verify the current worktree environment

Usage: worktree-cli verify [--from WORKTREE]

Verifies the current worktree against the primary worktree by default. --from
accepts the same registered source identifiers as repair.
EOF
}

_help_setup() {
  cat <<'EOF'
worktree-cli setup - Repair, run repository setup, then verify the worktree

Usage: worktree-cli setup [--from WORKTREE]

Runs repair.py, then explicit postCreate hooks or the declared root setup task,
then verify.py. --from is passed to repair and verify. Setup tasks must be safe
for shared dependencies: never install or patch shared dependencies.
EOF
}

_help_update() {
  cat <<'EOF'
worktree-cli update - Update worktree-cli from the latest GitHub release

Usage: worktree-cli update [--check|--force]

Downloads the latest release from ain3sh/worktree-cli, verifies checksums,
and atomically installs into ~/.local/bin. Requires the GitHub CLI (gh).

Options:
  --check             Only report installed and latest versions
  --force             Reinstall even when already on the latest version
EOF
}

# ── dispatch ─────────────────────────────────────────────────────────────────

_gtr_ext_rename main _gtr_upstream_main
main() {
  local cmd="${1:-help}"
  case "$cmd" in
    break|repair|verify|setup)
      shift
      _GTR_CURRENT_COMMAND="$cmd"
      case "${1:-}" in
        -h|--help) show_command_help ;;
      esac
      if [ "$cmd" = "break" ] && [ "$#" -gt 0 ]; then
        log_error "Usage: worktree-cli $cmd"
        exit 1
      fi
      local worktree_root
      worktree_root="$(git rev-parse --show-toplevel)" || return $?
      _gtr_ext_setup_in_dir "$worktree_root" "$cmd" "$@"
      ;;
    update)
      shift
      _GTR_CURRENT_COMMAND="$cmd"
      cmd_update "$@"
      ;;
    *)
      _gtr_upstream_main "$@"
      ;;
  esac
}
