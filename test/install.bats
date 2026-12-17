#!/usr/bin/env bats

setup() {
  bats_require_minimum_version 1.5.0
  export HOME GPG_SIGNING_KEY=ABC123
  HOME="$(cd "$BATS_TEST_TMPDIR" && pwd -P)/home with spaces"
  export PATH="/usr/bin:/bin:/opt/homebrew/bin"
  unset DRY_RUN REPLACE_ALL
  mkdir -p "$HOME"
  cd "$BATS_TEST_DIRNAME/.." || return 1
}

install_task() {
  ruby -rrake -e 'load "./Rakefile"; Rake::Task[ARGV.fetch(0)].invoke' "$1"
}

@test "preview is read-only and installation is repeatable with the full prompt and status line" {
  install_task preview
  [ -z "$(ls -A "$HOME")" ]
  install_task install
  [ -L "$HOME/.p10k.zsh" ]
  [ -x "$HOME/.claude/statusline.sh" ]
  [ -f "$HOME/.claude/settings.json" ] && [ ! -L "$HOME/.claude/settings.json" ]
  install_task install
  [ -z "$(find "$HOME" -name 'dotfiles-backup-*')" ]
}

@test "conflicts, including dangling links, survive by default and are backed up on replacement" {
  mkdir -p "$HOME/.terminal"
  touch "$HOME/.terminal/mine"
  ln -s "$HOME/absent" "$HOME/.zshrc"
  install_task install
  [ -f "$HOME/.terminal/mine" ]
  [ "$(readlink "$HOME/.zshrc")" = "$HOME/absent" ]
  REPLACE_ALL=true install_task install
  [ -L "$HOME/.terminal" ] && [ -f "$HOME/.zshrc" ]
  backups=("$HOME"/dotfiles-backup-*)
  [ -f "${backups[0]}/.terminal/mine" ]
  [ -L "${backups[0]}/.zshrc" ]
}

@test "reinstall keeps local Claude hooks, git helper sections and signing settings" {
  mkdir -p "$HOME/.claude"
  echo '{"model":"local","hooks":{"Stop":[1]},"custom":true}' > "$HOME/.claude/settings.json"
  printf '[credential "https://example.com"]\n  helper = fixture\n' > "$HOME/.gitconfig"
  echo 'export GPG_SIGNING_KEY="F00D"' > "$HOME/.localrc"
  echo 'export GPG_SIGNING_KEY="BAD"' > "$HOME/.privaterc"
  REPLACE_ALL=true install_task install
  install_task gitconfig
  ruby -rjson -e 's=JSON.parse(File.read(ARGV[0])); abort unless s["model"]=="local" && s.dig("hooks","Stop")==[1] && s["custom"] && s["statusLine"]' "$HOME/.claude/settings.json"
  [ "$(git config --file "$HOME/.gitconfig" --get-all credential.https://example.com.helper)" = fixture ]
  [ "$(git config --file "$HOME/.gitconfig" --get-all user.signingkey)" = F00D ]
}

@test "launch agent is rendered for this checkout and home without a login shell" {
  DRY_RUN=true install_task launchd > "$BATS_TEST_TMPDIR/job.plist"
  plutil -lint "$BATS_TEST_TMPDIR/job.plist"
  grep -Fq "$PWD/bin/clean-disk" "$BATS_TEST_TMPDIR/job.plist"
  grep -Fq "$HOME/.cache/xmo-cleanup/" "$BATS_TEST_TMPDIR/job.plist"
  run ! grep -F '/bin/zsh' "$BATS_TEST_TMPDIR/job.plist"
  [ ! -d "$HOME/Library/LaunchAgents" ]
}

@test "login commands get shims without interactive setup and login terminals read zshrc once" {
  cp zprofile "$HOME/.zprofile"
  # shellcheck disable=SC2016
  echo 'echo loaded >> "$HOME/loads"' > "$HOME/.zshrc"
  export ZDOTDIR="$HOME"
  # shellcheck disable=SC2016
  /bin/zsh -lc '[[ ":$PATH:" == *":$HOME/.local/share/mise/shims:"* ]]'
  [ ! -f "$HOME/loads" ]
  # A later PATH export (e.g. by Homebrew) must preserve uniqueness too.
  # shellcheck disable=SC2016
  /bin/zsh -lic 'export PATH=/usr/bin:/bin:/usr/bin; [[ $#path -eq 2 ]]'
  [ "$(cat "$HOME/loads")" = loaded ]
}

@test "clearing build data preserves archives, device backups and simulators in Bash and Zsh" {
  for shell in /bin/bash /bin/zsh; do
    for dir in "Developer/Xcode/DerivedData" "Developer/Xcode/Archives" "Application Support/MobileSync/Backup" "Developer/CoreSimulator"; do
      mkdir -p "$HOME/Library/$dir"
      touch "$HOME/Library/$dir/marker"
    done
    "$shell" -c 'source terminal/xcode_commands.sh; clear_xcode_data'
    [ ! -e "$HOME/Library/Developer/Xcode/DerivedData/marker" ]
    run ! "$shell" -c 'source terminal/xcode_commands.sh; clear_xcode_archives'
    run ! "$shell" -c 'source terminal/xcode_commands.sh; reset_simulators_state'
    [ -f "$HOME/Library/Developer/Xcode/Archives/marker" ]
    [ -f "$HOME/Library/Application Support/MobileSync/Backup/marker" ]
    [ -f "$HOME/Library/Developer/CoreSimulator/marker" ]
  done
}

