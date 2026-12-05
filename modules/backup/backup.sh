#!/usr/bin/env bash
backup_database_interactive() {
  local f name engine host port db user envvar pass storage_file repo endpoint bucket id tmp dump_file
  f="$(database_pick)" || return; name="$(yq -r '.name' "$f")"; engine="$(yq -r '.engine' "$f")"; host="$(yq -r '.host' "$f")"; port="$(yq -r '.port' "$f")"; db="$(yq -r '.database' "$f")"; user="$(yq -r '.username' "$f")"; envvar="$(yq -r '.password_env' "$f")"; pass="${!envvar:-}"
  [[ -n "$pass" ]] || { ui_error "Credential environment variable $envvar is not set. Do not put passwords in YAML."; return 1; }
  storage_file="$(storage_pick)" || return; endpoint="$(yq -r '.endpoint' "$storage_file")"; bucket="$(yq -r '.bucket' "$storage_file")"; repo="$(yq -r '.repository' "$storage_file")"
  command -v restic >/dev/null 2>&1 || { ui_error 'Restic is required.'; return 127; }
  [[ -n "${RESTIC_PASSWORD:-}" ]] || { ui_error 'Set RESTIC_PASSWORD securely in the environment.'; return 1; }
  export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-$(printenv "$(yq -r '.access_key_env' "$storage_file")" 2>/dev/null || true)}"
  export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-$(printenv "$(yq -r '.secret_key_env' "$storage_file")" 2>/dev/null || true)}"
  export RESTIC_REPOSITORY="s3:${endpoint}/${bucket}/${repo}"
  id="$(opsforge_id)"; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
  dump_file="$tmp/${name}-${id}.dump"
  ui_info "Creating $engine logical backup for $name..."
  case "$engine" in
    postgresql) PGPASSWORD="$pass" pg_dump -h "$host" -p "$port" -U "$user" -d "$db" -Fc -f "$dump_file";;
    mysql|mariadb) MYSQL_PWD="$pass" mysqldump --single-transaction --routines --triggers -h "$host" -P "$port" -u "$user" "$db" > "$dump_file";;
    mssql) ui_error 'MSSQL logical backup is not enabled in this build. Use native BACKUP DATABASE to a controlled file path, then add it to Restic.'; return 2;;
    mongodb)
      local mongo_user mongo_pass mongo_uri
      mongo_user="$(jq -rn --arg v "$user" '$v|@uri')"
      mongo_pass="$(jq -rn --arg v "$pass" '$v|@uri')"
      mongo_uri="mongodb://${mongo_user}:${mongo_pass}@${host}:${port}/${db}?authSource=admin"
      jq -n --arg uri "$mongo_uri" '{uri:$uri}' > "$tmp/mongo-config.yml"
      chmod 600 "$tmp/mongo-config.yml"
      mongodump --config "$tmp/mongo-config.yml" --archive="$dump_file" --gzip
      ;;
  esac || { ui_error 'Database dump failed.'; return 1; }
  sha256sum "$dump_file" > "$dump_file.sha256"
  restic snapshots >/dev/null 2>&1 || { ui_error 'Restic repository is not initialized or cannot be accessed. Verify endpoint/credentials, then initialize it explicitly from Storage Providers.'; return 1; }
  restic backup "$dump_file" "$dump_file.sha256" --tag "opsforge" --tag "database:$name" --host "$(hostname)" || return 1
  mkdir -p "$OPFORGE_DATA_DIR/operations"
  jq -n --arg id "$id" --arg database "$name" --arg engine "$engine" --arg repository "$RESTIC_REPOSITORY" --arg created "$(opsforge_timestamp)" '{id:$id,database:$database,engine:$engine,repository:$repository,created_at:$created,status:"success"}' > "$OPFORGE_DATA_DIR/operations/backup-$id.json"
  opsforge_audit "database-backup:$name" success; ui_success "Backup uploaded and recorded: $id"
}
backup_menu() {
  while true; do local c; c="$(ui_choose 'Backup & restore' 'Create database backup' 'List Restic snapshots' 'Restore database backup (guided)' 'Apply retention policy' 'Back')" || return
    case "$c" in 'Create database backup') backup_database_interactive; ui_pause;; 'List Restic snapshots') backup_select_repository && restic snapshots --json | jq -r '.[] | [.id,.time,.hostname,(.tags|join(","))] | @tsv' | column -t -s $'\t' | gum pager; ui_pause;; 'Restore database backup (guided)') backup_restore_interactive; ui_pause;; 'Apply retention policy') backup_retention_interactive; ui_pause;; Back) return;; esac
  done
}
backup_select_repository() {
  local f endpoint bucket repo
  f="$(storage_pick)" || return 1; endpoint="$(yq -r '.endpoint' "$f")"; bucket="$(yq -r '.bucket' "$f")"; repo="$(yq -r '.repository' "$f")"
  export RESTIC_REPOSITORY="s3:${endpoint}/${bucket}/${repo}"
  export AWS_DEFAULT_REGION="$(yq -r '.region' "$f")"
  local a s; a="$(yq -r '.access_key_env' "$f")"; s="$(yq -r '.secret_key_env' "$f")"; export AWS_ACCESS_KEY_ID="${!a:-}" AWS_SECRET_ACCESS_KEY="${!s:-}"
  [[ -n "${RESTIC_PASSWORD:-}" ]] || { ui_error 'Set RESTIC_PASSWORD before using Restic.'; return 1; }
}
backup_restore_interactive() {
  backup_select_repository || return
  local snap target dbfile engine host port db user envvar pass tmp archive
  snap="$(restic snapshots --json | jq -r '.[].id' | gum choose --header 'Select snapshot')" || return
  dbfile="$(database_pick)" || return; engine="$(yq -r '.engine' "$dbfile")"; host="$(yq -r '.host' "$dbfile")"; port="$(yq -r '.port' "$dbfile")"; db="$(yq -r '.database' "$dbfile")"; user="$(yq -r '.username' "$dbfile")"; envvar="$(yq -r '.password_env' "$dbfile")"; pass="${!envvar:-}"
  target="$(ui_input 'Restore destination database name (must be a NEW database)' "${db}_restored")" || return
  opsforge_safe_name "$target" || { ui_error 'Invalid target name.'; return 2; }
  [[ "$target" != "$db" ]] || { ui_error 'Restore to a different database name; in-place restore is intentionally disabled in the MVP.'; return 2; }
  ui_confirm "Restore snapshot $snap into NEW database $target on $host? This may create a database." || return
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
  restic restore "$snap" --target "$tmp" || return
  archive="$(find "$tmp" -type f \( -name '*.dump' -o -name '*.sql' \) | head -1)"
  [[ -n "$archive" ]] || { ui_error 'No recognized database dump found in snapshot. Inspect snapshot contents manually.'; return 1; }
  case "$engine" in
    postgresql) PGPASSWORD="$pass" createdb -h "$host" -p "$port" -U "$user" "$target" && PGPASSWORD="$pass" pg_restore -h "$host" -p "$port" -U "$user" -d "$target" "$archive";;
    mysql|mariadb) MYSQL_PWD="$pass" mysqladmin -h "$host" -P "$port" -u "$user" create "$target" && MYSQL_PWD="$pass" mysql -h "$host" -P "$port" -u "$user" "$target" < "$archive";;
    mongodb)
      local mongo_user mongo_pass mongo_uri
      mongo_user="$(jq -rn --arg v "$user" '$v|@uri')"
      mongo_pass="$(jq -rn --arg v "$pass" '$v|@uri')"
      mongo_uri="mongodb://${mongo_user}:${mongo_pass}@${host}:${port}/${db}?authSource=admin"
      jq -n --arg uri "$mongo_uri" '{uri:$uri}' > "$tmp/mongo-config.yml"
      chmod 600 "$tmp/mongo-config.yml"
      mongorestore --config "$tmp/mongo-config.yml" --archive="$archive" --gzip --nsFrom="$db.*" --nsTo="$target.*"
      ;;
    mssql) ui_error 'MSSQL restore is not enabled in this build.'; return 2;;
  esac || { ui_error 'Restore failed. Check database logs and target state.'; return 1; }
  opsforge_audit "database-restore:$target" success; ui_success "Restore completed to $target"
}
backup_retention_interactive() {
  backup_select_repository || return
  local keep_d keep_w keep_m; keep_d="$(ui_input 'Keep daily snapshots' 7)" || return; keep_w="$(ui_input 'Keep weekly snapshots' 4)" || return; keep_m="$(ui_input 'Keep monthly snapshots' 12)" || return
  [[ "$keep_d$keep_w$keep_m" =~ ^[0-9]+$ ]] || { ui_error 'Retention values must be numeric.'; return 2; }
  ui_confirm 'Apply Restic retention and prune repository? This permanently removes expired snapshots.' || return
  restic forget --keep-daily "$keep_d" --keep-weekly "$keep_w" --keep-monthly "$keep_m" --prune
}
