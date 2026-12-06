#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2153  # DBS_* state is shared by modules/database/*.sh
# Sessions, connection settings, users and databases of the selected server
# (see servers.sh). Every function works on DBS_* and runs through dbs_sql.

DBS_SECRETS_DIR="${DBS_SECRETS_DIR:-}"

# ---------------------------------------------------------------- shared

dbs_system_databases() {
  case "$DBS_ENGINE" in
    postgresql) printf '%s\n' postgres template0 template1;;
    mysql|mariadb) printf '%s\n' mysql information_schema performance_schema sys;;
    mssql) printf '%s\n' master model msdb tempdb;;
    mongodb) printf '%s\n' admin config local;;
  esac
}

dbs_is_system_database() { dbs_system_databases | grep -qxF -- "$1"; }

# Show TSV rows under a header row ($1, tab-separated) as a table.
dbs_show() {
  local header="$1" rows; shift
  rows="$("$@")" || return
  if [[ -z "$rows" ]]; then ui_info 'Nothing to show.'; return 0; fi
  { printf '%s\n' "$header"; printf '%s\n' "$rows"; } | dbs_table | dbs_pager
}

# Ask the user to type a name back before something irreversible.
dbs_confirm_typed() {
  local what="$1" name="$2" typed
  typed="$(ui_input "Type the $what name ($name) to confirm" '')" || return
  [[ "$typed" == "$name" ]] || { ui_error 'The name did not match. Nothing was changed.'; return "$UI_BACK"; }
}

dbs_run_ok() {
  local what="$1" err rc=0; shift
  err="$(mktemp)"
  "$@" >/dev/null 2>"$err" || rc=$?
  if ((rc)); then ui_error "$what failed: $(grep -v '^$' "$err" | head -n 3 | paste -sd ' ' -)"; fi
  rm -f -- "$err"; return "$rc"
}

dbs_audit() { opsforge_audit "dbserver-$1:$DBS_ID${2:+:$2}" "${3:-success}"; }

# ---------------------------------------------------------------- service

# Restart the server and wait until it answers again.
dbs_restart() {
  local i
  if [[ "$DBS_KIND" == docker ]]; then
    opsforge_run dbserver-restart docker_cli restart "$DBS_TARGET" >/dev/null || return
  else
    [[ "$DBS_TARGET" == *.service ]] || { ui_error "$DBS_TARGET is not a systemd service. Restart it yourself to apply the change."; return 1; }
    opsforge_run dbserver-restart opsforge_sudo systemctl restart -- "$DBS_TARGET" || return
  fi
  for ((i = 0; i < DBS_WAIT; i++)); do dbs_probe >/dev/null 2>&1 && return 0; sleep 1; done
  dbs_probe >/dev/null 2>&1
}

dbs_service_action() {
  local verb="$1"
  [[ "$verb" =~ ^(start|stop|restart)$ ]] || return 2
  if [[ "$verb" != start ]]; then
    ui_confirm "${verb^} $(dbs_engine_label "$DBS_ENGINE") ($(dbs_where))? Connected applications lose their connections." || return "$UI_BACK"
  fi
  if [[ "$DBS_KIND" == docker ]]; then opsforge_run "dbserver-$verb" docker_cli "$verb" "$DBS_TARGET" >/dev/null || return
  else
    [[ "$DBS_TARGET" == *.service ]] || { ui_error "$DBS_TARGET is not managed by systemd."; return 1; }
    opsforge_run "dbserver-$verb" opsforge_sudo systemctl "$verb" -- "$DBS_TARGET" || return
  fi
  if [[ "$verb" == stop ]]; then DBS_STATE=stopped; else DBS_STATE=running; fi
  unset 'DBS_CONNECTED[$DBS_ID]'
  dbs_audit "$verb"; ui_success "${verb^} $(dbs_where): done."
}

# ---------------------------------------------------------------- sessions

# id, user, database, client, state, seconds/age, detail
dbs_sessions_rows() {
  # shellcheck disable=SC2016  # MongoDB operators, not shell expansions
  case "$DBS_ENGINE" in
    postgresql) dbs_q "SELECT pid, coalesce(usename, ''), coalesce(datname, ''), coalesce(host(client_addr), 'local'), coalesce(state, ''), to_char(now() - backend_start, 'HH24:MI:SS'), left(regexp_replace(coalesce(query, ''), '\\s+', ' ', 'g'), 60) FROM pg_stat_activity WHERE backend_type = 'client backend' AND pid <> pg_backend_pid() ORDER BY backend_start;";;
    mysql|mariadb) dbs_q "SELECT ID, USER, SUBSTRING_INDEX(HOST, ':', 1), IFNULL(DB, ''), COMMAND, TIME, LEFT(REPLACE(REPLACE(IFNULL(INFO, ''), CHAR(10), ' '), CHAR(9), ' '), 60) FROM information_schema.PROCESSLIST WHERE ID <> CONNECTION_ID() AND USER NOT IN ('event_scheduler', 'system user') ORDER BY ID;";;
    mssql) dbs_q "SELECT s.session_id, s.login_name, ISNULL(DB_NAME(s.database_id), ''), ISNULL(c.client_net_address, ''), s.status, DATEDIFF(SECOND, s.login_time, GETDATE()), ISNULL(s.program_name, '') FROM sys.dm_exec_sessions s LEFT JOIN sys.dm_exec_connections c ON c.session_id = s.session_id WHERE s.is_user_process = 1 AND s.session_id <> @@SPID ORDER BY s.session_id;";;
    mongodb) dbs_q 'adm.aggregate([{$currentOp: {allUsers: true, idleConnections: true}}]).forEach(o => {
  if (!o.client) return;
  const p = o.command && o.command.pipeline; if (p && p[0] && p[0].$currentOp) return;
  out(o.opid ?? "", (o.effectiveUsers && o.effectiveUsers[0]) ? o.effectiveUsers[0].user : "", o.ns || "", o.client, o.active ? "active" : "idle", o.secs_running ?? "", o.appName || "");
});';;
  esac
}

