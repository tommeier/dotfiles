# Login shells also run scheduled commands. Zsh loads .zshrc itself for interactive use.
typeset -gU PATH path
path=("$HOME/.local/bin" "$HOME/.bin" /opt/homebrew/bin /opt/homebrew/sbin /usr/local/bin "${path[@]}")
if [[ ! -o interactive ]]; then
  path=("$HOME/.local/share/mise/shims" "${path[@]}")
fi
