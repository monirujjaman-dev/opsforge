#!/usr/bin/env bash
source "$OPSFORGE_ROOT/modules/server/server.sh"
source "$OPSFORGE_ROOT/modules/applications/applications.sh"
source "$OPSFORGE_ROOT/modules/git/git.sh"
source "$OPSFORGE_ROOT/modules/cicd/cicd.sh"
source "$OPSFORGE_ROOT/modules/database/database.sh"
source "$OPSFORGE_ROOT/modules/backup/backup.sh"
source "$OPSFORGE_ROOT/modules/storage/storage.sh"
source "$OPSFORGE_ROOT/modules/logs/logs.sh"
source "$OPSFORGE_ROOT/modules/monitoring/monitoring.sh"
source "$OPSFORGE_ROOT/modules/scheduler/scheduler.sh"
source "$OPSFORGE_ROOT/modules/self/self.sh"
main_menu() {
  ui_require_gum || return 1
  while true; do
    ui_header "Linux Infrastructure Management"
    # shellcheck source=/dev/null
    printf 'Host: %s | OS: %s | Uptime: %s\n\n' "$(hostname)" "$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Linux}")" "$(uptime -p 2>/dev/null || echo unknown)"
    local choice
    choice="$(ui_choose 'Select a module' 'Applications' 'Databases' 'Git repositories' 'CI/CD deployments' 'Backup & restore' 'Storage providers' 'Logs' 'Monitoring' 'Server management' 'Scheduler' 'System check' 'OpsForge (help, update, uninstall)' 'Exit')" || return 0
    case "$choice" in
      Applications) applications_menu;; Databases) database_menu;; 'Git repositories') git_menu;;
      'CI/CD deployments') cicd_menu;; 'Backup & restore') backup_menu;; 'Storage providers') storage_menu;;
      Logs) logs_menu;; Monitoring) monitoring_menu;; 'Server management') server_menu;;
      Scheduler) scheduler_menu;; 'System check') opsforge_doctor; ui_pause;;
      'OpsForge (help, update, uninstall)') self_menu;; Exit) return 0;;
    esac
  done
}
