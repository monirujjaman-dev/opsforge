#!/usr/bin/env bash
apps_dir="$OPFORGE_CONFIG_DIR/applications"
applications_list() {
  ui_header 'Registered applications'
  local found=0 f
  while IFS= read -r f; do found=1; printf '%-24s %-12s %-12s\n' "$(yq -r '.name' "$f")" "$(yq -r '.hosting_type' "$f")" "$(yq -r '.type' "$f")"; done < <(find "$apps_dir" -maxdepth 1 -type f -name '*.yml' | sort)
  (( found )) || echo 'No applications registered.'
  ui_pause
}
applications_register() {
  local name type hosting path repo branch port domain
  name="$(ui_input 'Application identifier (letters, numbers, . _ -)' 'my-app')" || return
  opsforge_require_safe_name "$name" || return
  [[ ! -e "$apps_dir/$name.yml" ]] || { ui_error 'Application already exists.'; return 1; }
  type="$(ui_choose 'Application type' dotnet node python static custom)" || return
  hosting="$(ui_choose 'Hosting type' docker-compose systemd)" || return
  path="$(ui_input 'Deployment/source directory' "/opt/apps/$name")" || return
  repo="$(ui_input 'Git repository URL (optional)' '')" || return
  branch="$(ui_input 'Git branch' 'main')" || return
  port="$(ui_input 'Application port (optional)' '')" || return
  domain="$(ui_input 'Domain (optional)' '')" || return
  [[ -z "$port" || ( "$port" =~ ^[0-9]{1,5}$ && "$port" -ge 1 && "$port" -le 65535 ) ]] || { ui_error 'Port must be between 1 and 65535.'; return 2; }
  jq -n --arg name "$name" --arg type "$type" --arg hosting "$hosting" --arg repo "$repo" --arg branch "$branch" --arg path "$path" --arg port "$port" --arg domain "$domain" '{version:1,id:$name,name:$name,type:$type,hosting_type:$hosting,source:{repository:$repo,branch:$branch},deployment:{directory:$path,compose_file:"docker-compose.yml",service_name:$name,port:(if $port == "" then null else ($port|tonumber) end),domain:$domain},health:{enabled:false,endpoint:""}}' | yq -P - > "$apps_dir/$name.yml"
  chmod 600 "$apps_dir/$name.yml"
  ui_success "Registered $name"; opsforge_audit "application-register:$name" success
}
applications_select_file() {
  local files=() names=() f n
  while IFS= read -r f; do files+=("$f"); names+=("$(basename "$f" .yml)"); done < <(find "$apps_dir" -maxdepth 1 -type f -name '*.yml' | sort)
  ((${#files[@]})) || { ui_error 'No applications registered.'; return 1; }
  n="$(ui_choose 'Select application' "${names[@]}")" || return 1
  printf '%s' "$apps_dir/$n.yml"
}
applications_lifecycle() {
  local f name hosting dir compose service action
  f="$(applications_select_file)" || return
  name="$(yq -r '.name' "$f")"; hosting="$(yq -r '.hosting_type' "$f")"; dir="$(yq -r '.deployment.directory' "$f")"; compose="$(yq -r '.deployment.compose_file' "$f")"; service="$(yq -r '.deployment.service_name' "$f")"
  action="$(ui_choose "$name action" start stop restart status logs)" || return
  case "$hosting:$action" in
    docker-compose:start) (cd "$dir" && opsforge_run "app-start:$name" docker compose -f "$compose" up -d);;
    docker-compose:stop) ui_confirm "Stop $name?" && (cd "$dir" && docker compose -f "$compose" stop);;
    docker-compose:restart) (cd "$dir" && docker compose -f "$compose" restart);;
    docker-compose:status) (cd "$dir" && docker compose -f "$compose" ps);;
    docker-compose:logs) (cd "$dir" && docker compose -f "$compose" logs --tail 200 -f);;
    systemd:start) opsforge_sudo systemctl start "$service";;
    systemd:stop) ui_confirm "Stop $name?" && opsforge_sudo systemctl stop "$service";;
    systemd:restart) opsforge_sudo systemctl restart "$service";;
    systemd:status) systemctl status --no-pager "$service";;
    systemd:logs) journalctl -u "$service" -n 200 -f;;
  esac
  ui_pause
}
applications_menu() {
  while true; do local c; c="$(ui_choose 'Application management' 'List applications' 'Register application' 'Start/stop/restart/status/logs' 'Remove registration' 'Back')" || return
    case "$c" in 'List applications') applications_list;; 'Register application') applications_register; ui_pause;; 'Start/stop/restart/status/logs') applications_lifecycle;; 'Remove registration') local f; f="$(applications_select_file)" || continue; ui_confirm 'Remove this application registration only? Application data will remain.' && rm -f -- "$f"; ui_pause;; Back) return;; esac
  done
}
