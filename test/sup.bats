#!/usr/bin/env bats

# shellcheck source=test/worktrees.bash
source "$BATS_TEST_DIRNAME/worktrees.bash"

setup() {
  bats_require_minimum_version 1.5.0
  export HOME REAL_GIT
  HOME="$(cd "$BATS_TEST_TMPDIR" && pwd -P)/home"
  export GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
  export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.org
  export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.org
  export GIT_CONFIG_GLOBAL=/dev/null
  unset SUP_DRY_RUN SUP_PATCH_ID_WINDOW DEBUG
  mkdir -p "$HOME/bin"
  ln -s "$BATS_TEST_DIRNAME/../terminal" "$HOME/.terminal"
  export PATH="$HOME/bin:/opt/homebrew/bin:/usr/bin:/bin"
  REAL_GIT="$(command -v git)"
  export upstream="$HOME/origin.git" repo="$HOME/my repo"
  git init -q --bare -b trunk "$upstream"
  git init -q -b trunk "$repo"
  cd "$repo" || return 1
  echo base > tracked
  git add tracked
  git commit -qm base
  git remote add origin "$upstream"
  git push -qu origin trunk
  git remote set-head origin trunk
  # shellcheck source=terminal/git_commands.sh
  source "$HOME/.terminal/git_commands.sh"
}

has_branch() {
  git show-ref --verify --quiet "refs/heads/$1"
}

advance_remote() {
  git clone -q "$upstream" "$HOME/seed"
  git -C "$HOME/seed" commit -q --allow-empty -m next
  git -C "$HOME/seed" push -q
}

@test "both previews leave the checkout, working directory, refs and fetch state alone" {
  old_branch merged
  git switch -q merged
  advance_remote
  git fetch -q origin
  git --git-dir="$upstream" branch unfetched
  before=$(git show-ref)
  fetched=$(cat .git/FETCH_HEAD)
  run startup --dry-run
  [ "$status" = 0 ]
  [[ $output == *"Would update trunk"* && $output == *"would delete] merged"* ]]
  SUP_DRY_RUN=1 startup
  [ "$(git show-ref)" = "$before" ]
  [ "$(cat .git/FETCH_HEAD)" = "$fetched" ]
  [ "$(git branch --show-current)" = merged ]
  run startup --typo
  [ "$status" != 0 ]
  [ "$(git show-ref)" = "$before" ]
}

@test "remove one clean merged worktree and count both deletions, keeping active work" {
  git config status.showUntrackedFiles no
  for name in clean dirty locked merging published main; do
    old_branch "$name"
    git worktree add -q "$HOME/$name | café" "$name"
  done
  git worktree lock "$HOME/locked | café"
  git worktree add -q --detach "$HOME/detached"
  git worktree add -q -b fresh "$HOME/new" origin/trunk
  git push -q origin published
  touch "$HOME/dirty | café/note"
  git rev-parse HEAD > "$(git -C "$HOME/merging | café" rev-parse --absolute-git-dir)/MERGE_HEAD"
  run startup
  [ "$status" = 0 ]
  [[ $output == *'Removed 1 worktree, 1 branch'* ]]
  [[ $output == *'?? note'* && $output == *'MERGE_HEAD'* && $output != *'worktree-occupied'* ]]
  [ ! -d "$HOME/clean | café" ]
  run ! has_branch clean
  for name in dirty locked merging published main; do
    has_branch "$name"
    [ -d "$HOME/$name | café" ]
  done
  [ -d "$HOME/new" ] && [ -d "$HOME/detached" ]
  [ "$(git --git-dir="$upstream" rev-parse published)" = "$(git rev-parse HEAD)" ]
}

@test "audit multiple repositories, report stashes and duplicate tips without changing them" {
  git switch -qc feature
  git commit -qm unique --allow-empty
  git branch copy
  echo pending >> tracked
  git stash push -qm 'keep me'
  git clone -q "$upstream" "$HOME/other"
  run startup --audit "$repo" "$HOME/other"
  [ "$status" = 0 ]
  [[ $output == *"stash@{0}"*"keep me"* && $output == *"copy, feature"* && $output == *"$HOME/other"* ]]
  [[ $output == *"2 repositories"*"1 stash"*"1 shared tip"* ]]
  has_branch copy
  [ "$(git stash list | wc -l)" -eq 1 ]
  [ "$(git branch --show-current)" = feature ]
}

