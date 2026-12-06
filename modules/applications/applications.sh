#!/usr/bin/env bash
apps_dir="$OPFORGE_CONFIG_DIR/applications"

applications_list() {
  printf '%s\n' "$(ui_dim "$(printf '%-24s %-14s %-12s' NAME HOSTING TYPE)")"
  local found=0 f
  while IFS= read -r f; do
    found=1
    printf '%-24s %-14s %-12s\n' "$(yq -r '.name' < "$f")" "$(yq -r '.hosting_type' < "$f")" "$(yq -r '.type' < "$f")"
  done < <(find "$apps_dir" -maxdepth 1 -type f -name '*.yml' | sort)
  (( found )) || ui_info 'No applications registered yet. Choose "Register application" to add one.'
}

applications_register() {
  local name type hosting path repo branch port domain dockerfile env_file
  name="$(ui_input 'Application identifier, e.g. my-app (letters, numbers, . _ -)' '')" || return
  opsforge_require_safe_name "$name" || return
  [[ ! -e "$apps_dir/$name.yml" ]] || { ui_error 'Application already exists.'; return 1; }
  type="$(ui_choose 'Application type' dotnet node python static custom)" || return
  hosting="$(ui_choose 'Hosting type' docker-compose dockerfile systemd)" || return
  path="$(ui_input 'Deployment/source directory' "/opt/apps/$name")" || return
  repo="$(ui_input 'Git repository URL (optional)' '')" || return
  branch="$(ui_input 'Git branch' 'main')" || return
  port="$(ui_input 'Host/container port (optional; same port inside container)' '')" || return
  domain="$(ui_input 'Domain (optional)' '')" || return
  dockerfile="Dockerfile"; env_file=""
  [[ -z "$port" || ( "$port" =~ ^[0-9]{1,5}$ && "$port" -ge 1 && "$port" -le 65535 ) ]] || { ui_error 'Port must be between 1 and 65535.'; return 2; }
  if [[ "$hosting" == dockerfile ]]; then
    dockerfile="$(ui_input 'Dockerfile path relative to application directory' 'Dockerfile')" || return
    env_file="$(ui_input 'Container env file path (optional; keep secrets outside Git)' '')" || return
    [[ "$dockerfile" != /* && "$dockerfile" != *".."* ]] || { ui_error 'Dockerfile path must be a safe relative path.'; return 2; }
  fi
  jq -n --arg name "$name" --arg type "$type" --arg hosting "$hosting" --arg repo "$repo" --arg branch "$branch" --arg path "$path" --arg port "$port" --arg domain "$domain" --arg dockerfile "$dockerfile" --arg env_file "$env_file" \
    '{version:2,id:$name,name:$name,type:$type,hosting_type:$hosting,source:{repository:$repo,branch:$branch},deployment:{directory:$path,compose_file:"docker-compose.yml",dockerfile:$dockerfile,image:("opsforge/"+$name),container_name:$name,env_file:(if $env_file == "" then null else $env_file end),service_name:$name,port:(if $port == "" then null else ($port|tonumber) end),domain:$domain},health:{enabled:false,endpoint:""}}' |
    yq -P - > "$apps_dir/$name.yml" || { rm -f -- "$apps_dir/$name.yml"; ui_error 'Could not write the application registration.'; return 1; }
  chmod 600 "$apps_dir/$name.yml"
  ui_success "Registered $name"; opsforge_audit "application-register:$name" success
  if [[ -n "$domain" && -n "$port" ]] && caddy_installed && ui_confirm "Serve $name at https://$domain through Caddy now?"; then
    caddy_site_publish "$name" "$domain" "$port" && ui_success "$name is served at https://$domain"
  fi
}

applications_select_file() {
  local files=() names=() f n
  while IFS= read -r f; do files+=("$f"); names+=("$(basename "$f" .yml)"); done < <(find "$apps_dir" -maxdepth 1 -type f -name '*.yml' | sort)
  ((${#files[@]})) || { ui_error 'No applications registered.'; return 1; }
  n="$(ui_choose 'Select application' "${names[@]}")" || return
  printf '%s' "$apps_dir/$n.yml"
}

applications_dockerfile_start() {
  local f="$1" name="$2" dir="$3" dockerfile image container port env_file
  dockerfile="$(yq -r '.deployment.dockerfile // "Dockerfile"' < "$f")"
  image="$(yq -r '.deployment.image // ("opsforge/" + .name)' < "$f")"
  container="$(yq -r '.deployment.container_name // .name' < "$f")"
  port="$(yq -r '.deployment.port // ""' < "$f")"
  env_file="$(yq -r '.deployment.env_file // ""' < "$f")"
  [[ -f "$dir/$dockerfile" ]] || { ui_error "Dockerfile not found: $dir/$dockerfile"; return 1; }
  [[ -z "$env_file" || -f "$dir/$env_file" ]] || { ui_error "Environment file not found: $dir/$env_file"; return 1; }
  command -v docker >/dev/null 2>&1 || { ui_error 'Docker is required.'; return 127; }
  docker build -f "$dir/$dockerfile" -t "$image:local" "$dir" || return
  if docker container inspect "$container" >/dev/null 2>&1; then
    docker start "$container" >/dev/null
  else
    local args=(run -d --name "$container" --restart unless-stopped)
    [[ -z "$port" ]] || args+=(-p "$port:$port")
    if [[ -n "$env_file" ]]; then [[ "$env_file" == /* ]] || env_file="$dir/$env_file"; args+=(--env-file "$env_file"); fi
    docker "${args[@]}" "$image:local"
  fi
  ui_success "Dockerfile application $name is running."
}

applications_lifecycle() {
  local f name hosting dir compose service action container
  f="$(applications_select_file)" || return
  name="$(yq -r '.name' < "$f")"; hosting="$(yq -r '.hosting_type' < "$f")"; dir="$(yq -r '.deployment.directory' < "$f")"
  compose="$(yq -r '.deployment.compose_file // "docker-compose.yml"' < "$f")"
  service="$(yq -r '.deployment.service_name // .name' < "$f")"
  container="$(yq -r '.deployment.container_name // .name' < "$f")"
  action="$(ui_choose "What should happen to $name?" start stop restart status logs)" || return
  case "$hosting:$action" in
    docker-compose:start) (cd "$dir" && opsforge_run "app-start:$name" docker compose -f "$compose" up -d);;
    docker-compose:stop) ui_confirm "Stop $name?" || return "$UI_BACK"; (cd "$dir" && docker compose -f "$compose" stop);;
    docker-compose:restart) (cd "$dir" && docker compose -f "$compose" restart);;
    docker-compose:status) (cd "$dir" && docker compose -f "$compose" ps);;
    docker-compose:logs) (cd "$dir" && docker compose -f "$compose" logs --tail 200 -f);;
    dockerfile:start) applications_dockerfile_start "$f" "$name" "$dir";;
    dockerfile:stop) ui_confirm "Stop $name?" || return "$UI_BACK"; docker stop "$container";;
    dockerfile:restart) docker restart "$container";;
    dockerfile:status) docker container inspect "$container" --format 'Status: {{.State.Status}} | Image: {{.Config.Image}}';;
    dockerfile:logs) docker logs --tail 200 -f "$container";;
    systemd:start) opsforge_sudo systemctl start "$service";;
    systemd:stop) ui_confirm "Stop $name?" || return "$UI_BACK"; opsforge_sudo systemctl stop "$service";;
    systemd:restart) opsforge_sudo systemctl restart "$service";;
    systemd:status) systemctl status --no-pager "$service";;
    systemd:logs) journalctl -u "$service" -n 200 -f;;
  esac
}

applications_remove() {
  local f
  f="$(applications_select_file)" || return
  ui_confirm 'Remove this application registration only? Application data will remain.' || return "$UI_BACK"
  local name; name="$(basename "$f" .yml)"
  if caddy_site_exists "$name" && ui_confirm "Also stop serving $name through Caddy?"; then
    caddy_site_unpublish "$name" || return
  fi
  rm -f -- "$f"; ui_success "Removed registration $(basename "$f" .yml)."
}

applications_menu() {
  while true; do
    local c
    c="$(ui_menu 'Applications' 'List applications' 'Register application' 'Start/stop/restart/status/logs' 'Domains & HTTPS (Caddy)' 'Remove registration')" || return 0
    case "$c" in
      'List applications') ui_action "$c" applications_list;;
      'Register application') ui_action "$c" applications_register;;
      'Start/stop/restart/status/logs') ui_action "$c" applications_lifecycle;;
      'Domains & HTTPS (Caddy)') ui_open "$c" caddy_menu;;
      'Remove registration') ui_action "$c" applications_remove;;
    esac
  done
}
