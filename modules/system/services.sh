#!/usr/bin/env bash
# systemd service management: browse, status, start/stop/restart/reload,
# enable/disable at boot, and journal logs.

services_menu() {
  system_has_systemd || { ui_action "$(ui_breadcrumb)" system_require_systemd; return 0; }
  while true; do
    local c; c="$(ui_menu 'Services' 'All services' 'Running services' 'Failed services')" || return 0
    case "$c" in
      'All services') services_browse all;;
      'Running services') services_browse running;;
      'Failed services') services_browse failed;;
    esac || true
  done
}

# Unit names are passed to systemctl as arguments, never through a shell, but
# reject anything that is not a plausible unit name so typos fail early.
services_valid_name() { [[ "$1" =~ ^[A-Za-z0-9@._:-]+$ && "$1" != -* ]]; }

# Normalise "nginx" to "nginx.service"; other unit suffixes are kept.
services_unit() {
  local u="$1"
  [[ "$u" =~ \.(service|socket|timer|target|mount|path)$ ]] || u="$u.service"
  printf '%s' "$u"
}

# Print "UNIT<TAB>ACTIVE<TAB>SUB<TAB>ENABLED<TAB>DESCRIPTION" for every service
# systemd knows about, loaded or not. Filter: all, running or failed.
services_table() {
  local filter="${1:-all}"
  awk -v filter="$filter" -F'\t' '
    FILENAME == ARGV[1] {
      # list-units: UNIT LOAD ACTIVE SUB DESCRIPTION... (space separated)
      n = split($0, f, /[ \t]+/); if (n < 4) next
      u = f[1]; sub(/^[●*] */, "", u); if (u == "") next
      active[u] = f[3]; subst[u] = f[4]
      d = ""; for (i = 5; i <= n; i++) d = d (d == "" ? "" : " ") f[i]
      desc[u] = d; seen[u] = 1; next
    }
    FILENAME == ARGV[2] {
      n = split($0, f, /[ \t]+/); if (n < 2) next
      enabled[f[1]] = f[2]; if (f[1] !~ /@\.service$/) seen[f[1]] = 1
    }
    END {
      for (u in seen) {
        a = (u in active) ? active[u] : "inactive"; s = (u in subst) ? subst[u] : "dead"
        if (filter == "running" && s != "running") continue
        if (filter == "failed" && a != "failed") continue
        printf "%s\t%s\t%s\t%s\t%s\n", u, a, s, (u in enabled ? enabled[u] : "-"), desc[u]
      }
    }' \
    <(systemctl list-units --type=service --all --no-legend --plain --no-pager 2>/dev/null) \
    <(systemctl list-unit-files --type=service --no-legend --plain --no-pager 2>/dev/null) | sort
}

# Aligned one-line rows for the picker: "unit  active (sub)  enabled".
services_rows() {
  awk -F'\t' '{ printf "%-40s %-22s %s\n", $1, $2 " (" $3 ")", $4 }'
}

# Pick a service from a filtered list; prints the unit name.
services_pick() {
  local filter="$1" rows choice rc=0
  rows="$(services_table "$filter" | services_rows)"
  if [[ -z "$rows" ]]; then
    case "$filter" in failed) ui_success 'No failed services.' >&2;; *) ui_info 'No services found.' >&2;; esac
    return 1
  fi
  ui_hints 'type to filter' '↑/↓ move' 'enter select' 'esc back'
  choice="$(printf '%s\n' "$rows" | gum filter --placeholder 'Type to filter services' --height 16)" || rc=$?
  ui_nav_status "$rc" || return
  choice="${choice%% *}"
  [[ -n "$choice" ]] || return "$UI_BACK"
  printf '%s' "$choice"
}

services_browse() {
  local filter="$1" unit rc=0
  ui_header 'Choose a service'
  unit="$(services_pick "$filter")" || rc=$?
  if ((rc != 0)); then
    ((rc == UI_BACK)) || ui_pause
    return 0
  fi
  ui_open "$unit" services_unit_menu "$unit"
}