@test "fast-forward from the fetched ref, stay on a dirty feature and handle a tag collision" {
  old_branch obsolete
  git tag obsolete
  git switch -qc mine
  echo local >> tracked
  advance_remote
  startup
  [ "$(git rev-parse trunk)" = "$(git --git-dir="$upstream" rev-parse trunk)" ]
  [ "$(git branch --show-current)" = mine ]
  grep -q local tracked
  run ! has_branch obsolete
  git show-ref --verify refs/tags/obsolete
}

@test "switch the caller to the default worktree in zsh and macOS bash" {
  git worktree add -q -b active "$HOME/active"
  cd "$HOME/active"
  for shell in /bin/bash /bin/zsh; do
    # shellcheck disable=SC2016 # expand HOME in the child shell
    run "$shell" -c 'source "$HOME/.terminal/git_commands.sh"; startup && pwd'
    [ "$status" = 0 ]
    [ "${lines[${#lines[@]}-1]}" = "$repo" ]
  done
  [ -d "$HOME/active" ]
}

@test "abort before cleanup on failed fetch or divergent default branch" {
  old_branch mine
  git remote add broken "$HOME/nonexistent"
  run startup
  [ "$status" != 0 ]
  has_branch mine
  git remote remove broken
  advance_remote
  git commit -qm divergent --allow-empty
  run startup
  [ "$status" != 0 ]
  has_branch mine
}

@test "squash detection keeps whitespace differences and reverted patches" {
  git switch -qc exact
  echo 'one two' >> tracked
  git commit -qam exact
  git switch -qc spaces trunk
  echo 'onetwo' >> tracked
  git commit -qam spaces
  git switch -qc reversed trunk
  echo data > other
  git add other
  git commit -qm reversed
  git switch -q trunk
  git merge -q --squash reversed
  git commit -qm integration
  git revert --no-edit HEAD
  git merge -q --squash exact
  git commit -qm squash
  git push -q
  startup
  run ! has_branch exact
  has_branch spaces
  has_branch reversed
}

@test "a Git refusal is an error, never a successful deletion" {
  old_branch denied
  printf '#!/bin/sh\nexit 1\n' > .git/hooks/reference-transaction
  chmod +x .git/hooks/reference-transaction
  run startup
  [ "$status" != 0 ]
  [[ $output != *'[deleted]'* ]]
  has_branch denied
}

# Advertise a GitHub URL to the guard only. All Git transport stays on disk.
mock_github() {
  cat > "$HOME/bin/git" <<'MOCK'
#!/bin/sh
if [ "$1 $2" = 'remote get-url' ]; then
  echo git@github.com:fixture/repo.git
else
  exec "$REAL_GIT" "$@"
fi
MOCK
  cat > "$HOME/bin/gh" <<'MOCK'
#!/bin/sh
[ "$1 $2 $3" = 'api --hostname github.com' ] || exit 2
if [ "$4" = 'repos/fixture/repo' ]; then
  echo trunk
  exit
fi
[ "$4 $5" = '--paginate repos/fixture/repo/pulls?state=open&per_page=100' ] || exit 2
[ ! -f "$HOME/offline" ] || exit 1
if [ -f "$HOME/advance" ]; then
  git --git-dir="$upstream" update-ref refs/heads/obsolete "$(cat "$HOME/advance")"
fi
printf '%s\n' pr-head pr-base
MOCK
  chmod +x "$HOME/bin/git" "$HOME/bin/gh"
  for name in pr-head pr-base obsolete other production main; do
    git --git-dir="$upstream" branch "$name"
  done
  git fetch -q origin
}

@test "remote preview and apply protect the default, PR heads and bases, and occupied branches" {
  mock_github
  git worktree add -q -b other "$HOME/other" origin/other
  old_branch obsolete
  run startup remove_remote_branches --dry-run
  [ "$status" = 0 ]
  [[ $output == *"Would delete from origin: obsolete"* ]]
  git --git-dir="$upstream" show-ref --verify refs/heads/obsolete
  has_branch obsolete
  startup remove_remote_branches
  run ! git --git-dir="$upstream" show-ref --verify refs/heads/obsolete
  run ! has_branch obsolete
  for name in trunk pr-head pr-base other production main; do
    git --git-dir="$upstream" show-ref --verify "refs/heads/$name"
  done
}

