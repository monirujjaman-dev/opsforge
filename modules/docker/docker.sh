#!/usr/bin/env bash
# Docker engine and container management.
# Every docker call goes through docker_cli, which adds sudo when the current
# user cannot reach the Docker socket. Destructive actions ask first.

DOCKER_INSTALL_URL="${DOCKER_INSTALL_URL:-https://get.docker.com}"
_docker_use_sudo=''

docker_installed() { command -v docker >/dev/null 2>&1; }

docker_require() {
  docker_installed || { ui_error 'Docker is not installed. Use Docker > Engine > Install Docker.'; return 127; }
}

docker_is_root() { (( EUID == 0 )); }

# Decide once per session whether docker needs sudo (user not in the docker group).
docker_cli() {
  if [[ -z "$_docker_use_sudo" ]]; then
    if docker_is_root || docker info >/dev/null 2>&1; then _docker_use_sudo=0; else _docker_use_sudo=1; fi
  fi
  if [[ "$_docker_use_sudo" == 1 ]]; then sudo -- docker "$@"; else docker "$@"; fi
}

docker_daemon_running() { docker_cli info >/dev/null 2>&1; }

# Docker's own rule for container names, plus 12/64 hex ids.
docker_valid_container() { [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]; }

docker_pager() { if [[ -t 1 ]] && command -v gum >/dev/null 2>&1; then gum pager; else cat; fi; }

# Run a long-running command (logs -f, stats) so Ctrl+C stops it but not OpsForge.
docker_follow() {
  ui_info 'Press Ctrl+C to stop.'
  trap ':' INT
  ( trap - INT; "$@" ) || true
  trap - INT
}

# ---------------------------------------------------------------- engine

docker_engine_status() {
  ui_header 'Docker status'
  if ! docker_installed; then echo 'Docker: not installed'; return 0; fi
  printf 'Client: %s\n' "$(docker version --format '{{.Client.Version}}' 2>/dev/null || echo unknown)"
  if command -v systemctl >/dev/null 2>&1; then
    printf 'Service: %s (boot: %s)\n' "$(systemctl is-active docker 2>/dev/null || true)" "$(systemctl is-enabled docker 2>/dev/null || true)"
  fi
  if docker_daemon_running; then
    docker_cli info --format 'Server: {{.ServerVersion}}
Storage driver: {{.Driver}}
Root dir: {{.DockerRootDir}}
Containers: {{.Containers}} ({{.ContainersRunning}} running, {{.ContainersStopped}} stopped)
Images: {{.Images}}'
    printf 'Compose: %s\n' "$(docker_cli compose version --short 2>/dev/null || echo 'not installed')"
  else
    echo 'Daemon: not running'
  fi
}

docker_engine_install() {
  if docker_installed; then ui_info "Docker is already installed: $(docker --version)"; return 0; fi
  opsforge_require curl || return
  ui_confirm "Install Docker Engine and the Compose plugin using Docker's script from $DOCKER_INSTALL_URL?" || return 0
  local script; script="$(mktemp)"
  if ! curl -fsSL "$DOCKER_INSTALL_URL" -o "$script"; then ui_error 'Could not download the Docker install script.'; rm -f -- "$script"; return 1; fi
  if ! opsforge_run docker-install opsforge_sudo sh "$script"; then
    rm -f -- "$script"; ui_error 'Docker installation failed.'; opsforge_audit docker-install failure; return 1
  fi
  rm -f -- "$script"
  command -v systemctl >/dev/null 2>&1 && opsforge_sudo systemctl enable --now docker
  opsforge_audit docker-install success
  ui_success "Installed $(docker --version)"
  local user="${SUDO_USER:-${USER:-}}"
  if [[ -n "$user" && "$user" != root ]] && ! id -nG "$user" 2>/dev/null | grep -qw docker; then
    if ui_confirm "Add $user to the docker group so docker works without sudo? (This gives $user root-level access; log out and back in after.)"; then
      opsforge_sudo usermod -aG docker "$user" && opsforge_audit "docker-group-add:$user" success && ui_success "Added $user to the docker group."
    fi
  fi
}

