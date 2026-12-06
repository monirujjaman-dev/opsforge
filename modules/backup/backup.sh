#!/usr/bin/env bash
backup_database_interactive() {
  local f name engine host port db user envvar pass storage_file repo endpoint bucket id tmp dump_file
  f="$(database_pick)" || return; name="$(yq -r '.name' < "$f")"; engine="$(yq -r '.engine' < "$f")"; host="$(yq -r '.host' < "$f")"; port="$(yq -r '.port' < "$f")"; db="$(yq -r '.database' < "$f")"; user="$(yq -r '.username' < "$f")"; envvar="$(yq -r '.password_env' < "$f")"; pass="${!envvar:-}"
  [[ -n "$pass" ]] || { ui_error "Credential environment variable $envvar is not set. Do not put passwords in YAML."; return 1; }
  storage_file="$(storage_pick)" || return; endpoint="$(yq -r '.endpoint' < "$storage_file")"; bucket="$(yq -r '.bucket' < "$storage_file")"; repo="$(yq -r '.repository' < "$storage_file")"
  command -v restic >/dev/null 2>&1 || { ui_error 'Restic is required.'; return 127; }
  [[ -n "${RESTIC_PASSWORD:-}" ]] || { ui_error 'Set RESTIC_PASSWORD securely in the environment.'; return 1; }
  export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-$(printenv "$(yq -r '.access_key_env' < "$storage_file")" 2>/dev/null || true)}"
  export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-$(printenv "$(yq -r '.secret_key_env' < "$storage_file")" 2>/dev/null || true)}"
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

backup_profile_dir="$OPFORGE_CONFIG_DIR/backups"

