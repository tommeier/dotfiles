#!/usr/bin/env bats

# shellcheck source=test/worktrees.bash
source "$BATS_TEST_DIRNAME/worktrees.bash"

# Exercise the actual entry point with no access to real stores or daemons.
setup() {
  bats_require_minimum_version 1.5.0
  export HOME REAL_GIT
  HOME="$(cd "$BATS_TEST_TMPDIR" && pwd -P)/home"
  export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.org
  export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.org
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
  export PATH="$HOME/bin:/opt/homebrew/bin:/usr/bin:/bin"
  REAL_GIT="$(command -v git)"
  export repo="$HOME/src/repo" base="$HOME/src/repo/.worktrees"
  mkdir -p "$HOME/bin" "$base"
  for name in docker pnpm brew xcrun; do
    printf '#!/bin/sh\nexit 1\n' > "$HOME/bin/$name"
    chmod +x "$HOME/bin/$name"
  done
  printf '#!/bin/sh\nexit 0\n' > "$HOME/bin/brew"
  cd "$repo" || return 1
  git init -q -b main
  echo data > tracked
  git add tracked
  git commit -qm base
  git update-ref refs/remotes/origin/main HEAD
}

make_old() {
  local dir
  dir=$(git -C "$1" rev-parse --absolute-git-dir)
  find "$1" -type f -exec touch -t 202001011200 {} +
  touch -t 202001011200 "$dir/index"
}

clean_disk() {
  "$BATS_TEST_DIRNAME/../bin/clean-disk" --no-caches "$@"
}