docker_engine_service() {
  local action="$1"
  docker_require || return
  opsforge_require systemctl || return
  case "$action" in
    stop) ui_confirm 'Stop the Docker service? All running containers will stop.' || return 0;;
    restart) ui_confirm 'Restart the Docker service? Running containers will restart.' || return 0;;
    start|enable|disable) ;;
    *) ui_error "Unknown action: $action"; return 2;;
  esac
  if [[ "$action" == stop ]]; then
    # Stop the socket too, or the next docker call starts the daemon again.
    opsforge_run docker-stop opsforge_sudo systemctl stop docker.socket docker.service || return
  else
    opsforge_run "docker-$action" opsforge_sudo systemctl "$action" docker || return
  fi
  _docker_use_sudo=''
  opsforge_audit "docker-service:$action" success
  ui_success "Docker service: $action done."
}

docker_disk_usage() {
  docker_require || return
  docker_cli system df -v 2>&1 | docker_pager
}

docker_prune() {
  docker_require || return
  local what
  what="$(ui_choose 'Clean up unused Docker data' \
    'Stopped containers' 'Dangling images' 'All unused images' 'Build cache' 'Unused networks' 'Unused volumes (deletes data)' 'Everything except volumes' 'Back')" || return 0
  local args=() prompt
  case "$what" in
    'Stopped containers') args=(container prune -f); prompt='Remove all stopped containers?';;
    'Dangling images') args=(image prune -f); prompt='Remove dangling (untagged) images?';;
    'All unused images') args=(image prune -a -f); prompt='Remove every image not used by a container? They will be pulled or rebuilt on next deploy.';;
    'Build cache') args=(builder prune -f); prompt='Remove the build cache?';;
    'Unused networks') args=(network prune -f); prompt='Remove networks not used by any container?';;
    'Unused volumes (deletes data)') args=(volume prune -a -f); prompt='Delete every volume not attached to a container? Data in them (databases, uploads) is lost for good.';;
    'Everything except volumes') args=(system prune -a -f); prompt='Remove stopped containers, unused networks, unused images and build cache?';;
    *) return 0;;
  esac
  ui_confirm "$prompt" || return 0
  docker_cli system df
  opsforge_run "docker-prune:${args[0]}" docker_cli "${args[@]}" || { ui_error 'Prune failed.'; return 1; }
  opsforge_audit "docker-prune:${args[0]}" success
  ui_success 'Done.'
}

docker_engine_menu() {
  while true; do
    local c
    c="$(ui_choose 'Docker engine' 'Status' 'Install Docker' 'Start' 'Stop' 'Restart' 'Start on boot' 'Disk usage' 'Clean up (prune)' 'Back')" || return 0
    case "$c" in
      Status) docker_engine_status; ui_pause;;
      'Install Docker') docker_engine_install; ui_pause;;
      Start) docker_engine_service start; ui_pause;;
      Stop) docker_engine_service stop; ui_pause;;
      Restart) docker_engine_service restart; ui_pause;;
      'Start on boot') docker_engine_service enable; ui_pause;;
      'Disk usage') docker_disk_usage;;
      'Clean up (prune)') docker_prune; ui_pause;;
      *) return 0;;
    esac
  done
}

# ------------------------------------------------------------ containers

docker_containers_list() {
  docker_require || return
  docker_cli ps -a --format 'table {{.Names}}\t{{.State}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}' 2>&1 | docker_pager
}

# Print the chosen container's name. Options look like "name  (state, image)".
# Returns 1 when the user cancels, 3 when there is nothing to choose.
docker_select_container() {
  local lines=() labels=() line name state image choice
  docker_require >&2 || return
  mapfile -t lines < <(docker_cli ps -a --format '{{.Names}}|{{.State}}|{{.Image}}' 2>/dev/null)
  ((${#lines[@]})) || { ui_error 'No containers found.' >&2; return 3; }
  for line in "${lines[@]}"; do
    IFS='|' read -r name state image <<<"$line"
    labels+=("$name  ($state, $image)")
  done
  choice="$(ui_choose 'Select container' "${labels[@]}")" || return 1
  name="${choice%%  (*}"
  docker_valid_container "$name" || { ui_error "Invalid container name: $name" >&2; return 2; }
  printf '%s' "$name"
}

docker_container_state() { docker_cli container inspect --format '{{.State.Status}}' "$1" 2>/dev/null; }

docker_container_logs() {
  local c="$1" mode
  mode="$(ui_choose "Logs for $c" 'Last 200 lines' 'Last 1000 lines' 'Follow live' 'Back')" || return 0
  case "$mode" in
    'Last 200 lines') docker_cli logs --timestamps --tail 200 "$c" 2>&1 | docker_pager;;
    'Last 1000 lines') docker_cli logs --timestamps --tail 1000 "$c" 2>&1 | docker_pager;;
    'Follow live') docker_follow docker_cli logs --timestamps --tail 50 -f "$c";;
  esac
}

