#!/usr/bin/env bash
source "$OPSFORGE_ROOT/modules/server/server.sh"
source "$OPSFORGE_ROOT/modules/applications/applications.sh"
source "$OPSFORGE_ROOT/modules/proxy/caddy.sh"
source "$OPSFORGE_ROOT/modules/docker/docker.sh"
source "$OPSFORGE_ROOT/modules/git/git.sh"
source "$OPSFORGE_ROOT/modules/cicd/cicd.sh"
source "$OPSFORGE_ROOT/modules/database/database.sh"
source "$OPSFORGE_ROOT/modules/backup/backup.sh"
source "$OPSFORGE_ROOT/modules/storage/storage.sh"
source "$OPSFORGE_ROOT/modules/logs/logs.sh"
source "$OPSFORGE_ROOT/modules/monitoring/monitoring.sh"
source "$OPSFORGE_ROOT/modules/scheduler/scheduler.sh"
source "$OPSFORGE_ROOT/modules/system/system.sh"
source "$OPSFORGE_ROOT/modules/self/self.sh"
source "$OPSFORGE_ROOT/modules/runtimes/runtimes.sh"
source "$OPSFORGE_ROOT/modules/security/security.sh"

# Compact host status shown above the main menu. Every probe is optional and
# time-limited so a slow Docker daemon cannot stall the console.
main_status_panel() {
  local os uptime_s load mem disk docker_s
  # shellcheck source=/dev/null
  os="$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-Linux}")"
  uptime_s="$(uptime -p 2>/dev/null | sed 's/^up //' || true)"
  load="$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null || true)"
  mem="$(free -h 2>/dev/null | awk '/^Mem:/{print $3 "/" $2}' || true)"
  disk="$(df -h / 2>/dev/null | awk 'NR==2{print $3 "/" $2 " (" $5 ")"}' || true)"
  if command -v docker >/dev/null 2>&1 && docker_s="$(timeout 2 docker ps -q 2>/dev/null | wc -l)"; then
    docker_s="$docker_s running"
  else
    docker_s='n/a'
  fi
  local sep; sep="$(ui_dim ' · ')"
  printf '  %s %s%s%s %s%s%s %s\n' "$(ui_dim 'Host')" "$(hostname 2>/dev/null || echo unknown)" "$sep" "$(ui_dim 'OS')" "$os" "$sep" "$(ui_dim 'Up')" "${uptime_s:-unknown}"
  printf '  %s %s%s%s %s%s%s %s%s%s %s\n' "$(ui_dim 'Load')" "${load:-unknown}" "$sep" "$(ui_dim 'Mem')" "${mem:-unknown}" "$sep" "$(ui_dim 'Disk')" "${disk:-unknown}" "$sep" "$(ui_dim 'Docker')" "$docker_s"
}

main_menu() {
  ui_require_gum || return 1
  ui_session_begin
  local choice intro
  while true; do
    intro="$(main_status_panel)"
    choice="$(UI_MENU_INTRO="$intro" UI_MENU_PROMPT='What would you like to manage?' ui_menu 'Home' \
      'Applications' 'Docker' 'Databases' 'Backup & restore' 'Storage providers' 'CI/CD deployments' \
      'Git repositories' 'Runtimes' 'Scheduler' 'Logs' 'Monitoring' 'Server management' 'System tools' 'Security' 'System check' 'OpsForge (help, update, uninstall)')" || break
    case "$choice" in
      Applications) ui_open 'Applications' applications_menu;;
      Docker) ui_open 'Docker' docker_menu;;
      Databases) ui_open 'Databases' database_menu;;
      'Backup & restore') ui_open 'Backup & restore' backup_menu;;
      'Storage providers') ui_open 'Storage providers' storage_menu;;
      'CI/CD deployments') ui_open 'CI/CD deployments' cicd_menu;;
      'Git repositories') ui_open 'Git repositories' git_menu;;
      Runtimes) ui_open 'Runtimes' runtimes_menu;;
      Scheduler) ui_open 'Scheduler' scheduler_menu;;
      Logs) ui_open 'Logs' logs_menu;;
      Monitoring) ui_open 'Monitoring' monitoring_menu;;
      'Server management') ui_open 'Server management' server_menu;;
      'System tools') ui_open 'System tools' system_menu;;
      Security) ui_open 'Security' security_menu;;
      'System check') ui_action 'System check' opsforge_doctor;;
      'OpsForge (help, update, uninstall)') ui_open 'OpsForge' self_menu;;
    esac || true
  done
  ui_session_end
  return 0
}

