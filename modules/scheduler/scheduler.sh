#!/usr/bin/env bash
scheduler_unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

scheduler_profile_env_file() { printf '%s/secrets/backup-%s.env' "$OPFORGE_CONFIG_DIR" "$1"; }

scheduler_install_backup_timer() {
  local profile pf schedule env_file service_file timer_file command_path escaped_config escaped_data escaped_log
  profile="$(backup_profile_pick)" || return
  pf="$OPFORGE_CONFIG_DIR/backups/$profile.yml"
  schedule="$(yq -r '.schedule.on_calendar // ""' < "$pf")"
  [[ -n "$schedule" ]] || { ui_error 'Backup profile has no systemd OnCalendar schedule.'; return 2; }
  if ! { command -v systemd-analyze >/dev/null 2>&1 && systemd-analyze calendar "$schedule" >/dev/null 2>&1; }; then ui_error 'The profile schedule is not a valid systemd OnCalendar expression.'; return 2; fi
  command -v systemctl >/dev/null 2>&1 || { ui_error 'systemctl is required.'; return 127; }
  systemctl --user show-environment >/dev/null 2>&1 || { ui_error 'The systemd user manager is unavailable. Enable a user session manager before installing timers.'; return 1; }
  command_path="$(command -v opsforge 2>/dev/null || true)"
  [[ -n "$command_path" ]] || command_path="$OPSFORGE_ROOT/opsforge.sh"
  env_file="$(scheduler_profile_env_file "$profile")"
  mkdir -p "$(dirname "$env_file")" "$scheduler_unit_dir"
  if [[ ! -f "$env_file" ]]; then
    cat > "$env_file" <<'ENV'
# Add the environment variables referenced by the database and storage profiles.
# Example:
# PRODUCTION_DB_PASSWORD=replace-me
# AWS_ACCESS_KEY_ID=replace-me
# AWS_SECRET_ACCESS_KEY=replace-me
# RESTIC_PASSWORD=replace-me
ENV
    chmod 600 "$env_file"
    ui_info "Created protected credential file: $env_file"
    ui_info 'Edit this file and replace the example values before the first scheduled run.'
  fi
  chmod 600 "$env_file"
  escaped_config="${OPFORGE_CONFIG_DIR//\\/\\\\}"; escaped_config="${escaped_config// /\\x20}"
  escaped_data="${OPFORGE_DATA_DIR//\\/\\\\}"; escaped_data="${escaped_data// /\\x20}"
  escaped_log="${OPFORGE_LOG_DIR//\\/\\\\}"; escaped_log="${escaped_log// /\\x20}"
  service_file="$scheduler_unit_dir/opsforge-backup-$profile.service"
  timer_file="$scheduler_unit_dir/opsforge-backup-$profile.timer"
  cat > "$service_file" <<UNIT
[Unit]
Description=OpsForge database backup ($profile)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
Environment=HOME="$HOME"
Environment=OPFORGE_CONFIG_DIR="$escaped_config"
Environment=OPFORGE_DATA_DIR="$escaped_data"
Environment=OPFORGE_LOG_DIR="$escaped_log"
EnvironmentFile="$env_file"
ExecStart="$command_path" backup run $profile
UNIT
  cat > "$timer_file" <<UNIT
[Unit]
Description=OpsForge scheduled database backup ($profile)

[Timer]
OnCalendar=$schedule
Persistent=true
RandomizedDelaySec=5m
Unit=opsforge-backup-$profile.service

[Install]
WantedBy=timers.target
UNIT
  chmod 600 "$service_file" "$timer_file"
  systemctl --user daemon-reload || return 1
  systemctl --user enable --now "opsforge-backup-$profile.timer" || return 1
  opsforge_yaml_update '.schedule.enabled = true' "$pf"
  opsforge_audit "backup-timer-install:$profile" success
  ui_success "Enabled opsforge-backup-$profile.timer"
  ui_info 'For execution after logout/reboot without an active login session, enable systemd lingering for your user.'
}

scheduler_disable_backup_timer() {
  local profile
  profile="$(backup_profile_pick)" || return
  systemctl --user disable --now "opsforge-backup-$profile.timer" || return 1
  opsforge_yaml_update '.schedule.enabled = false' "$OPFORGE_CONFIG_DIR/backups/$profile.yml"
  opsforge_audit "backup-timer-disable:$profile" success
  ui_success "Disabled timer for $profile"
}

scheduler_list_timers() {
  systemctl --user list-timers --all 'opsforge-*' --no-pager 2>/dev/null || ui_info 'No user timers found or systemd user manager is unavailable.'
}
scheduler_menu() {
  while true; do
    local c
    c="$(ui_menu 'Scheduler' 'List OpsForge timers' 'Create backup profile' 'Install/enable backup timer' 'Disable backup timer')" || return 0
    case "$c" in
      'List OpsForge timers') ui_action "$c" scheduler_list_timers;;
      'Create backup profile') ui_action "$c" backup_profile_create;;
      'Install/enable backup timer') ui_action "$c" scheduler_install_backup_timer;;
      'Disable backup timer') ui_action "$c" scheduler_disable_backup_timer;;
    esac
  done
}