backup_configure_repository_file() {
  local storage_file="$1" endpoint bucket repo ak sk
  [[ -f "$storage_file" ]] || { opsforge_error "Storage profile not found: $storage_file"; return 1; }
  endpoint="$(yq -r '.endpoint // ""' < "$storage_file")"
  bucket="$(yq -r '.bucket // ""' < "$storage_file")"
  repo="$(yq -r '.repository // ""' < "$storage_file")"
  ak="$(yq -r '.access_key_env // ""' < "$storage_file")"
  sk="$(yq -r '.secret_key_env // ""' < "$storage_file")"
  [[ "$endpoint" == https://* && -n "$bucket" && -n "$repo" ]] || { opsforge_error 'Storage profile is incomplete or does not use HTTPS.'; return 2; }
  [[ "$ak" =~ ^[A-Z_][A-Z0-9_]*$ && "$sk" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { opsforge_error 'Storage credential environment variable names are invalid.'; return 2; }
  export RESTIC_REPOSITORY="s3:${endpoint}/${bucket}/${repo}"
  AWS_DEFAULT_REGION="$(yq -r '.region // "us-east-1"' < "$storage_file")"; export AWS_DEFAULT_REGION
  export AWS_ACCESS_KEY_ID="${!ak:-}" AWS_SECRET_ACCESS_KEY="${!sk:-}"
  [[ -n "$AWS_ACCESS_KEY_ID" && -n "$AWS_SECRET_ACCESS_KEY" && -n "${RESTIC_PASSWORD:-}" ]] || {
    opsforge_error "Set $ak, $sk and RESTIC_PASSWORD in the process environment (use the profile's protected systemd EnvironmentFile for scheduled jobs)."; return 1;
  }
}

backup_profile_run() {
  local profile="$1" pf name database storage_file dbf engine host port db user envvar pass
  local tmp dump_file checksum id output snapshot_id created catalog lockfile keep_d keep_w keep_m retention_status
  opsforge_safe_name "$profile" || { opsforge_error 'Invalid backup profile identifier.'; return 2; }
  pf="$backup_profile_dir/$profile.yml"
  [[ -f "$pf" ]] || { opsforge_error "Backup profile not found: $profile"; return 1; }
  name="$(yq -r '.name // ""' < "$pf")"; database="$(yq -r '.database // ""' < "$pf")"
  [[ "$name" == "$profile" && -n "$database" ]] || { opsforge_error 'Backup profile name/database is missing or inconsistent.'; return 2; }
  opsforge_safe_name "$database" || { opsforge_error 'Backup profile contains an invalid database profile identifier.'; return 2; }
  local storage_name; storage_name="$(yq -r '.storage // ""' < "$pf")"
  opsforge_safe_name "$storage_name" || { opsforge_error 'Backup profile contains an invalid storage profile identifier.'; return 2; }
  mkdir -p "$OPFORGE_DATA_DIR/backups"
  local backup_lock_file="$OPFORGE_DATA_DIR/backups/profile-$profile.lock" backup_lock_fd
  exec {backup_lock_fd}>"$backup_lock_file"
  chmod 600 "$backup_lock_file"
  flock -n "$backup_lock_fd" || { opsforge_error "A backup run for profile $profile is already active."; return 1; }
  dbf="$OPFORGE_CONFIG_DIR/databases/$database.yml"
  [[ -f "$dbf" ]] || { opsforge_error "Database profile not found: $database"; return 1; }
  storage_file="$OPFORGE_CONFIG_DIR/storage/$(yq -r '.storage // ""' < "$pf").yml"
  [[ -f "$storage_file" ]] || { opsforge_error 'Storage profile referenced by backup profile was not found.'; return 1; }
  opsforge_require restic || return $?
  engine="$(yq -r '.engine' < "$dbf")"; host="$(yq -r '.host' < "$dbf")"; port="$(yq -r '.port' < "$dbf")"
  db="$(yq -r '.database' < "$dbf")"; user="$(yq -r '.username' < "$dbf")"; envvar="$(yq -r '.password_env' < "$dbf")"
  [[ "$envvar" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { opsforge_error 'Database profile password_env is invalid.'; return 2; }
  pass="${!envvar:-}"
  [[ -n "$pass" ]] || { opsforge_error "Database credential variable $envvar is not set."; return 1; }
  backup_configure_repository_file "$storage_file" || return $?
  restic snapshots >/dev/null 2>&1 || { opsforge_error 'Restic repository is not initialized or cannot be accessed. Initialize it explicitly before scheduling backups.'; return 1; }
  id="$(opsforge_id)"
  if [[ "$engine" == mssql ]]; then
    local mssql_backup_dir
    mssql_backup_dir="$(yq -r '.backup_directory // ""' < "$dbf")"
    [[ -n "$mssql_backup_dir" ]] || { opsforge_error 'SQL Server profile is missing backup_directory. Re-register it with a SQL Server-local backup path.'; return 2; }
    tmp="$mssql_backup_dir"; dump_file="$tmp/opsforge-${id}.bak"
  else
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/opsforge-backup.XXXXXX")" || return 1
    chmod 700 "$tmp"; dump_file="$tmp/opsforge-${id}.dump"
  fi
  opsforge_info "Creating $engine backup for database profile $database (profile: $profile)."
  case "$engine" in
    postgresql) opsforge_require pg_dump || { rm -rf "$tmp"; return 127; }; PGPASSWORD="$pass" pg_dump -h "$host" -p "$port" -U "$user" -d "$db" -Fc -f "$dump_file";;
    mysql|mariadb) opsforge_require mysqldump || { rm -rf "$tmp"; return 127; }; MYSQL_PWD="$pass" mysqldump --single-transaction --routines --triggers -h "$host" -P "$port" -u "$user" "$db" > "$dump_file";;
    mongodb)
      opsforge_require mongodump || { rm -rf "$tmp"; return 127; }
      local mongo_user mongo_pass mongo_uri
      mongo_user="$(jq -rn --arg v "$user" '$v|@uri')"; mongo_pass="$(jq -rn --arg v "$pass" '$v|@uri')"
      mongo_uri="mongodb://${mongo_user}:${mongo_pass}@${host}:${port}/${db}?authSource=admin"
      jq -n --arg uri "$mongo_uri" '{uri:$uri}' > "$tmp/mongo-config.yml"; chmod 600 "$tmp/mongo-config.yml"
      mongodump --config "$tmp/mongo-config.yml" --archive="$dump_file" --gzip;;
    mssql)
      opsforge_require sqlcmd || return 127
      # shellcheck source=adapters/databases/mssql/backup.sh
      source "$OPSFORGE_ROOT/adapters/databases/mssql/backup.sh"
      mssql_backup_database "$host" "$port" "$db" "$user" "$pass" "$tmp" "$dump_file" || { opsforge_error 'SQL Server native backup failed.'; rm -f -- "$dump_file"; return 1; }
      ;;
    *) opsforge_error "Unsupported database engine: $engine"; rm -rf "$tmp"; return 2;;
  esac || { opsforge_error 'Database dump failed.'; rm -rf "$tmp"; return 1; }
  [[ -s "$dump_file" ]] || { opsforge_error 'Database dump is empty; refusing to upload.'; if [[ "$engine" == mssql ]]; then rm -f -- "$dump_file"; else rm -rf "$tmp"; fi; return 1; }
  checksum="$(sha256sum "$dump_file" | awk '{print $1}')"
  printf '%s  %s\n' "$checksum" "$(basename "$dump_file")" > "$dump_file.sha256"
  output="$tmp/restic-output.json"
  if ! restic backup --json "$dump_file" "$dump_file.sha256" --tag opsforge --tag "database:$database" --tag "profile:$profile" --host "$(hostname)" > "$output" 2>&1; then
    cat "$output" >&2; opsforge_error 'Restic upload failed.'; [[ "$engine" == mssql ]] && rm -f -- "$dump_file" "$dump_file.sha256"; [[ "$engine" == mssql ]] || rm -rf "$tmp"; return 1
  fi
  snapshot_id="$(jq -sr '[.[] | select(.message_type? == "summary") | .snapshot_id] | last // empty' "$output" 2>/dev/null || true)"
  keep_d="$(yq -r '.retention.daily // 7' < "$pf")"; keep_w="$(yq -r '.retention.weekly // 4' < "$pf")"; keep_m="$(yq -r '.retention.monthly // 12' < "$pf")"
  retention_status=success
  if [[ "$keep_d$keep_w$keep_m" =~ ^[0-9]+$ ]]; then
    if ! restic forget --tag "profile:$profile" --keep-daily "$keep_d" --keep-weekly "$keep_w" --keep-monthly "$keep_m" --prune; then
      retention_status=warning; opsforge_warn "Backup succeeded, but retention/prune failed for profile $profile. Review Restic output."
    fi
  else
    retention_status=warning; opsforge_warn "Invalid retention values in profile $profile; skipped automatic retention."
  fi
  created="$(opsforge_timestamp)"; catalog="$OPFORGE_DATA_DIR/backups/catalog.jsonl"; lockfile="$OPFORGE_DATA_DIR/backups/catalog.lock"
  mkdir -p "$(dirname "$catalog")"; touch "$catalog" "$lockfile"; chmod 600 "$catalog" "$lockfile"
  jq -cn --arg id "$id" --arg profile "$profile" --arg database "$database" --arg engine "$engine" \
    --arg storage "$(yq -r '.storage' < "$pf")" --arg repository "$RESTIC_REPOSITORY" --arg snapshot_id "$snapshot_id" \
    --arg created_at "$created" --arg checksum "$checksum" --arg host "$(hostname)" --arg retention_status "$retention_status" \
    '{id:$id,profile:$profile,database:$database,engine:$engine,storage:$storage,repository:$repository,snapshot_id:$snapshot_id,created_at:$created_at,checksum_sha256:$checksum,host:$host,status:"success",retention_status:$retention_status}' \
    | { flock -x 9; cat >> "$catalog"; } 9>"$lockfile"
  if [[ "$engine" == mssql ]]; then rm -f -- "$dump_file" "$dump_file.sha256"; else rm -rf "$tmp"; fi
  opsforge_audit "scheduled-backup:$profile:$database" success
  opsforge_success "Backup completed. Catalog ID: $id${snapshot_id:+ | Restic snapshot: $snapshot_id}"
}

backup_profile_create() {
  local name db storage schedule daily weekly monthly path
  name="$(ui_input 'Backup profile identifier, e.g. nightly-production' '')" || return
  opsforge_safe_name "$name" || { ui_error 'Invalid profile name.'; return 2; }
  path="$backup_profile_dir/$name.yml"
  [[ ! -e "$path" ]] || { ui_error 'A backup profile with this name already exists.'; return 2; }
  db="$(database_pick)" || return; db="$(basename "$db" .yml)"
  storage="$(storage_pick)" || return; storage="$(basename "$storage" .yml)"
  schedule="$(ui_input 'systemd OnCalendar expression (e.g. *-*-* 02:00:00)' '*-*-* 02:00:00')" || return
  if ! { command -v systemd-analyze >/dev/null 2>&1 && systemd-analyze calendar "$schedule" >/dev/null 2>&1; }; then ui_error 'Invalid OnCalendar expression (systemd-analyze could not validate it).'; return 2; fi
  daily="$(ui_input 'Keep daily snapshots' '7')" || return; weekly="$(ui_input 'Keep weekly snapshots' '4')" || return; monthly="$(ui_input 'Keep monthly snapshots' '12')" || return
  [[ "$daily$weekly$monthly" =~ ^[0-9]+$ ]] || { ui_error 'Retention values must be non-negative integers.'; return 2; }
  jq -n --arg name "$name" --arg db "$db" --arg storage "$storage" --arg schedule "$schedule" \
    --argjson daily "$daily" --argjson weekly "$weekly" --argjson monthly "$monthly" \
    '{version:1,name:$name,database:$db,storage:$storage,schedule:{enabled:false,on_calendar:$schedule},retention:{daily:$daily,weekly:$weekly,monthly:$monthly}}' \
    | yq -P - > "$path"
  chmod 600 "$path"; ui_success "Created backup profile: $path"; opsforge_audit "backup-profile-create:$name" success
}

backup_catalog_list() {
  local catalog="$OPFORGE_DATA_DIR/backups/catalog.jsonl"
  [[ -s "$catalog" ]] || { opsforge_info 'No backup catalog entries yet.'; return 0; }
  local rendered rows
  rows="$(jq -r '[.created_at,.profile,.database,.engine,(.snapshot_id // "pending"),.status,.checksum_sha256] | @tsv' "$catalog")"
  if command -v column >/dev/null 2>&1; then
    rendered="$( { printf 'CREATED\tPROFILE\tDATABASE\tENGINE\tSNAPSHOT\tSTATUS\tSHA256\n'; printf '%s\n' "$rows"; } | column -t -s $'\t')"
  else
    rendered="CREATED  PROFILE  DATABASE  ENGINE  SNAPSHOT  STATUS  SHA256\n${rows//$'\t'/  }"
  fi
  if command -v gum >/dev/null 2>&1; then printf '%s\n' "$rendered" | gum pager; else printf '%s\n' "$rendered"; fi
}

backup_profile_pick() {
  local files=() names=() f
  while IFS= read -r f; do files+=("$f"); names+=("$(basename "$f" .yml)"); done < <(find "$backup_profile_dir" -maxdepth 1 -type f -name '*.yml' | sort)
  ((${#files[@]})) || { ui_error 'No backup profiles found. Create one first.'; return 1; }
  local n; n="$(ui_choose 'Select backup profile' "${names[@]}")" || return; printf '%s' "$n"
}

backup_menu() {
  while true; do local c; c="$(ui_menu 'Backup & restore' 'Create database backup' 'Create backup profile' 'Run backup profile now' 'View backup catalog' 'List Restic snapshots' 'Restore database backup (guided)' 'Apply retention policy')" || return 0
    case "$c" in 'Create database backup') ui_action "$c" backup_database_interactive;; 'Create backup profile') ui_action "$c" backup_profile_create;; 'Run backup profile now') ui_action "$c" backup_profile_run_interactive;; 'View backup catalog') backup_catalog_list;; 'List Restic snapshots') ui_action "$c" backup_snapshots_list;; 'Restore database backup (guided)') ui_action "$c" backup_restore_interactive;; 'Apply retention policy') ui_action "$c" backup_retention_interactive;; esac
  done
}
backup_profile_run_interactive() { local p; p="$(backup_profile_pick)" || return; backup_profile_run "$p"; }
backup_snapshots_list() { backup_select_repository || return; restic snapshots --json | jq -r '.[] | [.id,.time,.hostname,(.tags|join(","))] | @tsv' | column -t -s $'\t' | gum pager; }
backup_select_repository() {
  local f endpoint bucket repo
  f="$(storage_pick)" || return; endpoint="$(yq -r '.endpoint' < "$f")"; bucket="$(yq -r '.bucket' < "$f")"; repo="$(yq -r '.repository' < "$f")"
  export RESTIC_REPOSITORY="s3:${endpoint}/${bucket}/${repo}"
  AWS_DEFAULT_REGION="$(yq -r '.region' < "$f")"; export AWS_DEFAULT_REGION
  local a s; a="$(yq -r '.access_key_env' < "$f")"; s="$(yq -r '.secret_key_env' < "$f")"; export AWS_ACCESS_KEY_ID="${!a:-}" AWS_SECRET_ACCESS_KEY="${!s:-}"
  [[ -n "${RESTIC_PASSWORD:-}" ]] || { ui_error 'Set RESTIC_PASSWORD before using Restic.'; return 1; }
}
# Restore a SQL Server native backup from a Restic snapshot into a NEW database.
# The .bak is staged inside the profile's backup_directory so SQL Server can read it,
# its SHA-256 is checked against the sidecar written at backup time, and the staged
# copy is removed afterwards whatever the outcome.
backup_restore_mssql_snapshot() {
  local snap="$1" dbfile="$2" target="$3" host="$4" port="$5" user="$6" pass="$7"
  local backup_dir data_dir log_dir work bak_files bak sidecar staged rc
  backup_dir="$(yq -r '.backup_directory // ""' < "$dbfile")"
  data_dir="$(yq -r '.restore_data_directory // ""' < "$dbfile")"
  log_dir="$(yq -r '.restore_log_directory // ""' < "$dbfile")"
  [[ "$backup_dir" == /* && -d "$backup_dir" && -w "$backup_dir" ]] || {
    opsforge_error 'SQL Server profile needs backup_directory: an existing absolute path writable by OpsForge and readable by SQL Server.'; return 2
  }
  [[ -n "$pass" ]] || { opsforge_error 'Database credential variable is not set.'; return 1; }
  opsforge_require sqlcmd || return 127
  # shellcheck source=adapters/databases/mssql/restore.sh
  source "$OPSFORGE_ROOT/adapters/databases/mssql/restore.sh"
  mssql_restore_target_absent "$host" "$port" "$user" "$pass" "$target" || return
  work="$(mktemp -d "$backup_dir/.opsforge-restore.XXXXXX")" || return 1
  chmod 700 "$work"
  if ! restic restore "$snap" --target "$work"; then
    rm -rf -- "$work"; opsforge_error 'Restic restore failed.'; return 1
  fi
  bak_files="$(find "$work" -type f -name '*.bak')"
  if [[ -z "$bak_files" || "$(printf '%s\n' "$bak_files" | wc -l)" -ne 1 ]]; then
    rm -rf -- "$work"; opsforge_error 'Snapshot must contain exactly one SQL Server .bak file. Pick a SQL Server backup snapshot.'; return 1
  fi
  bak="$bak_files"; sidecar="$bak.sha256"
  if [[ -f "$sidecar" ]]; then
    if ! (cd "$(dirname "$bak")" && sha256sum -c --status "$(basename "$sidecar")"); then
      rm -rf -- "$work"; opsforge_error 'Checksum of the restored .bak does not match the one recorded at backup time; refusing to restore.'; return 1
    fi
  else
    opsforge_warn 'Snapshot has no .sha256 sidecar; relying on SQL Server CHECKSUM verification only.'
  fi
  staged="$backup_dir/opsforge-restore-$(opsforge_id).bak"
  mv -- "$bak" "$staged" && chmod 0644 "$staged"
  rm -rf -- "$work"
  [[ -s "$staged" ]] || { rm -f -- "$staged"; opsforge_error 'Could not stage the backup file for SQL Server.'; return 1; }
  rc=0
  mssql_restore_database "$host" "$port" "$user" "$pass" "$backup_dir" "$staged" "$target" "$data_dir" "$log_dir" || rc=$?
  rm -f -- "$staged"
  return "$rc"
}

backup_restore_interactive() {
  backup_select_repository || return
  local snap target dbfile engine host port db user envvar pass tmp archive
  local snap_ids; snap_ids="$(restic snapshots --json | jq -r '.[].id')" || return 1
  [[ -n "$snap_ids" ]] || { ui_error 'No snapshots found in this repository.'; return 1; }
  local -a snap_list; mapfile -t snap_list <<< "$snap_ids"
  snap="$(ui_choose 'Select snapshot' "${snap_list[@]}")" || return
  dbfile="$(database_pick)" || return; engine="$(yq -r '.engine' < "$dbfile")"; host="$(yq -r '.host' < "$dbfile")"; port="$(yq -r '.port' < "$dbfile")"; db="$(yq -r '.database' < "$dbfile")"; user="$(yq -r '.username' < "$dbfile")"; envvar="$(yq -r '.password_env' < "$dbfile")"; pass="${!envvar:-}"
  target="$(ui_input 'Restore destination database name (must be a NEW database)' "${db}_restored")" || return
  opsforge_safe_name "$target" || { ui_error 'Invalid target name.'; return 2; }
  [[ "$target" != "$db" ]] || { ui_error 'Restore to a different database name; in-place restore is intentionally disabled in the MVP.'; return 2; }
  ui_confirm "Restore snapshot $snap into NEW database $target on $host? This may create a database." || return "$UI_BACK"
  if [[ "$engine" == mssql ]]; then
    backup_restore_mssql_snapshot "$snap" "$dbfile" "$target" "$host" "$port" "$user" "$pass" || { ui_error 'SQL Server restore failed. Check the messages above and the SQL Server error log.'; return 1; }
    opsforge_audit "database-restore:$target" success; ui_success "Restore completed to $target"; return 0
  fi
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
  esac || { ui_error 'Restore failed. Check database logs and target state.'; return 1; }
  opsforge_audit "database-restore:$target" success; ui_success "Restore completed to $target"
}
backup_retention_interactive() {
  backup_select_repository || return
  local keep_d keep_w keep_m; keep_d="$(ui_input 'Keep daily snapshots' 7)" || return; keep_w="$(ui_input 'Keep weekly snapshots' 4)" || return; keep_m="$(ui_input 'Keep monthly snapshots' 12)" || return
  [[ "$keep_d$keep_w$keep_m" =~ ^[0-9]+$ ]] || { ui_error 'Retention values must be numeric.'; return 2; }
  ui_confirm 'Apply Restic retention and prune repository? This permanently removes expired snapshots.' || return "$UI_BACK"
  restic forget --keep-daily "$keep_d" --keep-weekly "$keep_w" --keep-monthly "$keep_m" --prune
}
