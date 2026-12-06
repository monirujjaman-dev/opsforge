#!/usr/bin/env bash
db_dir="$OPFORGE_CONFIG_DIR/databases"
# shellcheck source=modules/database/servers.sh
source "$OPSFORGE_ROOT/modules/database/servers.sh"
# shellcheck source=modules/database/manage.sh
source "$OPSFORGE_ROOT/modules/database/manage.sh"
# shellcheck source=modules/database/exposure.sh
source "$OPSFORGE_ROOT/modules/database/exposure.sh"

database_menu() {
  while true; do local c; c="$(ui_menu 'Databases' 'Installed database servers' 'Register database connection' 'List registrations' 'Test connection' 'Backup database now')" || return 0
    case "$c" in 'Installed database servers') ui_open 'Installed servers' dbs_menu;; 'Register database connection') ui_action "$c" database_register;; 'List registrations') ui_action "$c" database_list;; 'Test connection') ui_action "$c" database_test;; 'Backup database now') ui_action "$c" backup_database_interactive;; esac
  done
}
database_list() {
  local f found=0
  printf '%s\n' "$(ui_dim "$(printf '%-24s %s' NAME ENGINE)")"
  while IFS= read -r f; do found=1; printf '%-24s %s\n' "$(yq -r '.name' < "$f")" "$(yq -r '.engine' < "$f")"; done < <(find "$db_dir" -maxdepth 1 -name '*.yml' | sort)
  (( found )) || ui_info 'No databases registered yet. Choose "Register database connection" to add one.'
}
database_register() {
  local name engine host port db user cred
  name="$(ui_input 'Connection identifier, e.g. production-db' '')" || return; opsforge_require_safe_name "$name" || return
  engine="$(ui_choose 'Database engine' postgresql mysql mariadb mssql mongodb)" || return
  host="$(ui_input 'Host' '127.0.0.1')" || return
  case "$engine" in postgresql) port=5432;; mysql|mariadb) port=3306;; mssql) port=1433;; mongodb) port=27017;; esac
  port="$(ui_input 'Port' "$port")" || return; [[ "$port" =~ ^[0-9]+$ ]] || { ui_error 'Invalid port.'; return; }
  db="$(ui_input 'Database name' '')" || return; user="$(ui_input 'Username' '')" || return
  cred="$(ui_input 'Credential environment variable name (not the password)' "${name^^}_PASSWORD")" || return
  [[ "$cred" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { ui_error 'Credential reference must be an environment variable name.'; return; }
  backup_directory=''
  if [[ "$engine" == mssql ]]; then
    backup_directory="$(ui_input 'Backup directory shared by SQL Server and OpsForge (absolute path)' '/var/opt/mssql/backup')" || return
    [[ "$backup_directory" == /* ]] || { ui_error 'Backup directory must be an absolute path.'; return; }
  fi
  database_write_registration "$name" "$engine" "$host" "$port" "$db" "$user" "$cred" "$backup_directory"
}
# Save a connection profile (no password: only the name of the variable holding it).
database_write_registration() {
  local name="$1" engine="$2" host="$3" port="$4" db="$5" user="$6" cred="$7" bd="${8:-}"
  opsforge_require_safe_name "$name" || return
  if [[ -e "$db_dir/$name.yml" ]]; then ui_confirm "A connection named $name exists. Replace it?" || return "$UI_BACK"; fi
  mkdir -p "$db_dir"
  jq -n --arg name "$name" --arg engine "$engine" --arg host "$host" --arg port "$port" --arg db "$db" --arg user "$user" --arg cred "$cred" --arg bd "$bd" '{version:1,name:$name,engine:$engine,host:$host,port:($port|tonumber),database:$db,username:$user,password_env:$cred} + (if $bd != "" then {backup_directory:$bd} else {} end)' | yq -P - > "$db_dir/$name.yml"
  chmod 600 "$db_dir/$name.yml"; ui_success "Registered $name. Set $cred in the environment before testing/backup."; opsforge_audit "database-register:$name" success
}
database_pick() { local files=() names=() f n; while IFS= read -r f; do files+=("$f"); names+=("$(basename "$f" .yml)"); done < <(find "$db_dir" -maxdepth 1 -name '*.yml' | sort); ((${#files[@]})) || { ui_error 'No databases registered.'; return 1; }; n="$(ui_choose 'Select database' "${names[@]}")" || return; printf '%s' "$db_dir/$n.yml"; }
database_test() {
  local f engine host port db user envvar pass
  f="$(database_pick)" || return; engine="$(yq -r '.engine' < "$f")"; host="$(yq -r '.host' < "$f")"; port="$(yq -r '.port' < "$f")"; db="$(yq -r '.database' < "$f")"; user="$(yq -r '.username' < "$f")"; envvar="$(yq -r '.password_env' < "$f")"; pass="${!envvar:-}"
  case "$engine" in
    postgresql) PGPASSWORD="$pass" pg_isready -h "$host" -p "$port" -d "$db" -U "$user";;
    mysql|mariadb) MYSQL_PWD="$pass" mysqladmin --connect-timeout=5 -h "$host" -P "$port" -u "$user" ping;;
    mssql) [[ -n "$pass" ]] || { ui_error "Set $envvar first."; return 1; }; SQLCMDPASSWORD="$pass" sqlcmd -S "$host,$port" -U "$user" -d "$db" -Q 'SELECT 1' -b;;
    mongodb) ui_info 'mongosh will prompt for the database password; this avoids exposing it in the process argument list.'; mongosh --quiet --host "$host" --port "$port" --username "$user" --password --authenticationDatabase admin "$db" --eval 'db.runCommand({ping:1})';;
  esac
}

# ------------------------------------------------- installed database servers

dbs_menu() {
  while true; do
    local lines=() labels=() l c i intro
    ui_header 'Installed servers'; ui_info 'Looking for database servers on this host and in Docker...' >&2
    mapfile -t lines < <(dbs_detect)
    for l in "${lines[@]}"; do [[ -n "$l" ]] && labels+=("$(dbs_label "$l")"); done
    if ((${#labels[@]})); then intro="  $(ui_dim "${#labels[@]} server(s) found. Pick one to manage it.")"
    else intro="  $(ui_dim 'No PostgreSQL, MySQL, MariaDB, MongoDB or SQL Server found on this host or in Docker.')"; fi
    c="$(UI_MENU_INTRO="$intro" ui_menu 'Installed servers' "${labels[@]}" 'Rescan')" || return 0
    [[ "$c" != Rescan ]] || continue
    for i in "${!labels[@]}"; do
      [[ "${labels[$i]}" == "$c" ]] || continue
      dbs_select "${lines[$i]}"
      ui_open "$(dbs_engine_label "$DBS_ENGINE") ($DBS_TARGET)" dbs_server_menu || true
      break
    done
  done
}

dbs_server_intro() {
  dbs_exposure
  printf '  %s %s%s%s %s%s%s %s\n' "$(ui_dim 'Server')" "$(dbs_engine_label "$DBS_ENGINE") on $(dbs_where)" "$(ui_dim ' · ')" \
    "$(ui_dim 'Port')" "${DBS_PORT:-not published}" "$(ui_dim ' · ')" "$(ui_dim 'State')" "$DBS_STATE"
  printf '  %s %s' "$(ui_dim 'Network access')" "$DBS_EXPO_TEXT"
}

dbs_server_menu() {
  while true; do
    local c title; title="$(dbs_engine_label "$DBS_ENGINE") ($DBS_TARGET)"
    c="$(UI_MENU_INTRO="$(dbs_server_intro)" ui_menu "$title" 'Overview' 'Connections' 'Public access' 'Users' 'Databases' 'Start / stop / restart')" || return 0
    case "$c" in
      Overview) ui_action "$c" dbs_overview;;
      Connections) ui_open "$c" dbs_connections_menu;;
      'Public access') ui_open "$c" dbs_public_menu;;
      Users) ui_open "$c" dbs_users_menu;;
      Databases) ui_open "$c" dbs_databases_menu;;
      'Start / stop / restart') ui_open 'Service' dbs_service_menu;;
    esac
  done
}

dbs_overview() {
  dbs_connect || return
  local version me dbs sessions
  version="$(dbs_version 2>/dev/null | head -n 1)"; me="$(dbs_current_user 2>/dev/null | head -n 1)"
  dbs="$(dbs_databases_rows 2>/dev/null | grep -c .)"; sessions="$(dbs_sessions_rows 2>/dev/null | grep -c .)"
  dbs_exposure
  { printf 'FIELD\tVALUE\n'
    printf 'Engine\t%s %s\n' "$(dbs_engine_label "$DBS_ENGINE")" "$version"
    printf 'Runs as\t%s\n' "$(dbs_where)"
    printf 'Host port\t%s\n' "${DBS_PORT:-not published}"
    printf 'Network access\t%s\n' "$DBS_EXPO_TEXT"
    printf 'Signed in as\t%s\n' "${me:-unknown}"
    printf 'Databases\t%s\n' "$dbs"
    printf 'Other sessions\t%s\n' "$sessions"; } | dbs_table
}

dbs_connections_menu() {
  while true; do
    local c; c="$(ui_menu 'Connections' 'Active sessions' 'End a session' 'Connection settings' 'Change max connections' 'Connection details for apps')" || return 0
    case "$c" in
      'Active sessions') ui_action "$c" dbs_sessions;;
      'End a session') ui_action "$c" dbs_session_kill;;
      'Connection settings') ui_action "$c" dbs_settings;;
      'Change max connections') ui_action "$c" dbs_set_max_connections;;
      'Connection details for apps') ui_action "$c" dbs_connection_info;;
    esac
  done
}

dbs_users_menu() {
  while true; do
    local c; c="$(ui_menu 'Users' 'List users' 'Create user' 'Change password' 'Grant access to a database' 'Revoke access to a database' "Show a user's access" 'Delete user')" || return 0
    case "$c" in
      'List users') ui_action "$c" dbs_users;;
      'Create user') ui_action "$c" dbs_user_create;;
      'Change password') ui_action "$c" dbs_user_password;;
      'Grant access to a database') ui_action "$c" dbs_grant;;
      'Revoke access to a database') ui_action "$c" dbs_revoke;;
      "Show a user's access") ui_action "$c" dbs_user_access;;
      'Delete user') ui_action "$c" dbs_user_drop;;
    esac
  done
}

dbs_databases_menu() {
  while true; do
    local c; c="$(ui_menu 'Databases' 'List databases' 'Create database' 'Delete database')" || return 0
    case "$c" in
      'List databases') ui_action "$c" dbs_databases;;
      'Create database') ui_action "$c" dbs_database_create;;
      'Delete database') ui_action "$c" dbs_database_drop;;
    esac
  done
}

dbs_service_menu() {
  while true; do
    local c; c="$(UI_MENU_INTRO="  $(ui_dim 'State:') $DBS_STATE" ui_menu 'Service' 'Start' 'Stop' 'Restart')" || return 0
    case "$c" in
      Start) ui_action "$c" dbs_service_action start;;
      Stop) ui_action "$c" dbs_service_action stop;;
      Restart) ui_action "$c" dbs_service_action restart;;
    esac
  done
}
