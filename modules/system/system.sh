#!/usr/bin/env bash
# System tools: systemd services, swap, disk cleanup and timezone.
# shellcheck source=modules/system/services.sh
source "$OPSFORGE_ROOT/modules/system/services.sh"
# shellcheck source=modules/system/swap.sh
source "$OPSFORGE_ROOT/modules/system/swap.sh"
# shellcheck source=modules/system/cleanup.sh
source "$OPSFORGE_ROOT/modules/system/cleanup.sh"
# shellcheck source=modules/system/timezone.sh
source "$OPSFORGE_ROOT/modules/system/timezone.sh"

system_menu() {
  while true; do
    local c; c="$(ui_menu 'System tools' 'Services' 'Swap' 'Disk cleanup' 'Timezone & time sync')" || return 0
    case "$c" in
      Services) ui_open 'Services' services_menu;;
      Swap) ui_open 'Swap' swap_menu;;
      'Disk cleanup') ui_open 'Disk cleanup' cleanup_menu;;
      'Timezone & time sync') ui_open 'Timezone & time sync' timezone_menu;;
    esac || true
  done
}

# Run a command as root (directly when already root, otherwise through sudo).
system_root() { opsforge_sudo "$@"; }

# True when systemd is PID 1, so systemctl, journalctl and timedatectl work.
system_has_systemd() { [[ -d "${OPFORGE_SYSTEMD_RUN_DIR:-/run/systemd/system}" ]] && command -v systemctl >/dev/null 2>&1; }
system_require_systemd() {
  system_has_systemd && return 0
  ui_error 'This needs systemd, which is not running on this machine (for example inside a container).'
  return 1
}

# Human-readable size from a byte count (1536 -> 1.5K).
system_human_bytes() {
  local b="${1:-0}"
  ((b < 0)) && b=0
  if command -v numfmt >/dev/null 2>&1; then numfmt --to=iec-i --suffix=B --format='%.1f' "$b" | sed 's/\.0B$/B/'
  else printf '%sB\n' "$b"; fi
}

# Bytes available to root on the filesystem holding a path.
system_avail_bytes() { df -P -B1 -- "${1:-/}" 2>/dev/null | awk 'NR==2{print $4}'; }
