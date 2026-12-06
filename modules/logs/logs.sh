#!/usr/bin/env bash
logs_menu() {
  while true; do local c; c="$(ui_menu 'Logs' 'Docker container logs' 'systemd service logs' 'OpsForge logs')" || return 0
    case "$c" in
      'Docker container logs') ui_action "$c" logs_follow docker 'Container name or ID';;
      'systemd service logs') ui_action "$c" logs_follow journal 'systemd unit name';;
      'OpsForge logs') ui_action "$c" logs_follow opsforge;;
    esac
  done
}
# Follow a log stream until Ctrl+C, which stops the stream and returns to the menu.
logs_follow() {
  local kind="$1" target=''
  if [[ "$kind" != opsforge ]]; then
    target="$(ui_input "$2" '')" || return
    [[ -n "$target" ]] || return "$UI_BACK"
  fi
  ui_hints 'following new lines' 'ctrl+c stop'
  case "$kind" in
    docker) docker logs --tail 200 -f "$target";;
    journal) journalctl -u "$target" -n 200 -f;;
    opsforge) tail -n 200 -f "$OPFORGE_LOG_DIR/opsforge.log";;
  esac
}