dbs_sessions_header() {
  case "$DBS_ENGINE" in
    postgresql) printf 'PID\tUSER\tDATABASE\tCLIENT\tSTATE\tCONNECTED\tLAST QUERY';;
    mysql|mariadb) printf 'ID\tUSER\tCLIENT\tDATABASE\tCOMMAND\tSECONDS\tQUERY';;
    mssql) printf 'SESSION\tLOGIN\tDATABASE\tCLIENT\tSTATUS\tSECONDS\tPROGRAM';;
    mongodb) printf 'OPID\tUSER\tNAMESPACE\tCLIENT\tSTATE\tSECONDS\tAPP';;
  esac
}

dbs_sessions() {
  dbs_connect || return
  dbs_show "$(dbs_sessions_header)" dbs_sessions_rows
}

dbs_session_kill() {
  dbs_connect || return
  local rows=() labels=() line id user db client state rest choice i
  mapfile -t rows < <(dbs_sessions_rows)
  for line in "${rows[@]}"; do
    IFS=$'\t' read -r id user db client state rest <<<"$line"
    if dbs_is_mysql "$DBS_ENGINE"; then local t="$db"; db="$client"; client="$t"; fi
    [[ -n "$id" ]] || continue
    labels+=("$id  ${user:-?}@${client:-?}  ${db:-}  ${state:-}")
  done
  ((${#labels[@]})) || { ui_info 'No other sessions to end.'; return 0; }
  choice="$(ui_choose 'Session to end' "${labels[@]}")" || return
  id="${choice%%  *}"
  [[ "$id" =~ ^[0-9]+$ ]] || { ui_error "Unexpected session id: $id"; return 2; }
  ui_confirm "End session $id? Its open transaction is rolled back." || return "$UI_BACK"
  case "$DBS_ENGINE" in
    postgresql) dbs_run_ok 'Ending the session' dbs_q "SELECT pg_terminate_backend($id);";;
    mysql|mariadb|mssql) dbs_run_ok 'Ending the session' dbs_q "KILL $id;";;
    mongodb) dbs_run_ok 'Ending the operation' dbs_q "const r = adm.killOp($id); if (!r.ok) throw new Error(JSON.stringify(r));";;
  esac || return
  dbs_audit session-kill "$id"; ui_success "Session $id ended."
}

# ---------------------------------------------------------------- settings

dbs_settings_rows() {
  case "$DBS_ENGINE" in
    postgresql) dbs_q "SELECT name, setting || coalesce(' ' || unit, '') FROM pg_settings WHERE name IN ('listen_addresses', 'port', 'max_connections', 'superuser_reserved_connections', 'password_encryption', 'ssl', 'idle_in_transaction_session_timeout', 'statement_timeout') ORDER BY name;" \
      "SELECT 'connections in use', count(*)::text FROM pg_stat_activity WHERE backend_type = 'client backend';";;
    mysql|mariadb) dbs_q "SHOW GLOBAL VARIABLES WHERE Variable_name IN ('bind_address', 'port', 'max_connections', 'max_user_connections', 'wait_timeout', 'max_connect_errors', 'require_secure_transport', 'skip_networking');" \
      "SHOW GLOBAL STATUS WHERE Variable_name IN ('Threads_connected', 'Max_used_connections');";;
    mssql) dbs_q "SELECT name + CASE WHEN name = 'user connections' THEN ' (0 = unlimited)' ELSE '' END, CAST(value_in_use AS varchar(32)) FROM sys.configurations WHERE name IN ('user connections', 'remote access', 'remote login timeout (s)', 'remote query timeout (s)') ORDER BY name;" \
      "SELECT 'connections in use', CAST(COUNT(*) AS varchar(32)) FROM sys.dm_exec_connections;";;
    mongodb) dbs_q 'const o = adm.runCommand({getCmdLineOpts: 1}).parsed; const c = adm.serverStatus().connections; const n = o.net || {};
out("bindIp", n.bindIpAll ? "0.0.0.0 (bindIpAll)" : (n.bindIp || "127.0.0.1"));
out("port", n.port || 27017); out("maxIncomingConnections", n.maxIncomingConnections || "default");
out("authorization", (o.security && o.security.authorization) || "disabled");
out("connections in use", c.current); out("connections available", c.available);';;
  esac
}

dbs_settings() {
  dbs_connect || return
  dbs_show $'SETTING\tVALUE' dbs_settings_rows
}

