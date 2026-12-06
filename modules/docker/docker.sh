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

# Run a long-running command (logs -f, stats). The console's INT trap
# (ui_session_begin) keeps OpsForge alive while Ctrl+C stops the command.
docker_follow() {
  ui_info 'Press Ctrl+C to stop.'
  "$@" || true
}

# ---------------------------------------------------------------- engine

docker_engine_status() {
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
  ui_confirm "Install Docker Engine and the Compose plugin using Docker's script from $DOCKER_INSTALL_URL?" || return "$UI_BACK"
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
    stop) ui_confirm 'Stop the Docker service? All running containers will stop.' || return "$UI_BACK";;
    restart) ui_confirm 'Restart the Docker service? Running containers will restart.' || return "$UI_BACK";;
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
    'Stopped containers' 'Dangling images' 'All unused images' 'Build cache' 'Unused networks' 'Unused volumes (deletes data)' 'Everything except volumes')" || return
  local args=() prompt
  case "$what" in
    'Stopped containers') args=(container prune -f); prompt='Remove all stopped containers?';;
    'Dangling images') args=(image prune -f); prompt='Remove dangling (untagged) images?';;
    'All unused images') args=(image prune -a -f); prompt='Remove every image not used by a container? They will be pulled or rebuilt on next deploy.';;
    'Build cache') args=(builder prune -f); prompt='Remove the build cache?';;
    'Unused networks') args=(network prune -f); prompt='Remove networks not used by any container?';;
    'Unused volumes (deletes data)') args=(volume prune -a -f); prompt='Delete every volume not attached to a container? Data in them (databases, uploads) is lost for good.';;
    'Everything except volumes') args=(system prune -a -f); prompt='Remove stopped containers, unused networks, unused images and build cache?';;
    *) return "$UI_BACK";;
  esac
  ui_confirm "$prompt" || return "$UI_BACK"
  docker_cli system df
  opsforge_run "docker-prune:${args[0]}" docker_cli "${args[@]}" || { ui_error 'Prune failed.'; return 1; }
  opsforge_audit "docker-prune:${args[0]}" success
  ui_success 'Done.'
}

docker_engine_menu() {
  while true; do
    local c
    c="$(ui_menu 'Engine' 'Status' 'Install Docker' 'Start' 'Stop' 'Restart' 'Start on boot' 'Disk usage' 'Clean up (prune)')" || return 0
    case "$c" in
      Status) ui_action 'Docker status' docker_engine_status;;
      'Install Docker') ui_action "$c" docker_engine_install;;
      Start) ui_action 'Start Docker' docker_engine_service start;;
      Stop) ui_action 'Stop Docker' docker_engine_service stop;;
      Restart) ui_action 'Restart Docker' docker_engine_service restart;;
      'Start on boot') ui_action "$c" docker_engine_service enable;;
      'Disk usage') docker_disk_usage;;
      'Clean up (prune)') ui_action "$c" docker_prune;;
    esac
  done
}

# ------------------------------------------------------------ containers

docker_containers_list() {
  docker_require || return
  docker_cli ps -a --format 'table {{.Names}}\t{{.State}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}' 2>&1 | docker_pager
}

# Print the chosen container's name. Options look like "name  (state, image)".
# Returns UI_BACK when the user goes back, 3 when there is nothing to choose.
docker_select_container() {
  local lines=() labels=() line name state image choice
  docker_require >&2 || return
  mapfile -t lines < <(docker_cli ps -a --format '{{.Names}}|{{.State}}|{{.Image}}' 2>/dev/null)
  ((${#lines[@]})) || { ui_error 'No containers found.'; return 3; }
  for line in "${lines[@]}"; do
    IFS='|' read -r name state image <<<"$line"
    labels+=("$name  ($state, $image)")
  done
  choice="$(ui_choose 'Select container' "${labels[@]}")" || return
  name="${choice%%  (*}"
  docker_valid_container "$name" || { ui_error "Invalid container name: $name"; return 2; }
  printf '%s' "$name"
}

docker_container_state() { docker_cli container inspect --format '{{.State.Status}}' "$1" 2>/dev/null; }

docker_container_logs() {
  local c="$1" mode
  mode="$(ui_choose "Logs for $c" 'Last 200 lines' 'Last 1000 lines' 'Follow live')" || return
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
    ui_confirm "$c is running. Stop and remove it?" || return "$UI_BACK"
    args+=(-f)
  else
    ui_confirm "Remove container $c? Named volumes are kept." || return "$UI_BACK"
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
    stop) ui_confirm "Stop $c?" || return "$UI_BACK"
      opsforge_run "docker-stop:$c" docker_cli stop "$c" >/dev/null && opsforge_audit "docker-stop:$c" success && ui_success "Stopped $c.";;
    restart) ui_confirm "Restart $c?" || return "$UI_BACK"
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
  local c action rc=0
  ui_header 'Manage a container'
  c="$(docker_select_container)" || rc=$?
  if (( rc )); then (( rc == UI_BACK )) || ui_pause; return 0; fi
  while true; do
    action="$(UI_MENU_PROMPT="$c is $(docker_container_state "$c" || echo gone)" ui_menu "Container $c" \
      Logs Start Stop Restart 'Open shell' Inspect 'Resource usage' Remove)" || return 0
    case "$action" in
      Logs) ui_action "Logs: $c" docker_container_action "$c" logs;;
      Start) ui_action "Start $c" docker_container_action "$c" start;;
      Stop) ui_action "Stop $c" docker_container_action "$c" stop;;
      Restart) ui_action "Restart $c" docker_container_action "$c" restart;;
      'Open shell') ui_action "Shell: $c" docker_container_action "$c" shell;;
      Inspect) docker_container_action "$c" inspect;;
      'Resource usage') ui_action "Resource usage: $c" docker_container_action "$c" stats;;
      Remove) ui_action "Remove $c" docker_container_action "$c" remove
        docker_cli container inspect "$c" >/dev/null 2>&1 || return 0;;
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
    c="$(ui_menu 'Docker' 'Containers' 'Manage a container' 'Live resource usage' 'Images' 'Engine (install, start/stop, cleanup)')" || return 0
    if [[ "$c" != Engine* ]] && ! docker_installed; then ui_action "$c" docker_require; continue; fi
    case "$c" in
      Containers) docker_containers_list;;
      'Manage a container') ui_open "$c" docker_container_manage;;
      'Live resource usage') ui_action "$c" docker_follow docker_cli stats;;
      Images) docker_images_list;;
      'Engine (install, start/stop, cleanup)') ui_open 'Engine' docker_engine_menu;;
    esac
  done
}
