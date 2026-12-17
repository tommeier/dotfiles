# Dotfiles

Personal configuration files for macOS with zsh, oh-my-zsh, and powerlevel10k.

## Quick Start (Fresh macOS Install)

```bash
# Clone the repo
git clone git@github.com:tommeier/dotfiles.git ~/src/personal/dotfiles

# Run the bootstrap script
~/src/personal/dotfiles/bin/bootstrap
```

The bootstrap script will:
1. Install Xcode Command Line Tools
2. Install Homebrew and packages from Brewfile
3. Install Oh My Zsh and Powerlevel10k
4. Set up fzf key bindings
5. Install dotfiles
6. Optionally apply macOS defaults

## Manual Installation

### Prerequisites

```bash
# Homebrew
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# Core dependencies
brew bundle --file=~/src/personal/dotfiles/Brewfile

# Oh My Zsh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"

# Powerlevel10k theme
git clone --depth=1 https://github.com/romkatv/powerlevel10k.git $ZSH_CUSTOM/themes/powerlevel10k
```

### Install Dotfiles

```bash
cd ~/src/personal/dotfiles
REPLACE_ALL=true rake install
```

Without `REPLACE_ALL=true`, you'll be prompted for each existing file.

### Apply macOS Defaults

```bash
./bin/macos
```

This applies sensible macOS defaults (fast key repeat, Finder settings, Dock config, etc.). Requires restart to take full effect.

## Features

### Modern CLI Tools

The dotfiles integrate these modern replacements (install via `brew bundle`):

| Tool | Replaces | Description |
|------|----------|-------------|
| `rg` (ripgrep) | `grep` | Fast, recursive search |
| `fd` | `find` | User-friendly find |
| `bat` | `cat` | Syntax highlighting |
| `eza` | `ls` | Better file listing with icons |
| `fzf` | - | Fuzzy finder (Ctrl+R, Ctrl+T) |
| `zoxide` | `cd` | Smarter directory navigation |
| `delta` | `diff` | Better git diffs |
| `lazygit` | - | Terminal UI for git |
| `htop` | `top` | Better process viewer |

### Project Switching

Quickly navigate to projects with tab completion:

```bash
p some_project<Tab>
```

Configure project root directories in `terminal/completion_scripts/project_completion_roots`:

```
~/src/
~/src/personal/
~/src/work/
```

### Disk Cleanup

`clean-disk` reclaims space from old Codex session logs, stale Git worktrees, the pnpm store,
Docker, Xcode DerivedData and app caches. Use `--sessions-cap-gb N` for an optional log size cap.

```bash
clean-disk                   # preview removals and estimated space
cleandisk --quick            # same estimate without the extra reports
clean-disk --run             # apply normal cleanup
clean-disk --purge-stale     # preview the optional worktree purge
clean-disk --help
```

`cleandisk` is a shell alias for `clean-disk`. The preview ranks estimated savings by category.
Docker and Homebrew cleanup can free additional space. After a run, the summary shows the change
in free space on the volume containing your home directory.

`--quick` skips Docker's size report, the simulator list and the largest-cache survey.
With `--run` it also skips measuring the pnpm and app caches before deleting them.
The same worktree checks and deletion rules apply in both modes.

`clean-disk` preserves `~/.cache/terraform-plugins` in every mode. Terraform links provider
directories in existing checkouts directly to this cache. Deleting it leaves broken symlinks
that can prevent `terraform init` from reinstalling the providers.