@test "linked Claude parents are skipped even on force and legacy Git helpers survive a key change" {
  mkdir -p "$HOME/another app"
  ln -s "$HOME/another app" "$HOME/.claude"
  GPG_SIGNING_KEY=ABCD ruby -rerb -e 'print ERB.new(File.read("gitconfig.erb")).result.strip, "\n"' > "$HOME/.gitconfig"
  printf '[credential "https://example.com"]\n  helper = fixture\n' >> "$HOME/.gitconfig"
  REPLACE_ALL=true install_task install
  [ -z "$(ls -A "$HOME/another app")" ]
  [ "$(git config --file "$HOME/.gitconfig" --get-all credential.https://example.com.helper)" = fixture ]
  [ "$(git config --file "$HOME/.gitconfig" --get-all user.signingkey)" = ABC123 ]
}

@test "fresh bootstrap installs the managed zshrc before Oh My Zsh runs and preserves it" {
  mkdir -p "$HOME/src/personal" "$HOME/stubs" "$HOME/.oh-my-zsh-stub"
  ln -s "$PWD" "$HOME/src/personal/dotfiles"
  export PATH="$HOME/stubs:/usr/bin:/bin" SHELL=/bin/zsh ZSH_CUSTOM="$HOME/.oh-my-zsh-stub"
  mkdir -p "$ZSH_CUSTOM/themes/powerlevel10k"
  for app in xcode-select brew; do
    printf '#!/bin/sh\nexit 0\n' > "$HOME/stubs/$app"
  done
  cat > "$HOME/stubs/curl" <<'MOCK'
#!/bin/sh
echo 'test -L "$HOME/.zshrc" && test "$KEEP_ZSHRC" = yes && touch "$HOME/checked"'
MOCK
  cat > "$HOME/stubs/rake" <<'MOCK'
#!/bin/sh
exec ruby -rrake -e 'load "./Rakefile"; Rake::Task[:install].invoke'
MOCK
  chmod +x "$HOME"/stubs/*
  /bin/bash bin/bootstrap </dev/null
  [ -f "$HOME/checked" ]
}

@test "the signing helper selects the same first and second keys in Bash and Zsh" {
  unset GPG_SIGNING_KEY
  mkdir -p "$HOME/bin"
  export PATH="$HOME/bin:/usr/bin:/bin"
  cat > "$HOME/bin/gpg" <<'MOCK'
#!/bin/sh
echo 'sec::::ABC123:'
if [ "$MULTIPLE" = true ]; then echo 'sec::::DEF456:'; fi
MOCK
  chmod +x "$HOME/bin/gpg"
  for shell in /bin/bash /bin/zsh; do
    "$shell" -c 'source terminal/git_commands.sh; setup_gpg_signing_key'
    grep -Fxq 'export GPG_SIGNING_KEY="ABC123"' "$HOME/.localrc"
    MULTIPLE=true "$shell" -c 'source terminal/git_commands.sh; setup_gpg_signing_key' <<< 2
    grep -Fxq 'export GPG_SIGNING_KEY="DEF456"' "$HOME/.localrc"
  done
}

@test "simulator cleanup targets only requested devices and Docker prune respects confirmation and failure" {
  mkdir -p "$HOME/bin"
  export PATH="$HOME/bin:/usr/bin:/bin"
  cat > "$HOME/bin/xcrun" <<'MOCK'
#!/bin/sh
case "$*" in
  'simctl list devices')
    echo 'appiumTest (unavailable)'
    echo 'appiumTest (00112233-4455-6677-8899-AABBCCDDEEFF) (Shutdown)'
    echo 'Everyday (FFEEDDCC-BBAA-9988-7766-554433221100) (Shutdown)' ;;
  *) echo "$*" >> "$HOME/calls" ;;
esac
MOCK
  cat > "$HOME/bin/docker" <<'MOCK'
#!/bin/sh
echo "$*" >> "$HOME/calls"
exit 1
MOCK
  chmod +x "$HOME"/bin/*
  for shell in /bin/bash /bin/zsh; do
    : > "$HOME/calls"
    "$shell" -c 'source terminal/xcode_commands.sh; delete_appium_simulators && close_simulators'
    [ "$(cat "$HOME/calls")" = $'simctl delete 00112233-4455-6677-8899-AABBCCDDEEFF\nsimctl shutdown all' ]
    : > "$HOME/calls"
    run ! "$shell" -c 'source terminal/docker_commands.sh; docker_prune_all' <<< n
    [ ! -s "$HOME/calls" ]
    run ! "$shell" -c 'source terminal/docker_commands.sh; docker_prune_all' <<< y
    [ "$(cat "$HOME/calls")" = 'container prune --force' ]
  done
}
