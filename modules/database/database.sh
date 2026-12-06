#!/usr/bin/env bash
db_dir="$OPFORGE_CONFIG_DIR/databases"
database_menu() {
  while true; do local c; c="$(ui_menu 'Databases' 'Register database connection' 'List registrations' 'Test connection' 'Backup database now')" || return 0
    case "$c" in 'Register database connection') ui_action "$c" database_register;; 'List registrations') ui_action "$c" database_list;; 'Test connection') ui_action "$c" database_test;; 'Backup database now') ui_action "$c" backup_database_interactive;; esac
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
  jq -n --arg name "$name" --arg engine "$engine" --arg host "$host" --arg port "$port" --arg db "$db" --arg user "$user" --arg cred "$cred" --arg bd "$backup_directory" '{version:1,name:$name,engine:$engine,host:$host,port:($port|tonumber),database:$db,username:$user,password_env:$cred} + (if $bd != "" then {backup_directory:$bd} else {} end)' | yq -P - > "$db_dir/$name.yml"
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