@test "remote cleanup fails closed if PRs are unknown or one tip changes after fetch" {
  mock_github
  touch "$HOME/offline"
  run startup remove_remote_branches
  [ "$status" != 0 ]
  git --git-dir="$upstream" show-ref --verify refs/heads/obsolete
  rm "$HOME/offline"
  git --git-dir="$upstream" commit-tree -m advance -p trunk 'trunk^{tree}' > "$HOME/advance"
  run startup remove_remote_branches
  [ "$status" != 0 ]
  [ "$(git --git-dir="$upstream" rev-parse obsolete)" = "$(cat "$HOME/advance")" ]
  git --git-dir="$upstream" show-ref --verify refs/heads/other
}

@test "never remove a parent worktree containing another registered checkout" {
  old_branch parent
  git worktree add -q "$HOME/parent" parent
  echo nested/ >> .git/info/exclude
  git worktree add -q --detach "$HOME/parent/nested"
  startup
  has_branch parent
  [ -d "$HOME/parent/nested" ]
}

@test "preview honours an unexported shell variable and refuses unknown paths" {
  old_branch safe
  # shellcheck disable=SC2034 # consumed by the sourced function
  SUP_DRY_RUN=1
  startup
  has_branch safe
  unset SUP_DRY_RUN
  run startup "$HOME"
  [ "$status" != 0 ]
  has_branch safe
}

@test "protect independent scratch clones under ignored paths" {
  old_branch parent
  git worktree add -q "$HOME/parent" parent
  echo .tmp/ >> .git/info/exclude
  git init -q "$HOME/parent/.tmp/scratch"
  run startup
  [ "$status" = 0 ]
  [[ $output == *'contains another checkout'* ]]
  has_branch parent
  [ -d "$HOME/parent/.tmp/scratch/.git" ]
}

mix_checkout() {
  make_mix_worktree "$HOME/merged app"
  git push -q
}

@test "a clean detached Mix dependency at the committed pin permits ordinary worktree removal" {
  mix_checkout
  cache="$dependency/_build/prod/lib/.rebar3/rebar_compiler_erl"
  mkdir -p "$cache"
  touch "$cache/source.dag"
  git -C "$dependency" config 'url.git@example.org:.insteadOf' https://example.org/
  # Main may since have dropped or upgraded the package.
  echo '%{}' > apps/example/mix.lock
  git commit -qam upgrade
  git push -q
  run startup --audit
  [ "$status" = 0 ]
  [[ $output == *'would delete'* && $output == *'pinned Mix'* ]]
  [ -f "$cache/source.dag" ]
  has_branch merged
  run startup
  [ "$status" = 0 ]
  [[ $output == *'Removed 1 worktree, 1 branch'* ]]
  [ ! -d "$project" ]
  run ! has_branch merged
}

expect_kept() {
  run startup
  [ "$status" = 0 ]
  [[ $output == *'contains another checkout'* && $output == *"$1"* ]]
  has_branch merged
  [ -f "$dependency/module.ex" ]
}

@test "a matching folder name alone cannot prove source or commit identity" {
  mix_checkout
  git -C "$dependency" remote set-url origin https://example.org/other/widget.git
  expect_kept 'source'
  git -C "$dependency" remote set-url origin "$source_url"
  git -C "$dependency" commit -qm local --allow-empty
  expect_kept 'commit'
  git -C "$dependency" switch -q --detach "$pin"
  expect_kept 'unreachable'
}

@test "protect unstaged, staged, untracked and ignored work and stashes in a pinned dependency" {
  mix_checkout
  echo draft >> "$dependency/module.ex"
  expect_kept 'local files'
  git -C "$dependency" add module.ex
  expect_kept 'local files'
  git -C "$dependency" stash push -qm 'local change'
  expect_kept 'local refs'
  git -C "$dependency" stash pop -q
  git -C "$dependency" restore module.ex
  touch "$dependency/note"
  expect_kept 'local files'
  mv "$dependency/note" "$dependency/note.swp"
  expect_kept 'local files'
}

@test "protect local branches, incomplete operations and additional dependency worktrees" {
  mix_checkout
  git -C "$dependency" branch saved
  expect_kept 'local refs'
  git -C "$dependency" branch -qd saved
  echo "$pin" > "$dependency/.git/MERGE_HEAD"
  expect_kept 'MERGE_HEAD'
  rm "$dependency/.git/MERGE_HEAD"
  git -C "$dependency" worktree add -q --detach "$HOME/checkout"
  expect_kept 'worktree'
  [ -f "$HOME/checkout/module.ex" ]
}

