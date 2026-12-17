# Shared by Bash and Zsh, including manual reloads.
[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"
[[ ":$PATH:" == *":$HOME/.bin:"* ]] || export PATH="$HOME/.bin:$PATH"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
for android_dir in "$ANDROID_HOME/emulator" "$ANDROID_HOME/platform-tools" "$ANDROID_HOME/cmdline-tools/latest/bin"; do
  [[ ":$PATH:" == *":$android_dir:"* ]] || export PATH="$PATH:$android_dir"
done
unset android_dir

alias find_dead_path_items='echo "$PATH" | tr ":" "\n" | xargs ls -ld'
