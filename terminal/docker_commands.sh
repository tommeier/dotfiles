# =============================================================================
# Docker Commands
# =============================================================================

# Common shortcuts
alias d='docker'
alias dps='docker ps'
alias dpsa='docker ps -a'
alias dimg='docker images'
alias dlog='docker logs -f'
alias dex='docker exec -it'
alias dstop='docker stop $(docker ps -q)'

# Docker Compose
alias dc='docker compose'
alias dcu='docker compose up'
alias dcud='docker compose up -d'
alias dcd='docker compose down'
alias dcb='docker compose build'
alias dcr='docker compose run --rm'
alias dcl='docker compose logs -f'
alias dcps='docker compose ps'

# Interactive container shell
dsh() {
  docker exec -it "$1" /bin/sh
}

dbash() {
  docker exec -it "$1" /bin/bash
}

# =============================================================================
# Destructive Commands (with confirmation)
# =============================================================================

docker_prune_all() {
  local resp
  printf '%s\n' 'Prune stopped containers, unused images and networks, unused anonymous volumes and build cache? [y/N]'
  IFS= read -r resp || return 1
  [[ "$resp" =~ ^[Yy]$ ]] || { echo "Aborted."; return 1; }

  docker container prune --force &&
    docker image prune --all --force &&
    docker volume prune --force &&
    docker builder prune --all --force &&
    docker system prune --all --force &&
    echo "✅ Docker cleanup complete."
}