@test "protect hidden edits, a checked out branch and a pin absent from origin refs" {
  mix_checkout
  git -C "$dependency" update-index --assume-unchanged module.ex
  echo draft >> "$dependency/module.ex"
  expect_kept 'hidden index'
  git -C "$dependency" update-index --no-assume-unchanged module.ex
  git -C "$dependency" restore module.ex
  git -C "$dependency" update-ref -d refs/remotes/origin/trunk
  expect_kept 'absent from origin'
  git -C "$dependency" switch -qc active
  expect_kept 'attached branch'
}

@test "a verified Mix dependency cannot hide a second, independent checkout" {
  mix_checkout
  git init -q "$project/apps/example/deps/other"
  expect_kept 'deps/other'
  [ -d "$project/apps/example/deps/other/.git" ]
}

@test "default checkout fast-forwards in place and respects paused operations" {
  advance_remote
  git rev-parse HEAD > .git/MERGE_HEAD
  before=$(git rev-parse HEAD)
  run startup
  [ "$status" != 0 ]
  [ "$(git rev-parse HEAD)" = "$before" ]
  rm .git/MERGE_HEAD
  startup
  [ "$(git rev-parse HEAD)" = "$(git --git-dir="$upstream" rev-parse trunk)" ]
}

@test "manual cleanup respects occupied and protected branches and reports failure" {
  git worktree add -q -b occupied "$HOME/other"
  git branch development
  git branch "topic/name'quote"
  run delete_local_branch missing
  [ "$status" != 0 ]
  [[ $output != *'[deleted]'* ]]
  delete_all_local_branches <<< 1
  has_branch occupied
  has_branch development
  has_branch trunk
  run ! has_branch "topic/name'quote"
}

@test "branch analysis is read-only, including remote tracking refs that went away" {
  git update-ref refs/remotes/origin/old HEAD
  run analyse_remote_branches
  [ "$status" = 0 ]
  [[ $output == *'origin/old'* ]]
  git show-ref --verify refs/remotes/origin/old
}

@test "ignore rules, tags and history cleanup handle literal names" {
  touch 'ignored file' 'preserve me' 'logged [1].txt' 'logged 1.txt'
  git add .
  git commit -qm files
  echo 'ignored *' > .gitignore
  clear_gitignored_files
  [ -f 'ignored file' ]
  run ! git ls-files --error-unmatch 'ignored file'
  git ls-files --error-unmatch 'preserve me'
  git commit -qm untrack
  git tag "name'quote"
  delete_all_local_tags
  [ -z "$(git tag)" ]
  FILTER_BRANCH_SQUELCH_WARNING=1 delete_file_from_all_git_history 'logged [1].txt'
  run ! git cat-file -e 'HEAD:logged [1].txt'
  git cat-file -e 'HEAD:logged 1.txt'
}

@test "terminal audit highlights dirty files and leaves piped and NO_COLOR output plain" {
  echo edits >> tracked
  export TERM=xterm-256color
  unset NO_COLOR
  run startup --audit
  [ "$status" = 0 ]
  [[ $output == *"1 dirty"* && $output == *"M tracked"* && $output != *$'\033['* ]]
  [[ $output != *"review only"* ]]

  # shellcheck disable=SC2016 # expand HOME inside the tty
  local audit='source "$HOME/.terminal/git_commands.sh"; startup --audit'
  run /usr/bin/script -q /dev/null /bin/zsh -fc "$audit" </dev/null
  [ "$status" = 0 ]
  [[ $output == *$'\033['* && $output == *"AUDIT"* && $output == *"[dirty]"* ]]
  [[ $output == *"~/my repo"* && $output == *"M tracked"* ]]
  run /usr/bin/script -q /dev/null env NO_COLOR=1 /bin/zsh -fc "$audit" </dev/null
  [ "$status" = 0 ]
  [[ $output == *"1 dirty"* && $output != *$'\033['* && $output != *"🔎"* ]]
}

@test "a file created after the batched status scan stops removal" {
  old_branch candidate
  git worktree add -q "$HOME/candidate" candidate
  cat > "$HOME/bin/git" <<'MOCK'
#!/bin/sh
if [ "$2" = "$HOME/candidate" ] && [ "$3" = status ]; then
  "$REAL_GIT" "$@" || exit 1
  echo new > "$HOME/candidate/note"
  exit 0
fi
exec "$REAL_GIT" "$@"
MOCK
  chmod +x "$HOME/bin/git"
  run startup
  [ "$status" != 0 ]
  [[ $output == *"Worktree changed at"* ]]
  [ -f "$HOME/candidate/note" ]
  has_branch candidate
}