Normal runs only remove clean linked worktrees with a remote copy, an index at least a day old
and no files touched in the last seven days. `--run --purge-stale` can **discard uncommitted edits**
and remove worktrees on unpublished branches after 14 days of inactivity. Set `--stale-days N`
to adjust that threshold (minimum seven days). Locks, unfinished Git operations and unpublished
detached commits stay protected. Even with `--purge-stale`, nested repositories must pass the
[same checks as `sup`](#git-helpers). If verification fails, the worktree stays in place.

To run normal cleanup on Mondays and Thursdays at 12:30, check a manual run first.

```bash
rake launchd
```

This copies `launchd/au.xmo.clean-disk.plist` into `~/Library/LaunchAgents`
(copied, not symlinked — launchd rejects symlinked plists) and loads it via
`launchctl bootstrap`. Logs land in `~/.cache/xmo-cleanup/launchd.log`.

### Git Helpers

| Command | Description |
|---------|-------------|
| `sup` / `startup` | Fetch and prune, fast-forward the default branch from origin, then remove merged local worktrees and branches. |
| `sup --dry-run` / `sup -n` | Preview from the last fetch. `SUP_DRY_RUN=1 sup` also works. |
| `sup --audit [PATH ...]` | Preview one or more clones with file status, detached and unfinished work, stash IDs and local names sharing a commit. |
| `remote_sup` | Also delete merged branches on GitHub origin. Preview with `remote_sup --dry-run`. |
| `lg` | Open lazygit |
| `gcob` | Fuzzy checkout branch (fzf + git) |
| `glog` | Fuzzy search git log (fzf + git) |

From the parent directory, run `sup --audit xmo xmo_2 xmo_3` to check three clones together.
The audit shows per-repository results and combined totals. A dirty worktree counts as kept.
Both previews leave the shell, checkouts and refs alone. A later `sup` fetches first, so the result can change.
Stashes are never dropped. Sharing a commit is a review hint and never a reason to delete a branch.

`sup` returns a clean checkout to the default branch, or changes into its existing worktree.
Dirty and detached checkouts stay put. It keeps locked worktrees, unfinished operations,
branches still published on a remote and new branches with only a creation reflog
entry in the last 24 hours. Git's normal ignore rules apply to local files. Lock a worktree
with `git worktree lock PATH` to keep its ignored data.

`sup` and `clean-disk` share one check for nested Git repositories. Only ignored Mix dependencies
under `deps/<name>` qualify. Each must be a standalone, detached checkout matching the source and commit
in that worktree’s committed `mix.lock`. The commit must be reachable from a cached origin ref.
Local branches, stashes, unreachable objects, hidden edits and extra files block removal.
Only Rebar’s ignored compiler cache (`source.dag`) is allowed. Both previews name the verified
dependencies or show the first path that blocked cleanup.

Ancestry is checked against the fetched origin tip. Squashes require identical changes to paths,
file modes and contents, with the affected files still matching upstream. `SUP_PATCH_ID_WINDOW`
sets the number of recent non-merge commits to compare (500 by default, 0 disables squash checks).
Unoccupied branches older than that window only get the ancestry check.

`remote_sup` checks GitHub even during preview. It needs `gh` access to the default branch and all
open pull requests. It excludes their heads and bases, occupied branches and protected names.
A changed remote tip blocks the whole deletion batch. Other remotes are only fetched.

In a terminal, `sup` and `clean-disk` highlight actions and shorten paths. For plain text and
full paths, set `NO_COLOR=1` or pipe the output. Redirected logs stay free of terminal formatting.

The helpers use Ruby's standard library. Run `bats test` to test with disposable repositories.

### Docker Shortcuts

| Command | Description |
|---------|-------------|
| `d`, `dps`, `dpsa` | Docker, ps, ps -a |
| `dc`, `dcu`, `dcd` | Docker Compose up/down |
| `dsh <container>` | Shell into container |
| `docker_prune_all` | Remove all Docker resources (with confirmation) |

### Rails/Ruby Shortcuts

| Command | Description |
|---------|-------------|
| `be` | `bundle exec` |
| `bi`, `bu`, `bo` | bundle install/update/outdated |
| `brc`, `brs` | Rails console/server |
| `brdb`, `brdbr` | Rails db:migrate/rollback |
| `ber`, `berf` | RSpec, RSpec --fail-fast |

### GitHub CLI

| Command | Description |
|---------|-------------|
| `ghpr`, `ghprv` | Create PR, view PR in browser |
| `ghprc`, `ghprm` | Checkout PR, merge PR |
| `ghrepo` | Open repo in browser |

### Other Aliases

| Command | Description |
|---------|-------------|
| `reload` | Reload zsh configuration |
| `flushdns` | Flush DNS cache |
| `please` | Re-run last command with sudo |
| `o` / `of` | Open current dir / in Finder |
| `ip` / `localip` | Get public/local IP |
| `portused 3000` | Check what's using a port |
| `..`, `...`, `....` | Navigate up directories |
| `mkcd dir` | Make directory and cd into it |

## Customization

### Machine-Specific Configuration

Create `~/.localrc` for settings specific to one machine. This file is sourced automatically and is not tracked in git. Use it for:

- Private environment variables
- Work-specific configurations  
- GPG signing key (auto-detected by `rake install`)

**Important:** Never commit secrets. Use a password manager or 1Password CLI for actual credentials.

### Security

- GPG signing is auto-configured during install
- History ignores commands prefixed with space (`HIST_IGNORE_SPACE`)
- `.localrc` has 600 permissions (owner-only)
- Destructive commands require confirmation

## Directory Structure

```
├── bin/
│   ├── bootstrap         # Fresh install script
│   ├── macos             # macOS defaults script
│   └── tagversions       # Version tagging script
├── terminal/
│   ├── aliases.sh        # Shell aliases
│   ├── docker_commands.sh
│   ├── exports.sh        # Environment variables
│   ├── git_commands.sh   # Git helpers + GPG setup
│   ├── modern_tools.sh   # fzf, rg, bat, eza integration
│   ├── paths.sh
│   ├── rails_commands.sh
│   ├── server_commands.sh
│   ├── completion_scripts/
│   └── zsh/
├── Brewfile              # Homebrew packages
├── editorconfig          # Editor settings
├── gitconfig.erb         # Git config (templated)
├── zshrc                 # Main zsh config
└── Rakefile              # Installation tasks
```

## Troubleshooting

### GPG Signing Not Working

```bash
# Check current configuration
check_gpg_signing

# Auto-detect and configure GPG key
setup_gpg_signing_key

# Regenerate gitconfig
cd ~/src/personal/dotfiles && REPLACE_ALL=true rake install
```

### Shell Not Loading Correctly

```bash
# Check for syntax errors
zsh -n ~/.zshrc

# Reload configuration
source ~/.zshrc
# or
reload
```

### Tools Not Found

Make sure Homebrew packages are installed:

```bash
brew bundle --file=~/src/personal/dotfiles/Brewfile
```

## License

See [LICENSE](LICENSE).