dbs_set_max_connections() {
  dbs_connect || return
  [[ "$DBS_ENGINE" != mongodb ]] || { ui_info 'MongoDB reads net.maxIncomingConnections from its config file; change it there and restart.'; return 0; }
  local n restart=0
  n="$(ui_input 'Maximum connections' '')" || return
  if ! [[ "$n" =~ ^[0-9]+$ ]] || ((10#$n < 10 || 10#$n > 100000)); then ui_error 'Enter a number from 10 to 100000.'; return 1; fi
  n=$((10#$n))
  case "$DBS_ENGINE" in
    postgresql) dbs_run_ok 'Changing max_connections' dbs_q "ALTER SYSTEM SET max_connections = $n;" || return; restart=1;;
    mysql) dbs_run_ok 'Changing max_connections' dbs_q "SET PERSIST max_connections = $n;" || return;;
    mariadb)
      dbs_run_ok 'Changing max_connections' dbs_q "SET GLOBAL max_connections = $n;" || return
      if [[ "$DBS_KIND" == native ]]; then dbs_mycnf_set max_connections "$n" || return
      else ui_info 'MariaDB forgets this on restart. Add --max-connections to the container command to keep it.'; fi;;
    mssql) dbs_run_ok 'Changing user connections' dbs_q "EXEC sp_configure 'show advanced options', 1; RECONFIGURE;" "EXEC sp_configure 'user connections', $n; RECONFIGURE;" || return; restart=1;;
  esac
  dbs_audit max-connections "$n"
  if ((restart)); then
    ui_success "Saved max connections = $n. It takes effect after a restart."
    ui_confirm "Restart $(dbs_where) now? Connected applications lose their connections." || return 0
    dbs_restart || { ui_error 'The server did not come back after the restart. Check its logs.'; return 1; }
    ui_success 'Restarted.'
  else
    ui_success "Max connections is now $n."
  fi
}

# Connection details an application needs (never the password).
dbs_connection_info() {
  local host_port="$DBS_PORT"
  printf '%s\n' "$(dbs_engine_label "$DBS_ENGINE") on $(dbs_where)"
  if [[ "$DBS_KIND" == docker && -z "$DBS_PORT" ]]; then
    printf 'Not published on the host. Other containers on the same Docker network use host %s, port %s.\n' "$DBS_TARGET" "$DBS_CPORT"
    return 0
  fi
  printf 'Host (this server):  127.0.0.1\nPort:                %s\n' "$host_port"
  [[ "$DBS_KIND" != docker ]] || printf 'From other containers on its network: host %s, port %s\n' "$DBS_TARGET" "$DBS_CPORT"
  printf '\nExample connection strings (replace USER, PASSWORD and DB):\n'
  case "$DBS_ENGINE" in
    postgresql) printf '  postgresql://USER:PASSWORD@127.0.0.1:%s/DB\n' "$host_port";;
    mysql|mariadb) printf '  mysql://USER:PASSWORD@127.0.0.1:%s/DB\n' "$host_port";;
    mongodb) printf '  mongodb://USER:PASSWORD@127.0.0.1:%s/DB?authSource=admin\n' "$host_port";;
    mssql) printf '  Server=127.0.0.1,%s;Database=DB;User Id=USER;Password=PASSWORD;TrustServerCertificate=True\n' "$host_port";;
  esac
}

# ---------------------------------------------------------------- users

# name, scope (MySQL host / MongoDB auth database / empty), details...
dbs_users_rows() {
  case "$DBS_ENGINE" in
    postgresql) dbs_q "SELECT rolname, '', CASE WHEN rolsuper THEN 'superuser' ELSE '' END, CASE WHEN rolcanlogin THEN 'yes' ELSE 'no' END, coalesce((SELECT string_agg(datname, ',' ORDER BY datname) FROM pg_database d WHERE d.datdba = r.oid AND NOT datistemplate), '') FROM pg_roles r WHERE rolname !~ '^pg_' ORDER BY 1;";;
    mysql) dbs_q "SELECT User, Host, plugin, IF(account_locked = 'Y', 'locked', '') FROM mysql.user ORDER BY User, Host;";;
    mariadb) dbs_q "SELECT User, Host, IFNULL(JSON_VALUE(Priv, '$.plugin'), ''), IF(JSON_VALUE(Priv, '$.account_locked') = 'true', 'locked', '') FROM mysql.global_priv ORDER BY User, Host;";;
    mssql) dbs_q "SELECT p.name, '', p.type_desc, CASE WHEN p.is_disabled = 1 THEN 'disabled' ELSE '' END, ISNULL((SELECT STRING_AGG(r.name, ',') FROM sys.server_role_members m JOIN sys.server_principals r ON r.principal_id = m.role_principal_id WHERE m.member_principal_id = p.principal_id), '') FROM sys.server_principals p WHERE p.type IN ('S', 'U', 'G') AND p.name NOT LIKE '##%' AND p.name NOT LIKE 'NT %' ORDER BY p.name;";;
    mongodb) dbs_q 'adm.runCommand({usersInfo: {forAllDBs: true}}).users.forEach(u => out(u.user, u.db, u.roles.map(r => r.role + "@" + r.db).join(",")));';;
  esac
}

