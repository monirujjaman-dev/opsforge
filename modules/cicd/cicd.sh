#!/usr/bin/env bash
cicd_menu() {
  while true; do local c; c="$(ui_choose 'CI/CD' 'Deploy registered Docker Compose application' 'Deploy registered Dockerfile application' 'Deploy registered systemd application (configured artifact)' 'View deployment history' 'Back')" || return
    case "$c" in
      'Deploy registered Docker Compose application') cicd_deploy_compose;;
      'Deploy registered Dockerfile application') cicd_deploy_dockerfile;;
      'Deploy registered systemd application (configured artifact)') cicd_deploy_systemd;;
      'View deployment history') find "$OPFORGE_DATA_DIR/deployments" -type f -name '*.json' -print0 | xargs -0 -r jq -r '[.id,.application,.commit,.status,.started_at] | @tsv' | column -t -s $'\t' | gum pager || true;;
      Back) return;;
    esac
    ui_pause
  done
}
cicd_pick_app() { applications_select_file; }

# Optional HTTP health gate. A failed check causes the caller to roll back.
cicd_wait_for_health() {
  local endpoint="$1" attempts="${2:-12}" delay="${3:-5}" i
  [[ -n "$endpoint" ]] || { ui_error 'Health checks are enabled but no health.endpoint is configured.'; return 2; }
  [[ "$endpoint" =~ ^https?:// ]] || { ui_error 'Health endpoint must use http:// or https://.'; return 2; }
  command -v curl >/dev/null 2>&1 || { ui_error 'Health checks require curl.'; return 127; }
  for ((i=1; i<=attempts; i++)); do
    if curl --fail --silent --show-error --max-time 5 "$endpoint" >/dev/null 2>&1; then
      ui_success "Health check passed: $endpoint"; return 0
    fi
    (( i == attempts )) || sleep "$delay"
  done
  ui_error "Health check failed after $attempts attempts: $endpoint"
  return 1
}
cicd_record() { local file="$1" app="$2" commit="$3" status="$4"; local id; id="$(opsforge_id)"; mkdir -p "$OPFORGE_DATA_DIR/deployments"; jq -n --arg id "$id" --arg application "$app" --arg commit "$commit" --arg status "$status" --arg started "$(opsforge_timestamp)" '{id:$id,application:$application,commit:$commit,status:$status,started_at:$started}' > "$OPFORGE_DATA_DIR/deployments/$id.json"; }
cicd_deploy_compose() {
  local f app dir compose repo branch old new health_enabled health_endpoint
  f="$(cicd_pick_app)" || return; app="$(yq -r '.name' "$f")"; [[ "$(yq -r '.hosting_type' "$f")" == docker-compose ]] || { ui_error 'Selected application is not Docker Compose hosted.'; return; }
  dir="$(yq -r '.deployment.directory' "$f")"; compose="$(yq -r '.deployment.compose_file' "$f")"; repo="$(yq -r '.source.repository' "$f")"; branch="$(yq -r '.source.branch' "$f")"; health_enabled="$(yq -r '.health.enabled // false' "$f")"; health_endpoint="$(yq -r '.health.endpoint // ""' "$f")"
  [[ -d "$dir/.git" ]] || { ui_error 'Application directory is not a Git checkout.'; return; }
  [[ -f "$dir/$compose" ]] || { ui_error 'Compose file not found.'; return; }
  git -C "$dir" status --porcelain | grep -q . && { ui_error 'Working tree is not clean.'; return; }
  old="$(git -C "$dir" rev-parse HEAD)"; ui_confirm "Deploy $app from $branch?" || return
  local id; id="$(opsforge_id)"; mkdir -p "$OPFORGE_DATA_DIR/deployments"
  if git -C "$dir" fetch origin "$branch" && git -C "$dir" checkout "$branch" && git -C "$dir" pull --ff-only origin "$branch" && (cd "$dir" && docker compose -f "$compose" config -q && docker compose -f "$compose" up -d --build) && { [[ "$health_enabled" != true ]] || cicd_wait_for_health "$health_endpoint"; }; then
    new="$(git -C "$dir" rev-parse HEAD)"; jq -n --arg id "$id" --arg application "$app" --arg previous "$old" --arg commit "$new" --arg status success --arg started "$(opsforge_timestamp)" '{id:$id,application:$application,previous_commit:$previous,commit:$commit,status:$status,started_at:$started}' > "$OPFORGE_DATA_DIR/deployments/$id.json"; opsforge_audit "deploy:$app" success; ui_success "Deployment completed: $new"
  else
    git -C "$dir" reset --hard "$old" || true
    (cd "$dir" && docker compose -f "$compose" up -d --build) || true
    jq -n --arg id "$id" --arg application "$app" --arg previous "$old" --arg status failed --arg started "$(opsforge_timestamp)" '{id:$id,application:$application,previous_commit:$previous,status:$status,started_at:$started}' > "$OPFORGE_DATA_DIR/deployments/$id.json"
    opsforge_audit "deploy:$app" failed; ui_error 'Deployment failed; previous Git revision was restored. Verify runtime health.'; return 1
  fi
}
cicd_deploy_systemd() {
  local f app dir service repo branch old
  f="$(cicd_pick_app)" || return; app="$(yq -r '.name' "$f")"; [[ "$(yq -r '.hosting_type' "$f")" == systemd ]] || { ui_error 'Selected application is not systemd hosted.'; return; }
  dir="$(yq -r '.deployment.directory' "$f")"; service="$(yq -r '.deployment.service_name' "$f")"; repo="$(yq -r '.source.repository' "$f")"; branch="$(yq -r '.source.branch' "$f")"
  [[ -d "$dir/.git" ]] || { ui_error 'Application directory is not a Git checkout.'; return; }
  git -C "$dir" status --porcelain | grep -q . && { ui_error 'Working tree is not clean.'; return; }
  old="$(git -C "$dir" rev-parse HEAD)"; ui_info 'This action pulls the configured repository and restarts the existing systemd service. Build/publish commands must be configured in the service unit.'; ui_confirm "Deploy $app and restart $service?" || return
  if git -C "$dir" fetch origin "$branch" && git -C "$dir" checkout "$branch" && git -C "$dir" pull --ff-only origin "$branch" && opsforge_sudo systemctl restart "$service"; then
    cicd_record "$f" "$app" "$(git -C "$dir" rev-parse HEAD)" success; opsforge_audit "deploy:$app" success
  else
    git -C "$dir" reset --hard "$old" || true; opsforge_sudo systemctl restart "$service" || true; cicd_record "$f" "$app" "$old" failed; opsforge_audit "deploy:$app" failed; return 1
  fi
}


# Build a Git revision into a versioned image, then switch containers. The
# previous container is retained under a temporary name until health succeeds.
cicd_deploy_dockerfile() {
  local f app dir branch old new dockerfile image container port env_file
  local backup old_running health_enabled health_endpoint switched=0 started
  f="$(cicd_pick_app)" || return
  app="$(yq -r '.name' "$f")"
  [[ "$(yq -r '.hosting_type' "$f")" == dockerfile ]] || { ui_error 'Selected application is not Dockerfile hosted.'; return 1; }
  dir="$(yq -r '.deployment.directory' "$f")"
  branch="$(yq -r '.source.branch // "main"' "$f")"
  dockerfile="$(yq -r '.deployment.dockerfile // "Dockerfile"' "$f")"
  image="$(yq -r '.deployment.image // ("opsforge/" + .name)' "$f")"
  container="$(yq -r '.deployment.container_name // .name' "$f")"
  port="$(yq -r '.deployment.port // ""' "$f")"
  env_file="$(yq -r '.deployment.env_file // ""' "$f")"
  health_enabled="$(yq -r '.health.enabled // false' "$f")"
  health_endpoint="$(yq -r '.health.endpoint // ""' "$f")"

  [[ -d "$dir/.git" ]] || { ui_error 'Application directory is not a Git checkout.'; return 1; }
  [[ -f "$dir/$dockerfile" ]] || { ui_error "Dockerfile not found: $dir/$dockerfile"; return 1; }
  [[ -z "$env_file" || -f "$dir/$env_file" ]] || { ui_error "Environment file not found: $dir/$env_file"; return 1; }
  command -v docker >/dev/null 2>&1 || { ui_error 'Docker is required.'; return 127; }
  git -C "$dir" status --porcelain | grep -q . && { ui_error 'Working tree is not clean.'; return 1; }
  old="$(git -C "$dir" rev-parse HEAD)"
  ui_confirm "Build and deploy $app from branch $branch?" || return
  if ! git -C "$dir" fetch origin "$branch" ||
     ! git -C "$dir" checkout "$branch" ||
     ! git -C "$dir" pull --ff-only origin "$branch"; then
    git -C "$dir" reset --hard "$old" || true
    ui_error 'Git update failed; current revision was restored.'
    return 1
  fi

  new="$(git -C "$dir" rev-parse HEAD)"
  backup="${container}-opsforge-rollback-$(opsforge_id | tr -cd 'a-zA-Z0-9' | cut -c1-8)"
  if ! docker build --pull -f "$dir/$dockerfile" -t "$image:$new" "$dir"; then
    git -C "$dir" reset --hard "$old" || true
    ui_error 'Docker image build failed; current container was not changed.'
    cicd_record "$f" "$app" "$old" failed
    return 1
  fi

  old_running=false
  if docker container inspect "$container" >/dev/null 2>&1; then
    [[ "$(docker inspect -f '{{.State.Running}}' "$container")" == true ]] && old_running=true
    docker stop "$container" >/dev/null || true
    if ! docker rename "$container" "$backup"; then
      [[ "$old_running" == true ]] && docker start "$container" >/dev/null || true
      git -C "$dir" reset --hard "$old" || true
      ui_error 'Could not preserve the previous container; deployment aborted.'
      cicd_record "$f" "$app" "$old" failed
      return 1
    fi
    switched=1
  fi

  local run_args=(run -d --name "$container" --restart unless-stopped)
  [[ -z "$port" ]] || run_args+=(-p "$port:$port")
  if [[ -n "$env_file" ]]; then [[ "$env_file" == /* ]] || env_file="$dir/$env_file"; run_args+=(--env-file "$env_file"); fi
  if docker "${run_args[@]}" "$image:$new" >/dev/null; then
    started=true
    if [[ "$health_enabled" == true ]]; then
      cicd_wait_for_health "$health_endpoint" || started=false
    fi
  else
    started=false
  fi

  if [[ "$started" == true ]]; then
    [[ "$switched" == 0 ]] || docker rm -f "$backup" >/dev/null
    cicd_record "$f" "$app" "$new" success
    opsforge_audit "deploy:$app" success
    ui_success "Dockerfile deployment completed: $new"
    return 0
  fi

  docker rm -f "$container" >/dev/null 2>&1 || true
  if [[ "$switched" == 1 ]]; then
    docker rename "$backup" "$container" || ui_error "Rollback container remains available as $backup."
    [[ "$old_running" == true ]] && docker start "$container" >/dev/null || true
  fi
  git -C "$dir" reset --hard "$old" || true
  cicd_record "$f" "$app" "$old" failed
  opsforge_audit "deploy:$app" failed
  ui_error 'Dockerfile deployment failed; previous container/revision rollback was attempted.'
  return 1
}
