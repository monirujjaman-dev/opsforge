#!/usr/bin/env bash
storage_dir="$OPFORGE_CONFIG_DIR/storage"
storage_menu() {
  while true; do local c; c="$(ui_menu 'Storage providers' 'Register S3-compatible storage' 'List storage registrations' 'Test storage repository' 'Initialize Restic repository')" || return 0
    case "$c" in 'Register S3-compatible storage') ui_action "$c" storage_register;; 'List storage registrations') ui_action "$c" storage_list;; 'Test storage repository') ui_action "$c" storage_test;; 'Initialize Restic repository') ui_action "$c" storage_initialize_repository;; esac
  done
}
storage_list() {
  local f found=0
  printf '%s\n' "$(ui_dim "$(printf '%-24s %s' NAME BUCKET/PREFIX)")"
  while IFS= read -r f; do found=1; printf '%-24s %s/%s\n' "$(yq -r '.name' < "$f")" "$(yq -r '.bucket' < "$f")" "$(yq -r '.repository' < "$f")"; done < <(find "$storage_dir" -maxdepth 1 -name '*.yml' | sort)
  (( found )) || ui_info 'No storage providers registered yet. Choose "Register S3-compatible storage" to add one.'
}
storage_test() { backup_select_repository || return; restic snapshots; }
storage_register() {
  local name endpoint region bucket repo ak sk
  name="$(ui_input 'Storage identifier, e.g. primary-s3' '')" || return; opsforge_require_safe_name "$name" || return
  endpoint="$(ui_input 'S3 endpoint URL (without s3: prefix)' 'https://s3.amazonaws.com')" || return
  [[ "$endpoint" =~ ^https:// ]] || { ui_error 'Endpoint must use HTTPS.'; return 2; }
  region="$(ui_input 'Region' 'us-east-1')" || return; bucket="$(ui_input 'Bucket' '')" || return; repo="$(ui_input 'Repository path/prefix' 'opsforge')" || return
  ak="$(ui_input 'Access key environment variable' 'AWS_ACCESS_KEY_ID')" || return; sk="$(ui_input 'Secret key environment variable' 'AWS_SECRET_ACCESS_KEY')" || return
  jq -n --arg name "$name" --arg endpoint "$endpoint" --arg region "$region" --arg bucket "$bucket" --arg repo "$repo" --arg ak "$ak" --arg sk "$sk" '{version:1,name:$name,provider:"s3",endpoint:$endpoint,region:$region,bucket:$bucket,repository:$repo,access_key_env:$ak,secret_key_env:$sk}' | yq -P - > "$storage_dir/$name.yml"
  chmod 600 "$storage_dir/$name.yml"; ui_success "Registered $name. Set access-key environment variables and RESTIC_PASSWORD securely."; opsforge_audit "storage-register:$name" success
}
storage_pick() { local files=() names=() f n; while IFS= read -r f; do files+=("$f"); names+=("$(basename "$f" .yml)"); done < <(find "$storage_dir" -maxdepth 1 -name '*.yml' | sort); ((${#files[@]})) || { ui_error 'No storage providers registered.'; return 1; }; n="$(ui_choose 'Select storage provider' "${names[@]}")" || return; printf '%s' "$storage_dir/$n.yml"; }

storage_initialize_repository() {
  backup_select_repository || return
  if restic snapshots >/dev/null 2>&1; then ui_success 'Repository is already initialized and accessible.'; return 0; fi
  ui_info 'Initialization creates a new encrypted Restic repository at the configured bucket/prefix. Check the endpoint, bucket and prefix carefully.'
  ui_confirm 'Initialize a new Restic repository at this exact location?' || return "$UI_BACK"
  restic init
}
