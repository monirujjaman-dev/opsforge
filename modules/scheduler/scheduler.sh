#!/usr/bin/env bash
scheduler_menu() {
  while true; do local c; c="$(ui_choose 'Scheduler' 'List OpsForge timers' 'Install daily backup timer (template)' 'Back')" || return
    case "$c" in
      'List OpsForge timers') systemctl list-timers --all 'opsforge-*' --no-pager 2>/dev/null || true; ui_pause;;
      'Install daily backup timer (template)') ui_info 'Scheduled backups require non-interactive credentials and a configured database/storage profile. Configure a root-owned environment file before enabling the service. See docs/backup-and-restore.md.'; ui_pause;;
      Back) return;;
    esac
  done
}