dbs_users_header() {
  case "$DBS_ENGINE" in
    postgresql) printf 'USER\t\tROLE\tCAN LOG IN\tOWNS DATABASES';;
    mysql|mariadb) printf 'USER\tHOST\tAUTH PLUGIN\tSTATUS';;
    mssql) printf 'LOGIN\t\tTYPE\tSTATUS\tSERVER ROLES';;
    mongodb) printf 'USER\tAUTH DATABASE\tROLES';;
  esac
}

dbs_users() { dbs_connect || return; dbs_show "$(dbs_users_header)" dbs_users_rows; }

dbs_user_label() {
  case "$DBS_ENGINE" in
    mysql|mariadb) printf '%s@%s' "$1" "$2";;
    mongodb) printf '%s (%s)' "$1" "$2";;
    *) printf '%s' "$1";;
  esac
}

# Accounts the engine or OpsForge itself depends on.
dbs_user_protected() {
  local name="$1" scope="$2" me
  case "$DBS_ENGINE" in
    postgresql) [[ "$name" == postgres ]] && return 0;;
    mysql|mariadb) [[ "$name" =~ ^(root|mysql\.sys|mysql\.session|mysql\.infoschema|mariadb\.sys|debian-sys-maint|healthcheck)$ ]] && return 0;;
    mssql) [[ "$name" == sa || "$name" == '##'* || "$name" == 'NT '* ]] && return 0;;
  esac
  me="$(dbs_current_user 2>/dev/null)"
  if [[ -n "$me" && "$name" == "$me" ]]; then
    # A MongoDB user with the same name in another auth database is a different user.
    [[ "$DBS_ENGINE" == mongodb && "$scope" != admin ]] || return 0
  fi
  return 1
}

# Pick a user; sets DBS_PICK_NAME and DBS_PICK_SCOPE.
dbs_pick_user() {
  local header="$1" rows=() names=() scopes=() labels=() line n s rest choice i
  mapfile -t rows < <(dbs_users_rows)
  for line in "${rows[@]}"; do
    IFS=$'\t' read -r n s rest <<<"$line"
    [[ -n "$n" ]] || continue
    names+=("$n"); scopes+=("$s"); labels+=("$(dbs_user_label "$n" "$s")")
  done
  ((${#labels[@]})) || { ui_error 'No users found.'; return 1; }
  choice="$(ui_choose "$header" "${labels[@]}")" || return
  for i in "${!labels[@]}"; do
    [[ "${labels[$i]}" == "$choice" ]] && { DBS_PICK_NAME="${names[$i]}"; DBS_PICK_SCOPE="${scopes[$i]}"; return 0; }
  done
  return 1
}

dbs_user_ref() {
  case "$DBS_ENGINE" in
    mysql|mariadb) printf '%s@%s' "$(dbs_ql "$1")" "$(dbs_ql "$2")";;
    *) dbs_qi "$1";;
  esac
}

dbs_secret_file() {
  local dir="${DBS_SECRETS_DIR:-$OPFORGE_CONFIG_DIR/secrets}" id
  id="$(printf '%s-%s' "$DBS_TARGET" "$1" | tr -c 'A-Za-z0-9._-' '_')"
  printf '%s/db-%s.password' "$dir" "$id"
}

dbs_generate_password() {
  local p
  while true; do
    p="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
    [[ "$p" =~ [A-Z] && "$p" =~ [a-z] && "$p" =~ [0-9] ]] && { printf '%s' "$p"; return; }
  done
}

# Ask for a new password for user $1. Sets DBS_NEW_PASSWORD and, for a
# generated one, DBS_NEW_PASSWORD_FILE. Nothing is printed.
dbs_ask_password() {
  local user="$1" how p1 p2 f
  DBS_NEW_PASSWORD='' DBS_NEW_PASSWORD_FILE=''
  how="$(ui_choose 'Password' 'Generate a strong password (saved to a private file)' 'Type a password')" || return
  if [[ "$how" == Generate* ]]; then
    f="$(dbs_secret_file "$user")"
    mkdir -p -- "$(dirname -- "$f")"; chmod 700 -- "$(dirname -- "$f")" 2>/dev/null || true
    dbs_generate_password | opsforge_atomic_write "$f"
    DBS_NEW_PASSWORD="$(<"$f")"; DBS_NEW_PASSWORD_FILE="$f"
    return 0
  fi
  p1="$(ui_password 'New password (at least 8 characters)')" || return
  ((${#p1} >= 8)) || { ui_error 'Use at least 8 characters.'; return 1; }
  [[ "$p1" != *$'\n'* ]] || { ui_error 'The password cannot contain a line break.'; return 1; }
  p2="$(ui_password 'Repeat the password')" || return
  [[ "$p1" == "$p2" ]] || { ui_error 'The passwords did not match.'; return 1; }
  DBS_NEW_PASSWORD="$p1"
}

dbs_password_saved_note() {
  [[ -z "${DBS_NEW_PASSWORD_FILE:-}" ]] || ui_info "The password is in $DBS_NEW_PASSWORD_FILE (readable only by you)."
}

dbs_user_create() {
  dbs_connect || return
  local name host='' sql
  name="$(ui_input 'New user name' '')" || return
  dbs_valid_name "$name" || { ui_error 'Use letters, digits, _ or -, starting with a letter or _ (max 63).'; return 1; }
  if dbs_is_mysql "$DBS_ENGINE"; then
    host="$(ui_input 'Connect from which host? (% any, localhost this server, or an IP)' '%')" || return
    dbs_valid_host_pattern "$host" || { ui_error "Not a valid host pattern: $host"; return 1; }
  fi
  dbs_ask_password "$name" || return
  case "$DBS_ENGINE" in
    postgresql) sql="CREATE ROLE $(dbs_qi "$name") LOGIN PASSWORD $(dbs_ql "$DBS_NEW_PASSWORD");";;
    mysql|mariadb) sql="CREATE USER $(dbs_user_ref "$name" "$host") IDENTIFIED BY $(dbs_ql "$DBS_NEW_PASSWORD");";;
    mssql) sql="CREATE LOGIN $(dbs_qi "$name") WITH PASSWORD = $(dbs_ql "$DBS_NEW_PASSWORD");";;
    mongodb) sql="adm.createUser({user: $(dbs_js "$name"), pwd: $(dbs_js "$DBS_NEW_PASSWORD"), roles: []});";;
  esac
  if ! printf '%s\n' "$sql" | dbs_run_ok 'Creating the user' dbs_sql; then
    [[ -z "$DBS_NEW_PASSWORD_FILE" ]] || rm -f -- "$DBS_NEW_PASSWORD_FILE"
    return 1
  fi
  dbs_audit user-create "$name"
  ui_success "Created user $(dbs_user_label "$name" "${host:-admin}")."
  dbs_password_saved_note
  if ui_confirm "Give $name access to a database now?"; then
    DBS_PICK_NAME="$name" DBS_PICK_SCOPE="${host:-admin}"
    dbs_grant_to_picked "${1:-}" || return
  fi
}

