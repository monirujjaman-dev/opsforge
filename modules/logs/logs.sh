#!/usr/bin/env bash
logs_menu() {
  while true; do local c target; c="$(ui_choose 'Logs' 'Docker container logs' 'systemd service logs' 'OpsForge logs' 'Back')" || return
    case "$c" in
      'Docker container logs') target="$(ui_input 'Container name or ID' '')" || continue; [[ -n "$target" ]] && docker logs --tail 200 -f "$target";;
      'systemd service logs') target="$(ui_input 'systemd unit name' '')" || continue; [[ -n "$target" ]] && journalctl -u "$target" -n 200 -f;;
      'OpsForge logs') tail -n 200 -f "$OPFORGE_LOG_DIR/opsforge.log";; Back) return;;
    esac
  done
}