@test "preview and apply only remove old clean worktrees with a remote copy" {
  for name in clean dirty local active locked merging; do
    git worktree add -q -b "$name" "$base/$name"
  done
  git -C "$base/local" commit --allow-empty -qm local
  git worktree lock "$base/locked"
  git rev-parse HEAD > "$(git -C "$base/merging" rev-parse --absolute-git-dir)/MERGE_HEAD"
  touch "$base/dirty/note"
  for wt in "$base"/*; do make_old "$wt"; done
  touch "$base/active/tracked"
  run clean_disk
  [ "$status" = 0 ]
  [[ $output == *"would delete 1"* ]]
  [ -e "$base/clean/tracked" ]
  run clean_disk --run
  [ "$status" = 0 ]
  [[ $output == *"deleted 1"* ]]
  [ ! -d "$base/clean" ]
  [ -f "$base/dirty/note" ]
  [ -e "$base/local/tracked" ]
  clean_disk --run --purge-stale
  [ ! -d "$base/dirty" ]
  [ ! -d "$base/local" ]
  git show-ref --verify refs/heads/local
  for name in active locked merging; do [ -e "$base/$name/tracked" ]; done
}

@test "even explicit stale purges preserve scratch repos, links and unpublished detached work" {
  mkdir -p "$base/empty/.tmp" "$base/links"
  ln -s "$HOME/absent" "$base/links/link"
  git init -q "$base/standalone"
  git worktree add -q -b nested "$base/nested"
  git init -q "$base/nested/scratch"
  git worktree add -q --detach "$base/detached"
  git -C "$base/detached" commit -qm unique --allow-empty
  for name in nested standalone detached; do make_old "$base/$name"; done
  clean_disk --run --purge-stale
  [ ! -d "$base/empty" ]
  [ -L "$base/links/link" ]
  [ -d "$base/standalone/.git" ]
  [ -d "$base/nested/scratch/.git" ]
  [ -e "$base/detached/tracked" ]
}

@test "a Git refusal cannot fall back to deleting a directory" {
  git worktree add -q -b refuse "$base/refuse"
  touch "$base/refuse/precious"
  make_old "$base/refuse"
  cat > "$HOME/bin/git" <<'MOCK'
#!/bin/sh
case "$*" in *'worktree remove'*) exit 1 ;; esac
exec "$REAL_GIT" "$@"
MOCK
  chmod +x "$HOME/bin/git"
  run clean_disk --run --purge-stale
  [ "$status" = 1 ]
  [[ $output == *"failed 1"* ]]
  [ -f "$base/refuse/precious" ]
}

old_mix_worktree() {
  make_mix_worktree "$base/merged app"
  git update-ref refs/remotes/origin/main HEAD
  make_old "$project"
}

@test "preview and remove a stale worktree with a pinned Mix checkout through the installed bin symlink" {
  old_mix_worktree
  cache="$dependency/_build/prod/lib/.rebar3/rebar_compiler_erl"
  mkdir -p "$cache"
  touch "$cache/source.dag"
  make_old "$project"
  ln -s "$BATS_TEST_DIRNAME/../bin" "$HOME/.bin"
  index_time=$(stat -f %m "$dependency/.git/index")
  run "$HOME/.bin/clean-disk" --no-caches
  [ "$status" = 0 ]
  [[ $output == *"pinned Mix dependency apps/example/deps/widget"* && $output == *"would delete 1"* ]]
  [ -f "$cache/source.dag" ]
  [ "$(stat -f %m "$dependency/.git/index")" = "$index_time" ]
  run "$HOME/.bin/clean-disk" --no-caches --run
  [ "$status" = 0 ]
  [[ $output == *"pinned Mix dependency"* && $output == *"deleted 1"* ]]
  [ ! -d "$project" ]
  git show-ref --verify refs/heads/merged
}

@test "pinned dependencies respect activity, locks and normal dirty-worktree protection" {
  old_mix_worktree
  touch "$dependency/module.ex"
  clean_disk --run --purge-stale
  [ -f "$dependency/module.ex" ]
  make_old "$project"
  git worktree lock "$project"
  clean_disk --run --purge-stale
  [ -f "$dependency/module.ex" ]
  git worktree unlock "$project"
  touch "$project/draft"
  make_old "$project"
  clean_disk --run
  [ -f "$project/draft" ]
  clean_disk --run --purge-stale
  [ ! -d "$project" ]
}

@test "a stale purge cannot discard nested edits or a stash" {
  old_mix_worktree
  touch "$project/draft"
  echo draft >> "$dependency/module.ex"
  make_old "$project"
  run clean_disk --run --purge-stale
  [ "$status" = 0 ]
  [[ $output == *"apps/example/deps/widget (local files)"* ]]
  grep -q draft "$dependency/module.ex"
  git -C "$dependency" stash push -qm draft
  make_old "$project"
  run clean_disk --purge-stale
  [ "$status" = 0 ]
  [[ $output == *"local refs or stashes"* && $output == *'would delete 0'* ]]
  run clean_disk --run --purge-stale
  [ "$status" = 0 ]
  [[ $output == *"local refs or stashes"* ]]
  git -C "$dependency" rev-parse --verify refs/stash
  [ -f "$project/draft" ]
}

@test "a verified dependency never hides a second checkout, even with --purge-stale" {
  old_mix_worktree
  git init -q "$project/apps/example/deps/scratch"
  make_old "$project"
  run clean_disk --run --purge-stale
  [ "$status" = 0 ]
  [[ $output == *"contains another checkout at apps/example/deps/scratch"* ]]
  [ -d "$project/apps/example/deps/scratch/.git" ]
}

@test "failure to run the shared verifier leaves the worktree in place" {
  old_mix_worktree
  printf '#!/bin/sh\nexit 1\n' > "$HOME/bin/ruby"
  chmod +x "$HOME/bin/ruby"
  run clean_disk --run --purge-stale
  [ "$status" = 0 ]
  [[ $output == *"cannot verify nested checkouts"* && $output == *'deleted 0'* ]]
  [ -f "$dependency/module.ex" ]
}

@test "a worktree that advances during verification survives cleanup" {
  old_mix_worktree
  export REAL_RUBY
  REAL_RUBY=$(command -v ruby)
  cat > "$HOME/bin/ruby" <<'MOCK'
#!/bin/sh
"$REAL_RUBY" "$@" || exit 1
git -C "$base/merged app" commit --allow-empty -qm 'new work'
MOCK
  chmod +x "$HOME/bin/ruby"
  run clean_disk --run
  [ "$status" = 0 ]
  [[ $output == *"HEAD changed"* && $output == *"deleted 0"* ]]
  [ "$(git -C "$project" log -1 --format=%s)" = 'new work' ]
}

# Give both previews the same known sizes, independent of APFS block allocation.
cache_fixture() {
  mkdir -p "$HOME/Library/pnpm/store" "$HOME/Library/Caches/Google" "$HOME/Library/Caches/Other Tools"
  cat > "$HOME/bin/du" <<'MOCK'
#!/bin/sh
echo "$*" >> "$HOME/scans"
case "$*" in
  *-d1*) printf '9000\t%s/Library/Caches\n8000\t%s/Library/Caches/Other Tools\n' "$HOME" "$HOME" ;;
  *pnpm/store) printf '3072\t%s\n' "$2" ;;
  *Google) printf '1024\t%s\n' "$2" ;;
  *) exec /usr/bin/du "$@" ;;
esac
MOCK
  cat > "$HOME/bin/docker" <<'MOCK'
#!/bin/sh
echo "$*" >> "$HOME/scans"
MOCK
  chmod +x "$HOME/bin/du" "$HOME/bin/docker"
}

@test "quick preview measures the same targets and skips only reports" {
  cache_fixture
  local disk="$BATS_TEST_DIRNAME/../bin/clean-disk"
  run "$disk"
  [ "$status" = 0 ]
  [[ $output == *"4.0 MiB estimated reclaim"* && $output == *"Other Tools"* ]]
  [[ $output == *"iOS simulator"* && $output != *$'\033['* ]]
  grep -q 'system df' "$HOME/scans"
  : > "$HOME/scans"
  run "$disk" --quick
  [ "$status" = 0 ]
  [[ $output == *"4.0 MiB estimated reclaim"* && $output != *"Other Tools"* && $output != *"iOS simulator"* ]]
  run ! grep -Eq 'system df|-d1' "$HOME/scans"
  grep -q 'volume ls' "$HOME/scans"
  [ -d "$HOME/Library/pnpm/store" ]
  [ -d "$HOME/Library/Caches/Google" ]

  : > "$HOME/scans"
  run "$disk" --quick --run
  [ "$status" = 0 ]
  run ! grep -Eq 'pnpm/store|Google' "$HOME/scans"
  [ ! -d "$HOME/Library/pnpm/store" ]
  [ ! -d "$HOME/Library/Caches/Google" ]
  [ -d "$HOME/Library/Caches/Other Tools" ]
}

@test "macOS bash preview ranks reclaimable sizes in a terminal and respects NO_COLOR" {
  cache_fixture
  export TERM=xterm-256color
  unset NO_COLOR
  local disk="$BATS_TEST_DIRNAME/../bin/clean-disk"
  run /usr/bin/script -q /dev/null /bin/bash "$disk" --quick </dev/null
  [ "$status" = 0 ]
  [[ $output == *$'\033['* && $output == *"█"*"75%"*"pnpm"*"25%"*"App caches"* ]]
  run /usr/bin/script -q /dev/null env NO_COLOR=1 /bin/bash "$disk" --quick </dev/null
  [ "$status" = 0 ]
  [[ $output == *"4.0 MiB estimated reclaim"* && $output != *$'\033['* && $output != *"🧹"* ]]
}

@test "one scan counts old session files with newlines and excludes recent sessions" {
  local sessions="$HOME/.codex/sessions"
  mkdir -p "$sessions"
  printf 'old' > "$sessions/"$'old\nfile'
  touch -t 202001011200 "$sessions/"$'old\nfile'
  printf 'new' > "$sessions/new"
  run clean_disk --quick
  [ "$status" = 0 ]
  [[ $output == *"1 KiB"*"sessions (1 file older"*"1 KiB estimated reclaim"* ]]
  clean_disk --quick --run
  [ ! -f "$sessions/"$'old\nfile' ]
  [ -f "$sessions/new" ]
}

@test "normal and quick cleanup preserve Terraform providers linked from existing checkouts" {
  local disk="$BATS_TEST_DIRNAME/../bin/clean-disk"
  local cache="$HOME/.cache/terraform-plugins" provider="registry.terraform.io/hashicorp/google/7.44.0/darwin_arm64"
  local data="$repo/.terraform/providers" validation="$repo/.tmp/terraform-validate-data/providers"
  mkdir -p "$cache/$provider" "$cache/terraform-test/$provider" "$data/${provider%/*}" "$validation/${provider%/*}"
  echo installed > "$cache/$provider/plugin"
  echo installed > "$cache/terraform-test/$provider/plugin"
  ln -s "$cache/$provider" "$data/$provider"
  ln -s "$cache/terraform-test/$provider" "$validation/$provider"
  run "$disk"
  [ "$status" = 0 ]
  [[ "$output" != *"$cache"* ]]
  for mode in normal quick; do
    mkdir -p "$HOME/.cache/buildkite"
    if [[ $mode == quick ]]; then "$disk" --run --quick; else "$disk" --run; fi
    [ -f "$data/$provider/plugin" ]
    [ -f "$validation/$provider/plugin" ]
    [ ! -d "$HOME/.cache/buildkite" ]
  done
}

@test "reject invalid options before touching even one old session" {
  mkdir -p "$HOME/.codex/sessions" "$HOME/.codex/archived_sessions"
  touch -t 202001011200 "$HOME/.codex/sessions/old"
  touch -t "$(date -v-60H +%Y%m%d%H%M)" "$HOME/.codex/archived_sessions/recent"
  run ! clean_disk --run --keep-days 1
  run ! clean_disk --run --keep-days 2
  run ! clean_disk --run --keep-days
  run ! clean_disk --run --sessions-cap-gb 1+1
  run ! clean_disk --run --stale-days 6
  [ -f "$HOME/.codex/sessions/old" ]
  clean_disk --run --keep-days 3
  [ ! -e "$HOME/.codex/sessions/old" ]
  [ -f "$HOME/.codex/archived_sessions/recent" ]
}

@test "pnpm cannot redirect cleanup to a project, a broad directory or a linked store" {
  mkdir -p "$HOME/Library/pnpm" "$HOME/Library/Caches" "$HOME/.cache/terraform-plugins"
  touch "$HOME/.cache/terraform-plugins/precious"
  ln -s "$HOME/.cache/terraform-plugins" "$HOME/Library/pnpm/store"
  ln -s "$HOME/.cache/terraform-plugins" "$HOME/Library/Caches/Google"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nprintf "%%s\\\\n" "$STORE"\n' > "$HOME/bin/pnpm"
  export STORE
  for STORE in "$HOME" "$repo" "$HOME/Library/pnpm/store" "$HOME/Library/pnpm/store/.." "$HOME/.cache/terraform-plugins"; do
    run "$BATS_TEST_DIRNAME/../bin/clean-disk" --run --quick
    [ "$status" = 0 ]
    [[ "$output" == *"skipped unrecognised pnpm"* ]]
    [ -f "$HOME/.cache/terraform-plugins/precious" ]
    [ -f "$repo/tracked" ]
    [ -L "$HOME/Library/pnpm/store" ]
  done
}

@test "preview identifies stopped-only volumes and prune output is compact unless verbose" {
  cat > "$HOME/bin/docker" <<'MOCK'
#!/bin/sh
case "$*" in
  'container ls -aq') echo abc ;;
  'container inspect '*) printf 'running shared\nexited shared stopped-only\n' ;;
  'builder prune '*) printf 'hundreds-of-layers\nTotal: 42 MB\n' ;;
esac
MOCK
  run clean_disk --quick
  [ "$status" = 0 ]
  [[ "$output" == *"stopped-only"* && "$output" != *"shared"* ]]
  run clean_disk --run
  [ "$status" = 0 ]
  [[ "$output" == *"42 MB"* && "$output" != *"hundreds-of-layers"* ]]
  run clean_disk --run --verbose
  [[ "$output" == *"hundreds-of-layers"* ]]
}

@test "cleanup continues after failures, reports residual size and exits non-zero" {
  cache_fixture
  printf '#!/bin/sh\ncase "$*" in "builder prune "*) exit 9;; esac\n' > "$HOME/bin/docker"
  printf '#!/bin/sh\nexit 9\n' > "$HOME/bin/brew"
  cat > "$HOME/bin/rm" <<'MOCK'
#!/bin/sh
case "$*" in *Google) exit 1;; esac
exec /bin/rm "$@"
MOCK
  chmod +x "$HOME/bin/rm"
  run "$BATS_TEST_DIRNAME/../bin/clean-disk" --quick --run
  [ "$status" = 1 ]
  [[ "$output" == *"Docker builder prune"*"1.0 MiB remaining"*"Homebrew cleanup"*"3 failures"* ]]
  [ -d "$HOME/Library/Caches/Google" ]
  [ ! -d "$HOME/Library/pnpm/store" ]
}

@test "the size cap handles newlines and leaves recent files and links intact" {
  local sessions="$HOME/.codex/sessions"
  mkdir -p "$sessions"
  # Simulate a full store without allocating a gigabyte.
  cat > "$HOME/bin/du" <<'MOCK'
#!/bin/sh
case "$2" in
  */.codex/sessions) echo 1048577 ;;
  *) exec /usr/bin/du "$@" ;;