dbs_user_password() {
  dbs_connect || return
  dbs_pick_user 'User whose password to change' || return
  local name="$DBS_PICK_NAME" scope="$DBS_PICK_SCOPE" sql me
  me="$(dbs_current_user 2>/dev/null)"
  dbs_ask_password "$name" || return
  case "$DBS_ENGINE" in
    postgresql) sql="ALTER ROLE $(dbs_qi "$name") PASSWORD $(dbs_ql "$DBS_NEW_PASSWORD");";;
    mysql|mariadb) sql="ALTER USER $(dbs_user_ref "$name" "$scope") IDENTIFIED BY $(dbs_ql "$DBS_NEW_PASSWORD");";;
    mssql) sql="ALTER LOGIN $(dbs_qi "$name") WITH PASSWORD = $(dbs_ql "$DBS_NEW_PASSWORD");";;
    mongodb) sql="conn.getDB($(dbs_js "$scope")).changeUserPassword($(dbs_js "$name"), $(dbs_js "$DBS_NEW_PASSWORD"));";;
  esac
  printf '%s\n' "$sql" | dbs_run_ok 'Changing the password' dbs_sql || return
  dbs_audit user-password "$name"
  ui_success "Changed the password of $(dbs_user_label "$name" "$scope")."
  dbs_password_saved_note
  # Keep this session signed in when the admin account's own password changed.
  if [[ -n "$me" && "$name" == "$me" && -n "${DBS_CRED_U[$DBS_ID]:-}" ]]; then DBS_CRED_P["$DBS_ID"]="$DBS_NEW_PASSWORD"; fi
  if [[ -n "$me" && "$name" == "$me" && "$DBS_KIND" == docker ]]; then
    ui_info "The container's root password variable still holds the old password. Update it before the container is recreated."
  fi
}

dbs_user_drop() {
  dbs_connect || return
  dbs_pick_user 'User to delete' || return
  local name="$DBS_PICK_NAME" scope="$DBS_PICK_SCOPE" sql
  if dbs_user_protected "$name" "$scope"; then
    ui_error "$(dbs_user_label "$name" "$scope") is an administrator or system account (or the one OpsForge is signed in as). OpsForge won't delete it."
    return 1
  fi
  ui_info "Applications that sign in as $(dbs_user_label "$name" "$scope") will stop working."
  dbs_confirm_typed user "$name" || return
  case "$DBS_ENGINE" in
    postgresql) sql="DROP ROLE $(dbs_qi "$name");";;
    mysql|mariadb) sql="DROP USER $(dbs_user_ref "$name" "$scope");";;
    mssql) sql="DROP LOGIN $(dbs_qi "$name");";;
    mongodb) sql="conn.getDB($(dbs_js "$scope")).dropUser($(dbs_js "$name"));";;
  esac
  printf '%s\n' "$sql" | dbs_run_ok 'Deleting the user' dbs_sql || {
    [[ "$DBS_ENGINE" != postgresql ]] || ui_info 'PostgreSQL keeps a role that owns databases or objects. Revoke its access or give its databases another owner first.'
    return 1; }
  [[ "$DBS_ENGINE" != mssql ]] || ui_info 'Database users mapped to this login stay in their databases until you revoke access there.'
  dbs_audit user-drop "$name"; ui_success "Deleted $(dbs_user_label "$name" "$scope")."
}

# Access levels offered for grants.
DBS_LEVELS=('Full control (owner)' 'Read and write' 'Read only')

