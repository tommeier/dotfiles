old_branch() {
  GIT_COMMITTER_DATE=2020-01-01T12:00:00Z git branch "$@"
}

# Build a standalone detached Git dependency without contacting a package host.
make_mix_worktree() {
  project="$1"
  dependency="$project/apps/example/deps/widget"
  source_url=https://example.org/vendor/widget.git
  git init -q -b trunk "$HOME/package"
  echo source > "$HOME/package/module.ex"
  printf '_build/\n*.swp\n' > "$HOME/package/.gitignore"
  git -C "$HOME/package" add .
  git -C "$HOME/package" commit -qm source
  pin=$(git -C "$HOME/package" rev-parse HEAD)
  mkdir -p apps/example
  echo /deps/ > apps/example/.gitignore
  touch apps/example/mix.exs
  printf '%%{\n  "widget": {:git, "%s", "%s", [ref: "%s"]},\n}\n' "$source_url" "$pin" "$pin" > apps/example/mix.lock
  git add apps/example
  git commit -qm pin
  old_branch merged
  git worktree add -q "$project" merged
  git init -q "$dependency"
  git -C "$dependency" fetch -q "$HOME/package" trunk:refs/remotes/origin/trunk
  git -C "$dependency" remote add origin "$source_url"
  git -C "$dependency" switch -q --detach "$pin"
}