docker_container_shell() {
  local c="$1"
  [[ "$(docker_container_state "$c")" == running ]] || { ui_error "$c is not running."; return 1; }
  ui_info "Opening a shell in $c. Type exit to return."
  docker_cli exec -it "$c" sh -c 'if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi' || true
}

docker_container_remove() {
  local c="$1" args=(rm)
  if [[ "$(docker_container_state "$c")" == running ]]; then
    ui_confirm "$c is running. Stop and remove it?" || return 0
    args+=(-f)
  else
    ui_confirm "Remove container $c? Named volumes are kept." || return 0
  fi
  opsforge_run "docker-rm:$c" docker_cli "${args[@]}" "$c" >/dev/null || { ui_error "Could not remove $c."; return 1; }
  opsforge_audit "docker-rm:$c" success
  ui_success "Removed $c."
}

docker_container_action() {
  local c="$1" action="$2"
  docker_valid_container "$c" || { ui_error "Invalid container name: $c"; return 2; }
  case "$action" in
    start) opsforge_run "docker-start:$c" docker_cli start "$c" >/dev/null && ui_success "Started $c.";;
    stop) ui_confirm "Stop $c?" || return 0
      opsforge_run "docker-stop:$c" docker_cli stop "$c" >/dev/null && opsforge_audit "docker-stop:$c" success && ui_success "Stopped $c.";;
    restart) ui_confirm "Restart $c?" || return 0
      opsforge_run "docker-restart:$c" docker_cli restart "$c" >/dev/null && opsforge_audit "docker-restart:$c" success && ui_success "Restarted $c.";;
    logs) docker_container_logs "$c";;
    inspect) docker_cli container inspect "$c" 2>&1 | docker_pager;;
    stats) docker_cli stats --no-stream "$c";;
    shell) docker_container_shell "$c";;
    remove) docker_container_remove "$c";;
    *) ui_error "Unknown action: $action"; return 2;;
  esac
}

docker_container_manage() {
  local c action
  local rc=0
  c="$(docker_select_container)" || rc=$?
  if (( rc )); then (( rc == 1 )) || ui_pause; return 0; fi
  while true; do
    action="$(ui_choose "Container $c ($(docker_container_state "$c" || echo gone))" \
      Logs Start Stop Restart 'Open shell' Inspect 'Resource usage' Remove Back)" || return 0
    case "$action" in
      Logs) docker_container_action "$c" logs;;
      Start) docker_container_action "$c" start; ui_pause;;
      Stop) docker_container_action "$c" stop; ui_pause;;
      Restart) docker_container_action "$c" restart; ui_pause;;
      'Open shell') docker_container_action "$c" shell;;
      Inspect) docker_container_action "$c" inspect;;
      'Resource usage') docker_container_action "$c" stats; ui_pause;;
      Remove) docker_container_action "$c" remove; ui_pause; return 0;;
      *) return 0;;
    esac
  done
}

docker_images_list() {
  docker_require || return
  docker_cli image ls --format 'table {{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.CreatedSince}}\t{{.Size}}' 2>&1 | docker_pager
}

docker_menu() {
  while true; do
    local c
    c="$(ui_choose 'Docker' 'Containers' 'Manage a container' 'Live resource usage' 'Images' 'Engine (install, start/stop, cleanup)' 'Back')" || return 0
    if [[ "$c" != Engine* && "$c" != Back ]] && ! docker_require; then ui_pause; continue; fi
    case "$c" in
      Containers) docker_containers_list;;
      'Manage a container') docker_container_manage;;
      'Live resource usage') docker_follow docker_cli stats;;
      Images) docker_images_list;;
      'Engine (install, start/stop, cleanup)') docker_engine_menu;;
      *) return 0;;
    esac
  done
}