dbs_grant_sql() {
  local level="$1" user="$2" scope="$3" db="$4" u d
  u="$(dbs_user_ref "$user" "$scope")"
  case "$DBS_ENGINE" in
    postgresql)
      u="$(dbs_qi "$user")"; d="$(dbs_qi "$db")"
      case "$level" in
        Full*) printf '%s\n' "ALTER DATABASE $d OWNER TO $u;" '\connect '"$d" "GRANT ALL ON SCHEMA public TO $u;" \
                 "GRANT ALL ON ALL TABLES IN SCHEMA public TO $u;" "GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO $u;";;
        'Read and write') printf '%s\n' "GRANT CONNECT, TEMPORARY ON DATABASE $d TO $u;" '\connect '"$d" "GRANT USAGE ON SCHEMA public TO $u;" \
                 "GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO $u;" "GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO $u;" \
                 "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO $u;" \
                 "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO $u;";;
        *) printf '%s\n' "GRANT CONNECT ON DATABASE $d TO $u;" '\connect '"$d" "GRANT USAGE ON SCHEMA public TO $u;" \
                 "GRANT SELECT ON ALL TABLES IN SCHEMA public TO $u;" "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO $u;";;
      esac;;
    mysql|mariadb)
      d="$(dbs_qi "$db")"
      case "$level" in
        Full*) printf '%s\n' "GRANT ALL PRIVILEGES ON $d.* TO $u;";;
        'Read and write') printf '%s\n' "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE, CREATE TEMPORARY TABLES, LOCK TABLES ON $d.* TO $u;";;
        *) printf '%s\n' "GRANT SELECT, SHOW VIEW ON $d.* TO $u;";;
      esac;;
    mssql)
      d="$(dbs_qi "$db")"; u="$(dbs_qi "$user")"
      printf '%s\n' "USE $d;" "IF USER_ID($(dbs_ql "$user")) IS NULL CREATE USER $u FOR LOGIN $u;"
      case "$level" in
        Full*) printf '%s\n' "ALTER ROLE db_owner ADD MEMBER $u;";;
        'Read and write') printf '%s\n' "ALTER ROLE db_datareader ADD MEMBER $u;" "ALTER ROLE db_datawriter ADD MEMBER $u;";;
        *) printf '%s\n' "ALTER ROLE db_datareader ADD MEMBER $u;";;
      esac;;
    mongodb)
      local role=read; case "$level" in Full*) role=dbOwner;; 'Read and write') role=readWrite;; esac
      printf '%s\n' "conn.getDB($(dbs_js "$scope")).grantRolesToUser($(dbs_js "$user"), [{role: $(dbs_js "$role"), db: $(dbs_js "$db")}]);";;
  esac
}

dbs_revoke_sql() {
  local user="$1" scope="$2" db="$3" u d
  case "$DBS_ENGINE" in
    postgresql)
      u="$(dbs_qi "$user")"; d="$(dbs_qi "$db")"
      printf '%s\n' "DO \$\$ BEGIN IF (SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = $(dbs_ql "$db")) = $(dbs_ql "$user") THEN EXECUTE 'ALTER DATABASE $d OWNER TO ' || quote_ident(current_user); END IF; END \$\$;" \
        "REVOKE ALL ON DATABASE $d FROM $u;" '\connect '"$d" \
        "ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM $u;" "ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM $u;" \
        "REVOKE ALL ON ALL TABLES IN SCHEMA public FROM $u;" "REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM $u;" "REVOKE ALL ON SCHEMA public FROM $u;";;
    mysql|mariadb) printf '%s\n' "REVOKE ALL PRIVILEGES ON $(dbs_qi "$db").* FROM $(dbs_user_ref "$user" "$scope");";;
    mssql) u="$(dbs_qi "$user")"; printf '%s\n' "USE $(dbs_qi "$db");" "IF USER_ID($(dbs_ql "$user")) IS NOT NULL DROP USER $u;";;
    mongodb) printf '%s\n' "const d = conn.getDB($(dbs_js "$scope")); const info = d.getUser($(dbs_js "$user"));" \
      "const roles = (info ? info.roles : []).filter(r => r.db === $(dbs_js "$db"));" \
      "if (roles.length) d.revokeRolesFromUser($(dbs_js "$user"), roles);";;
  esac
}

