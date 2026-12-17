#!/usr/bin/env bats

# Exercise the actual entry point with no access to real stores or daemons.
setup() {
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
  [[ $output == *"failed 1"* ]]
  [ -f "$base/refuse/precious" ]
}