esac
MOCK
  chmod +x "$HOME/bin/du"
  echo file > "$sessions/"$'old\nfile'
  touch -t "$(date -v-5d +%Y%m%d%H%M)" "$sessions/"$'old\nfile'
  touch "$sessions/old" "$sessions/new"
  ln -s "$repo/tracked" "$sessions/link"
  run clean_disk --quick --sessions-cap-gb 1
  [ "$status" = 0 ]
  [[ "$output" == *"delete 1 file,"* ]]
  [ -f "$sessions/"$'old\nfile' ]
  clean_disk --quick --run --sessions-cap-gb 1
  [ ! -f "$sessions/"$'old\nfile' ]
  [ -f "$sessions/old" ] && [ -f "$sessions/new" ]
  [ -L "$sessions/link" ] && [ -f "$repo/tracked" ]
}

@test "a linked Codex parent cannot redirect age or size cleanup" {
  mkdir -p "$HOME/elsewhere/sessions"
  ln -s "$HOME/elsewhere" "$HOME/.codex"
  touch -t 202001011200 "$HOME/elsewhere/sessions/old"
  run clean_disk --quick --run --sessions-cap-gb 1
  [ "$status" = 0 ]
  [[ "$output" == *"skipped linked log directory"* ]]
  [ -f "$HOME/elsewhere/sessions/old" ]
}