# Pick a non-system database; prints its name.
dbs_pick_database() {
  local header="$1" names=() n
  while IFS=$'\t' read -r n _; do [[ -n "$n" ]] && ! dbs_is_system_database "$n" && names+=("$n"); done < <(dbs_databases_rows)
  ((${#names[@]})) || { ui_error 'No databases yet. Create one first.'; return 1; }
  ui_choose "$header" "${names[@]}"
}

# Grant DBS_PICK_NAME access to a database ($1 preselects it).
dbs_grant_to_picked() {
  local db="${1:-}" level
  [[ -n "$db" ]] || db="$(dbs_pick_database 'Database')" || return
  level="$(ui_choose 'Access level' "${DBS_LEVELS[@]}")" || return
  dbs_grant_sql "$level" "$DBS_PICK_NAME" "$DBS_PICK_SCOPE" "$db" | dbs_run_ok 'Granting access' dbs_sql "$db" || return
  dbs_audit grant "$DBS_PICK_NAME:$db"
  ui_success "$(dbs_user_label "$DBS_PICK_NAME" "$DBS_PICK_SCOPE") now has ${level,,} access to $db."
  dbs_offer_registration "$DBS_PICK_NAME" "$db"
}

dbs_grant() {
  dbs_connect || return
  dbs_pick_user 'User to give access' || return
  dbs_grant_to_picked
}

dbs_revoke() {
  dbs_connect || return
  dbs_pick_user 'User to take access from' || return
  local db; db="$(dbs_pick_database 'Database')" || return
  ui_confirm "Remove all access of $(dbs_user_label "$DBS_PICK_NAME" "$DBS_PICK_SCOPE") to $db?" || return "$UI_BACK"
  dbs_revoke_sql "$DBS_PICK_NAME" "$DBS_PICK_SCOPE" "$db" | dbs_run_ok 'Revoking access' dbs_sql "$db" || return
  dbs_audit revoke "$DBS_PICK_NAME:$db"
  ui_success "Removed the access of $(dbs_user_label "$DBS_PICK_NAME" "$DBS_PICK_SCOPE") to $db."
}

dbs_user_access() {
  dbs_connect || return
  dbs_pick_user 'User' || return
  local name="$DBS_PICK_NAME" scope="$DBS_PICK_SCOPE"
  case "$DBS_ENGINE" in
    postgresql) dbs_show $'DATABASE\tACCESS' dbs_q "SELECT d.datname, CASE WHEN d.datdba = r.oid THEN 'owner' ELSE coalesce((SELECT string_agg(a.privilege_type, ',') FROM aclexplode(d.datacl) a WHERE a.grantee = r.oid), '') END FROM pg_database d, pg_roles r WHERE r.rolname = $(dbs_ql "$name") AND NOT d.datistemplate ORDER BY 1;" ;;
    mysql|mariadb) dbs_show 'GRANTS' dbs_q "SHOW GRANTS FOR $(dbs_user_ref "$name" "$scope");";;
    mssql) dbs_show $'DATABASE\tROLE' dbs_mssql_user_access "$name";;
    mongodb) dbs_show $'ROLE\tDATABASE' dbs_q "const u = conn.getDB($(dbs_js "$scope")).getUser($(dbs_js "$name")); (u ? u.roles : []).forEach(r => out(r.role, r.db));";;
  esac
}

dbs_mssql_user_access() {
  local db rows=()
  mapfile -t rows < <(dbs_q "SELECT name FROM sys.databases WHERE state_desc = 'ONLINE' ORDER BY name;")
  for db in "${rows[@]}"; do
    [[ -n "$db" ]] || continue
    dbs_q --db "$db" "SELECT DB_NAME(), ISNULL(r.name, 'public') FROM sys.database_principals u LEFT JOIN sys.database_role_members m ON m.member_principal_id = u.principal_id LEFT JOIN sys.database_principals r ON r.principal_id = m.role_principal_id WHERE u.sid = SUSER_SID($(dbs_ql "$1"));" 2>/dev/null || true
  done
}

# After a grant, offer to save an OpsForge connection (used by backups).
dbs_offer_registration() {
  local user="$1" db="$2" name cred
  declare -F database_write_registration >/dev/null || return 0
  [[ -n "$DBS_PORT" ]] || return 0
  ui_confirm "Save $user on $db as an OpsForge connection (for backups)?" || return 0
  name="$(ui_input 'Connection identifier' "$db")" || return 0
  opsforge_require_safe_name "$name" || return 0
  cred="$(printf '%s_PASSWORD' "${name^^}" | tr -c 'A-Z0-9_\n' '_')"
  cred="$(ui_input 'Credential environment variable name (not the password)' "$cred")" || return 0
  [[ "$cred" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { ui_error 'Credential reference must be an environment variable name.'; return 0; }
  local engine="$DBS_ENGINE"
  database_write_registration "$name" "$engine" 127.0.0.1 "$DBS_PORT" "$db" "$user" "$cred" '' || return 0
  if [[ -n "${DBS_NEW_PASSWORD_FILE:-}" ]]; then
    ui_info "Before backups run, set it with: export $cred=\"\$(cat $DBS_NEW_PASSWORD_FILE)\""
  else
    ui_info "Before backups run, set $cred to the password in the environment."
  fi
}

# ---------------------------------------------------------------- databases

# name, size, detail...
dbs_databases_rows() {
  case "$DBS_ENGINE" in
    postgresql) dbs_q "SELECT datname, pg_size_pretty(pg_database_size(datname)), pg_get_userbyid(datdba), pg_encoding_to_char(encoding) FROM pg_database WHERE NOT datistemplate ORDER BY 1;";;
    mysql|mariadb) dbs_q "SELECT s.SCHEMA_NAME, CONCAT(ROUND(COALESCE(SUM(t.DATA_LENGTH + t.INDEX_LENGTH), 0) / 1048576, 1), ' MB'), COUNT(t.TABLE_NAME), s.DEFAULT_CHARACTER_SET_NAME FROM information_schema.SCHEMATA s LEFT JOIN information_schema.TABLES t ON t.TABLE_SCHEMA = s.SCHEMA_NAME GROUP BY s.SCHEMA_NAME, s.DEFAULT_CHARACTER_SET_NAME ORDER BY 1;";;
    mssql) dbs_q "SELECT d.name, CAST(CAST(SUM(f.size) * 8 / 1024.0 AS decimal(18, 1)) AS varchar(32)) + ' MB', ISNULL(SUSER_SNAME(d.owner_sid), ''), d.state_desc FROM sys.databases d JOIN sys.master_files f ON f.database_id = d.database_id GROUP BY d.name, d.owner_sid, d.state_desc ORDER BY d.name;";;
    mongodb) dbs_q 'adm.runCommand({listDatabases: 1}).databases.forEach(d => out(d.name, (d.sizeOnDisk / 1048576).toFixed(1) + " MB", conn.getDB(d.name).getCollectionNames().length));';;
  esac
}

