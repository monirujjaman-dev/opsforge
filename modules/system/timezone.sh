#!/usr/bin/env bash
# Timezone and time synchronisation (systemd-timedated; chrony when installed).

timezone_menu() {
  system_has_systemd || { ui_action 'Timezone & time sync' system_require_systemd; return 0; }
  while true; do
    local c; c="$(UI_MENU_INTRO="$(timezone_summary)" ui_menu 'Timezone & time sync' 'Show time settings' 'Change timezone' 'Turn NTP sync on' 'Turn NTP sync off' 'Sync now')" || return 0
    case "$c" in
      'Show time settings') ui_action "$c" timezone_show;;
      'Change timezone') ui_action "$c" timezone_set;;
      'Turn NTP sync on') ui_action "$c" timezone_ntp true;;
      'Turn NTP sync off') ui_action "$c" timezone_ntp false;;
      'Sync now') ui_action "$c" timezone_sync_now;;
    esac
  done
}

timezone_current() {
  local tz
  tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
  [[ -n "$tz" ]] || tz="$(cat /etc/timezone 2>/dev/null || true)"
  printf '%s' "${tz:-unknown}"
}

timezone_yesno() { case "$1" in yes) printf 'yes';; no) printf 'no';; *) printf 'unknown';; esac; }

timezone_summary() {
  printf '  %s %s  %s %s  %s %s  %s %s' \
    "$(ui_dim 'Timezone')" "$(timezone_current)" \
    "$(ui_dim '· Local')" "$(date '+%Y-%m-%d %H:%M %Z')" \
    "$(ui_dim '· NTP')" "$(timezone_yesno "$(timedatectl show -p NTP --value 2>/dev/null)")" \
    "$(ui_dim '· Synced')" "$(timezone_yesno "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)")"
}

timezone_show() {
  timedatectl status 2>/dev/null || date
  if command -v chronyc >/dev/null 2>&1; then printf '\nchrony\n'; chronyc tracking 2>/dev/null || true
  elif system_has_systemd; then printf '\n'; timedatectl timesync-status 2>/dev/null || true; fi
}

timezone_list() { timedatectl list-timezones 2>/dev/null; }

timezone_valid() { [[ "$1" =~ ^[A-Za-z0-9_+/-]+$ ]] && timezone_list | grep -qxF -- "$1"; }

timezone_set() {
  local tz rc=0
  ui_info "Current timezone: $(timezone_current)"
  ui_hints 'type to filter, e.g. dhaka or europe/' '↑/↓ move' 'enter select' 'esc back'
  tz="$(timezone_list | gum filter --placeholder 'Type to filter timezones' --height 16)" || rc=$?
  ui_nav_status "$rc" || return
  [[ -n "$tz" ]] || return "$UI_BACK"
  timezone_valid "$tz" || { ui_error "Unknown timezone: $tz"; return 2; }
  ui_confirm "Set the system timezone to $tz?" || return "$UI_BACK"
  opsforge_run timezone-set system_root timedatectl set-timezone "$tz" || { ui_error 'timedatectl set-timezone failed.'; return 1; }
  opsforge_audit "timezone-set:$tz" success
  ui_success "Timezone is now $tz. Local time: $(date '+%Y-%m-%d %H:%M:%S %Z')."
  ui_info 'Services that read the timezone at start (cron, databases, apps) pick it up when restarted.'
}

timezone_ntp() {
  local on="$1"
  [[ "$on" == true || "$on" == false ]] || return 2
  if [[ "$on" == false ]]; then ui_confirm 'Turn off automatic time sync? The clock will drift.' || return "$UI_BACK"; fi
  opsforge_run "timezone-ntp-$on" system_root timedatectl set-ntp "$on" || {
    ui_error 'timedatectl set-ntp failed. Is an NTP service (systemd-timesyncd or chrony) installed?'; return 1; }
  opsforge_audit "timezone-ntp:$on" success
  if [[ "$on" == true ]]; then ui_success 'Automatic time sync is on.'; else ui_success 'Automatic time sync is off.'; fi
}

# Step the clock now instead of waiting for the next poll.
timezone_sync_now() {
  if command -v chronyc >/dev/null 2>&1; then
    opsforge_run timezone-sync system_root chronyc -a makestep || { ui_error 'chronyc makestep failed.'; return 1; }
  elif systemctl list-unit-files systemd-timesyncd.service >/dev/null 2>&1; then
    [[ "$(timedatectl show -p NTP --value 2>/dev/null)" == yes ]] || system_root timedatectl set-ntp true
    opsforge_run timezone-sync system_root systemctl restart systemd-timesyncd.service || { ui_error 'Restarting systemd-timesyncd failed.'; return 1; }
    ui_info 'Waiting up to 15 seconds for a time server...'
    local i
    for ((i = 0; i < 15; i++)); do
      [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]] && break
      sleep 1
    done
  else
    ui_error 'No NTP client found. Install chrony or systemd-timesyncd.'; return 1
  fi
  if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]]; then ui_success "Clock is synchronised: $(date '+%Y-%m-%d %H:%M:%S %Z')."
  else ui_info "Sync requested; not confirmed yet. Check again with \"Show time settings\"."; fi
}
