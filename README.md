# worktree-cli

A standalone, single-file distribution of [git-worktree-runner](https://github.com/coderabbitai/git-worktree-runner) — manage git worktrees with ease.

Primary binary: `worktree-cli`
Backward compatibility: `git gtr` continues to work via the installed `git-gtr` shim.

## Install

```bash
curl -fsSL https://ain3sh.com/worktree-cli/install.sh | bash
```
equivalent to:
```bash
curl -fsSL https://raw.githubusercontent.com/ain3sh/worktree-cli/main/scripts/install.sh | bash
```

Or download directly:

```bash
curl -fsSL https://github.com/ain3sh/worktree-cli/releases/latest/download/worktree-cli -o ~/.local/bin/worktree-cli
chmod +x ~/.local/bin/worktree-cli

# Optional compatibility shim for `git gtr`
cat > ~/.local/bin/git-gtr <<'EOF'
#!/usr/bin/env bash
exec "$(dirname "$0")/worktree-cli" "$@"
EOF
chmod +x ~/.local/bin/git-gtr
```

**Requirements:** Bash 3.2+, Git 2.5+

## Quick Start

```bash
# One-time setup (in your repo)
worktree-cli config set gtr.editor.default cursor
worktree-cli config set gtr.ai.default claude

# Daily workflow
worktree-cli new my-feature        # Create worktree
worktree-cli editor my-feature     # Open in editor
worktree-cli ai my-feature         # Start AI tool
worktree-cli rm my-feature         # Clean up when done (deletes the local branch too)

# Recommended shell integration (enables `gwk cd`, `gwk new --cd`, completions)
# Add to ~/.zshrc:
eval "$(worktree-cli init zsh --as gwk)"
```

## Commands

| Command | Description |
|---------|-------------|
| `new <branch>` | Create a worktree for a branch |
| `rm <branch>` | Remove a worktree (deletes its local branch by default; `--keep-branch` opts out) |
| `editor <branch>` | Open worktree in your editor |
| `ai <branch>` | Start AI coding tool in worktree |
| `go <branch>` | Print worktree path (use with `cd "$(worktree-cli go branch)"`) |
| `run <branch> <cmd>` | Run a command inside the worktree |
| `list` | List all worktrees |
| `config` | Get/set configuration |
| `doctor` | Check your setup |
| `adapter` | List available editor & AI adapters |
| `clean` | Remove stale worktrees |

Use `worktree-cli help` for full details and options.

## Fork Extensions

On top of upstream, this build layers in (see `extensions/standalone-extras.sh`):

| Extension | Description |
|-----------|-------------|
| `new` | Carries dirty changes (auto `--from-current`), repairs linked dependencies, runs repository setup, then verifies before opening editor/AI (`--no-setup` to skip automatic setup) |
| `go <pr-number>` | Resolves an open PR to the worktree for its head branch via `gh` (also powers `gwk cd <pr-number>`) |
| `repair` / `verify` / `setup` | Repair or verify linked dependencies; `setup` also runs repository setup between them. `--from <worktree>` selects a registered source by path, directory name, or branch |
| `break` | Detach dependencies and artifacts shared with any registered sibling worktree |
| `update [--check\|--force]` | Self-update from this repo's GitHub releases (checksum-verified, atomic install into `~/.local/bin`) |
| `init zsh` | Appends completion extras for the commands and flags above |

### Command Examples

```bash
# Create worktree from a specific branch
worktree-cli new feature-auth --from develop

# Create parallel worktrees from current branch
worktree-cli new experiment-1 --from-current
worktree-cli new experiment-2 --from-current

# Repair an existing worktree from a healthy sibling
worktree-cli setup --from experiment-1

# Run tests in a worktree
worktree-cli run feature-auth npm test

# Navigate to a worktree
cd "$(worktree-cli go feature-auth)"

# Remove worktree and its local branch (default; remotes are never touched)
worktree-cli rm feature-auth

# Keep the local branch instead
worktree-cli rm feature-auth --keep-branch

# Open main repo (use '1' as identifier)
worktree-cli editor 1
```

## Configuration

Configuration is stored via `git config`. Set per-repo (default) or globally with `--global`.

| Key | Description |
|-----|-------------|
| `gtr.editor.default` | Default editor: `cursor`, `vscode`, `zed`, `vim`, `nvim`, `emacs`, `idea`, etc. |
| `gtr.ai.default` | Default AI tool: `claude`, `aider`, `codex`, `continue`, `cursor`, `gemini`, `opencode` |
| `gtr.worktrees.dir` | Custom worktrees directory (default: `../<repo>-worktrees`) |
| `gtr.copy.include` | File patterns to copy to new worktrees (multi-value) |
| `gtr.hook.postCreate` | Commands to run after creating a worktree (multi-value) |

```bash
# Examples
worktree-cli config set gtr.editor.default vscode
worktree-cli config set gtr.ai.default aider --global
worktree-cli config add gtr.copy.include ".env"
worktree-cli config add gtr.copy.include ".env.local"
worktree-cli config add gtr.hook.postCreate "npm run generate --workspace=apps/cli"
```

### Automatic repository setup

`new` runs **dirty carryover → dependency repair → repository setup → verify**
before reporting success or opening an editor/AI. `setup` reruns the same setup
and verification on an existing worktree, without repeating carryover.

Explicit `gtr.hook.postCreate` commands override automatic discovery. Shared
`.gtrconfig` hooks (`[hooks] postCreate = ...`) retain the existing `worktree-cli
trust` requirement; untrusted hooks are skipped, not replaced by guessed setup.

Without hooks, a single declared **root** setup task runs:

- `package.json`'s `scripts.setup`: `<packageManager> run setup` using npm, pnpm,
  Yarn, or Bun. The `packageManager` field takes precedence over lockfiles; without
  either, npm is used. Conflicting lockfiles require an explicit choice.
- A literal `setup:` target in `GNUmakefile`, `makefile`, or `Makefile`: `make setup`.
- A literal argument-free `setup:` recipe in `justfile`, `.justfile`, or `Justfile`:
  `just setup`.

The root task owns workspace orchestration; packages are not scanned or run a
second time. Multiple declared tasks require an explicit hook, rather than an
arbitrary choice. Other languages/runners and imported or dynamic targets use
the same hooks (for example `uv run scripts/generate.py`). No task means just
repair + verify. Automatic setup uses the existing `uv` Python runtime.

**No dependency installs are added.** Repair reuses hardlinks and symlinks.
Repository setup commands must be safe for shared dependencies: do not install
or patch them. The CLI cannot make arbitrary repository scripts safe. For
Factory, root `npm run setup` applies dependency patches; use the generation-only
override above to fetch CLI artifacts without patching shared dependencies.

`new --no-setup` skips repair, auto-discovery, and verify, but still runs explicit
hooks. `new --no-hooks` skips all repository commands while retaining repair +
verify. Failure returns nonzero and leaves the worktree available for inspection
and retry with `worktree-cli setup`.

## Alternative Installation

### Manual

1. Download the executable:
   ```bash
   curl -fsSL https://github.com/ain3sh/worktree-cli/releases/latest/download/worktree-cli -o worktree-cli
   chmod +x worktree-cli
   ```

2. Move to a directory in your PATH:
   ```bash
   mv worktree-cli ~/.local/bin/
   # or system-wide:
   sudo mv worktree-cli /usr/local/bin/
   ```

### From Source

```bash
git clone https://github.com/ain3sh/worktree-cli.git
cd YOUR_REPO
.github/scripts/build-standalone.sh
./scripts/install.sh
```

## How It Works

This project packages the multi-file [git-worktree-runner](https://github.com/coderabbitai/git-worktree-runner) into a single portable shell script. All libraries and adapters are bundled inline — no external dependencies beyond Bash and Git.

The build script (`.github/scripts/build-standalone.sh`) clones the upstream repo and merges:
- Core libraries (`lib/*.sh`)
- Editor adapters (Cursor, VS Code, Vim, etc.)
- AI tool adapters (Claude, Aider, etc.)
- Dependency checking with install hints

## License

Apache 2.0 — Same as the original [git-worktree-runner](https://github.com/coderabbitai/git-worktree-runner).
