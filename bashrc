# =============================================================================
# Homebrew
# =============================================================================
export PATH="/opt/homebrew/bin:$PATH"

if command -v brew >/dev/null 2>&1; then
  export BREW_PREFIXED=$(brew --prefix)
fi

# =============================================================================
# Terminal Configuration
# =============================================================================
source ~/.terminal/aliases.sh
source ~/.terminal/aliases_script.sh
source ~/.terminal/docker_commands.sh
source ~/.terminal/exports.sh
source ~/.terminal/git_commands.sh
source ~/.terminal/log_commands.sh
source ~/.terminal/paths.sh
source ~/.terminal/bash/prompt.sh
source ~/.terminal/rails_commands.sh
source ~/.terminal/server_commands.sh
source ~/.terminal/xcode_commands.sh
source ~/.terminal/bash/bash_commands.sh
source ~/.terminal/bash/completions.sh

# =============================================================================
# Local Configuration
# =============================================================================
if [ -f ~/.localrc ]; then
  source ~/.localrc
fi

# =============================================================================
# Mise (Runtime Version Manager)
# =============================================================================
if command -v mise &> /dev/null; then
  eval "$(mise activate bash)"
fi

# =============================================================================
# Google Cloud SDK / Kubernetes
# =============================================================================
export USE_GKE_GCLOUD_AUTH_PLUGIN=True

if [ -f "$BREW_PREFIXED/opt/google-cloud-sdk/path.bash.inc" ]; then
  source "$BREW_PREFIXED/opt/google-cloud-sdk/path.bash.inc"
fi

if [ -f "$BREW_PREFIXED/opt/google-cloud-sdk/completion.bash.inc" ]; then
  source "$BREW_PREFIXED/opt/google-cloud-sdk/completion.bash.inc"
fi
