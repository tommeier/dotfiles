##########################
# GPG Signing Setup      #
##########################

# Auto-detect GPG signing key if not set
# Call this during shell init or manually to fix GPG signing issues
setup_gpg_signing_key() {
  # Skip if gpg is not installed
  command -v gpg >/dev/null 2>&1 || {
    echo "⚠️  gpg is not installed. Install GnuPG to configure signing."
    return 1
  }

  # Skip if already set and valid
  if [[ -n "$GPG_SIGNING_KEY" ]]; then
    if gpg --list-secret-keys "$GPG_SIGNING_KEY" &>/dev/null; then
      return 0
    fi
  fi

  # Find available secret keys
  local key uid choice i=0
  local keys=()
  while IFS= read -r key; do
    keys+=("$key")
  done < <(gpg --list-secret-keys --with-colons 2>/dev/null | awk -F: '$1 == "sec" {print $5}')
  if [[ ${#keys[@]} -eq 0 ]]; then
    echo "⚠️  No GPG keys found. Run 'gpg --gen-key' to create one."
    return 1
  fi
  # Positional arguments use the same indexing in Bash and Zsh.
  set -- "${keys[@]}"
  if [[ $# -gt 1 ]]; then
    echo "Multiple GPG keys found. Select one:"
    for key in "$@"; do
      uid=$(gpg --list-secret-keys "$key" 2>/dev/null | grep -E "^uid" | head -1 | sed 's/^uid[[:space:]]*\[.*\][[:space:]]*//')
      i=$((i+1))
      echo "  $i) $key - $uid"
    done
    printf "Choice [1]: "
    IFS= read -r choice || return 1
    choice=${choice:-1}
    if [[ ! $choice =~ ^[1-9][0-9]{0,3}$ ]] || (( choice > $# )); then
      echo "Invalid choice"
      return 1
    fi
    shift "$((choice-1))"
  fi
  export GPG_SIGNING_KEY="$1"
  _save_gpg_key_to_localrc "$1"
}

_save_gpg_key_to_localrc() {
  local key="$1"
  # Use .localrc for machine-specific settings (not tracked in git)
  local localrc="$HOME/.localrc"

  [[ -n $key && ! -L $localrc ]] || return 1
  # Create file if it doesn't exist with secure permissions
  if [[ ! -f "$localrc" ]]; then
    touch "$localrc"
    chmod 600 "$localrc"
  fi

  # Remove any existing GPG_SIGNING_KEY line and add new one
  if grep -q "^export GPG_SIGNING_KEY=" "$localrc" 2>/dev/null; then
    sed -i '' "s/^export GPG_SIGNING_KEY=.*/export GPG_SIGNING_KEY=\"$key\"/" "$localrc"
    echo "✅ Updated GPG_SIGNING_KEY in ~/.localrc"
  else
    echo "export GPG_SIGNING_KEY=\"$key\"" >> "$localrc"
    echo "✅ Added GPG_SIGNING_KEY to ~/.localrc"
  fi

  echo "ℹ️  Run 'rake gitconfig' in your dotfiles to regenerate gitconfig"
}

# Check if GPG signing is properly configured (for shell startup)
check_gpg_signing() {
  # Skip silently if gpg is not installed
  command -v gpg >/dev/null 2>&1 || return 0

  local signing_key
  signing_key=$(git config --global user.signingkey 2>/dev/null)

  if [[ -z "$signing_key" ]]; then
    echo "⚠️  Git GPG signing key not configured. Run 'setup_gpg_signing_key' to fix."
    return 1
  fi

  if ! gpg --list-secret-keys "$signing_key" &>/dev/null; then
    echo "⚠️  Git signing key '$signing_key' not found in GPG. Run 'setup_gpg_signing_key' to fix."
    return 1
  fi

  return 0
}

##########################
# Git Helpers
alias sup="startup"
alias remote_sup="startup 'remove_remote_branches'"

git_default_branch() {
  local ref
  ref=$(git symbolic-ref --quiet refs/remotes/origin/HEAD) || return 1
  [[ "$ref" == refs/remotes/origin/* ]] || return 1
  printf '%s\n' "${ref#refs/remotes/origin/}"
}

# Accept both literal names and the three prefixes from git branch.
delete_local_branch() {
  local raw="$1" name default_branch
  case "$raw" in
    '+ '*|'* '*) echo "- [skipped occupied] ${raw#??}"; return 0 ;;
    '  '*) name=${raw#??} ;;
    *) name=$raw ;;
  esac
  default_branch=$(git_default_branch) || return 1
  case "$name" in
    ""|"$default_branch"|master|main|production|dev|development|staging)
      echo "- [skipped protected] $name"
      return 0 ;;
  esac
  git branch -D -q -- "$name" || return 1
  echo "x [deleted] $name"
}

reset_submodules() {
  git submodule foreach --recursive git clean -fdqx
  git submodule foreach --recursive git reset --hard
}

case_sensitive_git_rename() {
  original="$1"
  temp="$original.2"
  new="$2"
  git mv -f "$original" "$temp"
  git mv -f "$temp" "$new"
}

# Keep normal output on the caller's stdout. Only the requested directory
# travels back through descriptor 3 so the calling shell can switch directories.
startup() {
  local destination
  destination=$(SUP_DRY_RUN="${SUP_DRY_RUN:-}" SUP_PATCH_ID_WINDOW="${SUP_PATCH_ID_WINDOW:-500}" DEBUG="${DEBUG:-}" \
    ruby "$HOME/.terminal/sup.rb" "$@" 3>&1 1>&4) || return
  [[ -z "$destination" ]] || builtin cd -- "$destination"
} 4>&1

git_commits_by_user() {
git log --pretty=format:%an | awk '{ ++c[$0]; } END { for(cc in c) printf "%5d %s\n",c[cc],cc; }'| sort -r
}

##########################
# Analysis               #
##########################
analyse_remote_branches() {
  local default_branch ref result
  default_branch=$(git_default_branch) || return 1
  while IFS= read -r ref; do
    [[ "$ref" == refs/remotes/origin/HEAD ]] && continue
    printf '\n%s\n' "${ref#refs/remotes/}"
    result=$(git log "refs/remotes/origin/$default_branch..$ref" \
      --format='  %h | %ar | %an | %s' --date-order -n 8) || return 1
    printf '%s\n' "${result:-  Merged into origin/$default_branch}"
  done < <(git for-each-ref --format='%(refname)' refs/remotes/origin)
}

clear_gitignored_files() {
  # Let Git interpret ignore rules and preserve literal filenames.
  local ignored_file
  while IFS= read -r -d '' ignored_file; do
    git --literal-pathspecs rm --cached -- "$ignored_file" || return 1
  done < <(git ls-files --cached --ignored --exclude-per-directory=.gitignore -z)
}

##########################
# Destructive            #
##########################

delete_file_from_all_git_history() {
  [[ -n "${1:-}" ]] || return 1
  GIT_REMOVE_PATH="$1" git filter-branch --force --index-filter \
    'git --literal-pathspecs rm --cached --ignore-unmatch -- "$GIT_REMOVE_PATH"' \
    --prune-empty --tag-name-filter cat -- --all
}

delete_all_local_tags() {
  local tag
  while IFS= read -r tag; do
    git tag -d -- "$tag" || return 1
  done < <(git for-each-ref --format='%(refname:strip=2)' refs/tags)
}

delete_all_local_branches() {
  local choice branch
  git_default_branch >/dev/null || return 1
  printf '%s\n' 'Delete all unoccupied, unprotected local branches, including unmerged work?' \
    'Type 1 and press Enter to delete. Anything else cancels.'
  IFS= read -r -t 30 choice || return 1
  if [[ "$choice" != 1 ]]; then
    echo "== Delete skipped."
    return 0
  fi
  while IFS= read -r branch; do
    delete_local_branch "$branch" || return 1
  done < <(git for-each-ref --format='%(if)%(worktreepath)%(then)+ %(end)%(refname:strip=2)' refs/heads)
}