# One-line state summary, e.g. "active (running) · enabled at boot".
services_state_line() {
  local unit="$1" active sub enabled
  active="$(systemctl show -p ActiveState --value -- "$unit" 2>/dev/null || true)"
  sub="$(systemctl show -p SubState --value -- "$unit" 2>/dev/null || true)"
  enabled="$(systemctl is-enabled -- "$unit" 2>/dev/null || true)"
  printf '%s (%s) · %s' "${active:-unknown}" "${sub:-unknown}" "${enabled:-unknown}"
}

services_unit_menu() {
  local unit="$1" c
  services_valid_name "$unit" || { ui_error "Invalid unit name: $unit"; return 2; }
  while true; do
    c="$(UI_MENU_INTRO="  $(ui_dim 'State') $(services_state_line "$unit")" ui_menu "$unit" \
      'Status' 'Start' 'Stop' 'Restart' 'Reload' 'Enable at boot' 'Disable at boot' 'Recent logs' 'Follow logs')" || return 0
    case "$c" in
      Status) ui_action "$unit status" services_status "$unit";;
      Start) ui_action "Start $unit" services_control start "$unit";;
      Stop) ui_action "Stop $unit" services_control stop "$unit";;
      Restart) ui_action "Restart $unit" services_control restart "$unit";;
      Reload) ui_action "Reload $unit" services_control reload "$unit";;
      'Enable at boot') ui_action "Enable $unit" services_control enable "$unit";;
      'Disable at boot') ui_action "Disable $unit" services_control disable "$unit";;
      'Recent logs') services_logs "$unit";;
      'Follow logs') ui_action "Logs: $unit" services_follow "$unit";;
    esac
  done
}

services_status() { SYSTEMD_COLORS=1 systemctl status --no-pager --lines=20 -- "$1" || true; }

# True for units whose loss can lock you out of the server.
services_is_remote_access() { [[ "$1" =~ ^(ssh|sshd|ssh\.socket|sshd\.socket|ssh\.service|sshd\.service)$ ]]; }

# start|stop|restart|reload|enable|disable a unit, confirming anything that
# takes a service down, then show the resulting state.
services_control() {
  local verb="$1" unit; unit="$(services_unit "$2")"
  services_valid_name "$unit" || { ui_error "Invalid unit name: $unit"; return 2; }
  case "$verb" in start|stop|restart|reload|enable|disable) ;; *) ui_error "Unknown action: $verb"; return 2;; esac
  if [[ "$verb" =~ ^(stop|restart|disable)$ ]] && services_is_remote_access "$unit"; then
    ui_error "$unit provides SSH access. If it does not come back you can be locked out of this server."
  fi
  if [[ "$verb" =~ ^(stop|disable)$ ]] || { [[ "$verb" == restart ]] && services_is_remote_access "$unit"; }; then
    ui_confirm "$(services_verb_title "$verb") $unit?" || return "$UI_BACK"
  fi
  local args=("$verb")
  case "$verb" in
    enable) if ui_confirm "Also start $unit now?"; then args+=(--now); fi;;
    disable) if ui_confirm "Also stop $unit now?"; then args+=(--now); fi;;
  esac
  if opsforge_run "service-$verb" system_root systemctl "${args[@]}" -- "$unit"; then
    ui_success "$(services_verb_title "$verb") $unit: done. Now $(services_state_line "$unit")."
    opsforge_audit "service-$verb:$unit" success
  else
    local rc=$?
    ui_error "systemctl $verb $unit failed. Recent log lines:"
    journalctl -u "$unit" -n 15 --no-pager 2>/dev/null || true
    opsforge_audit "service-$verb:$unit" failure
    return "$rc"
  fi
}

services_verb_title() {
  case "$1" in
    start) printf 'Start';; stop) printf 'Stop';; restart) printf 'Restart';; reload) printf 'Reload';;
    enable) printf 'Enable';; disable) printf 'Disable';; *) printf '%s' "$1";;
  esac
}

services_logs() { journalctl -u "$1" -n 500 --no-pager 2>/dev/null | gum pager || true; }

services_follow() {
  ui_hints 'following new lines' 'ctrl+c stop'
  journalctl -u "$1" -n 100 -f
}