dbs_databases_header() {
  case "$DBS_ENGINE" in
    postgresql) printf 'DATABASE\tSIZE\tOWNER\tENCODING';;
    mysql|mariadb) printf 'DATABASE\tSIZE\tTABLES\tCHARSET';;
    mssql) printf 'DATABASE\tSIZE\tOWNER\tSTATE';;
    mongodb) printf 'DATABASE\tSIZE\tCOLLECTIONS';;
  esac
}

dbs_databases() { dbs_connect || return; dbs_show "$(dbs_databases_header)" dbs_databases_rows; }

dbs_database_create() {
  dbs_connect || return
  local name owner='' sql coll
  name="$(ui_input 'New database name' '')" || return
  dbs_valid_name "$name" || { ui_error 'Use letters, digits, _ or -, starting with a letter or _ (max 63).'; return 1; }
  case "$DBS_ENGINE" in
    postgresql)
      local roles=()
      mapfile -t roles < <(dbs_q "SELECT rolname FROM pg_roles WHERE rolcanlogin AND rolname !~ '^pg_' ORDER BY 1;")
      owner="$(ui_choose 'Owner' '(the admin account)' "${roles[@]}")" || return
      [[ "$owner" != '(the admin account)' ]] || owner=''
      sql="CREATE DATABASE $(dbs_qi "$name")${owner:+ OWNER $(dbs_qi "$owner")};";;
    mysql|mariadb) sql="CREATE DATABASE $(dbs_qi "$name") CHARACTER SET utf8mb4;";;
    mssql) sql="CREATE DATABASE $(dbs_qi "$name");";;
    mongodb)
      ui_info 'MongoDB only keeps a database that has a collection, so OpsForge creates one.'
      coll="$(ui_input 'First collection name' 'app')" || return
      dbs_valid_name "$coll" || { ui_error "Not a valid collection name: $coll"; return 1; }
      sql="conn.getDB($(dbs_js "$name")).createCollection($(dbs_js "$coll"));";;
  esac
  printf '%s\n' "$sql" | dbs_run_ok 'Creating the database' dbs_sql || return
  dbs_audit database-create "$name"; ui_success "Created database $name."
  [[ -z "$owner" ]] || return 0
  if ui_confirm "Create a user for $name now?"; then dbs_user_create "$name"; fi
}

dbs_database_sessions() {
  local db="$1"
  case "$DBS_ENGINE" in
    postgresql) dbs_q "SELECT count(*) FROM pg_stat_activity WHERE datname = $(dbs_ql "$db") AND pid <> pg_backend_pid();";;
    mysql|mariadb) dbs_q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE DB = $(dbs_ql "$db") AND ID <> CONNECTION_ID();";;
    mssql) dbs_q "SELECT COUNT(*) FROM sys.dm_exec_sessions WHERE database_id = DB_ID($(dbs_ql "$db")) AND session_id <> @@SPID;";;
    mongodb) echo 0;;
  esac
}

dbs_database_drop() {
  dbs_connect || return
  local db size sessions sql
  db="$(dbs_pick_database 'Database to delete')" || return
  size="$(dbs_databases_rows | awk -F '\t' -v d="$db" '$1 == d {print $2}')"
  sessions="$(dbs_database_sessions "$db" 2>/dev/null | head -n 1)"; sessions="${sessions//[^0-9]/}"
  ui_error "Deleting $db (${size:-unknown size}) removes all of its data. There is no undo."
  ui_info 'Take a backup first (Databases > Backup database now) if you may need the data.'
  if ((${sessions:-0} > 0)); then ui_info "$sessions session(s) are connected to $db and will be disconnected."; fi
  dbs_confirm_typed database "$db" || return
  case "$DBS_ENGINE" in
    postgresql) sql="SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = $(dbs_ql "$db") AND pid <> pg_backend_pid();"$'\n'"DROP DATABASE $(dbs_qi "$db");";;
    mysql|mariadb) sql="DROP DATABASE $(dbs_qi "$db");";;
    mssql) sql="ALTER DATABASE $(dbs_qi "$db") SET SINGLE_USER WITH ROLLBACK IMMEDIATE;"$'\n'"DROP DATABASE $(dbs_qi "$db");";;
    mongodb) sql="const r = conn.getDB($(dbs_js "$db")).dropDatabase(); if (!r.ok) throw new Error(JSON.stringify(r));";;
  esac
  printf '%s\n' "$sql" | dbs_run_ok 'Deleting the database' dbs_sql || return
  dbs_audit database-drop "$db"; ui_success "Deleted database $db."
}
