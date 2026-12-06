#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2153  # DBS_* state is shared by modules/database/*.sh
# Database servers installed on this host: detection and the SQL runner.
#
# A server is either "native" (a process on the host, usually a systemd unit)
# or "docker" (a container). Detection looks at listening TCP sockets, systemd
# units and Docker containers for PostgreSQL, MySQL, MariaDB, MongoDB and
# SQL Server.
#
# Every statement reaches the server on the client's stdin, never in its
# argument list, so passwords in CREATE USER / ALTER USER never show up in
# `ps`. Admin credentials are found automatically where possible:
#   - native PostgreSQL: the postgres OS user over the local socket (peer auth)
#   - native MySQL/MariaDB: root over the socket (auth_socket / unix_socket)
#   - containers: the root credentials the official images read from their
#     environment, used inside the container so they never leave it
# Otherwise OpsForge asks once per session; passwords are kept in memory only
# and are never printed or logged.

DBS_WAIT="${DBS_WAIT:-30}"

# Selected server (see dbs_select).
DBS_ID='' DBS_ENGINE='' DBS_KIND='' DBS_TARGET='' DBS_PORT='' DBS_BINDS='' DBS_STATE='' DBS_CPORT=''
declare -gA DBS_CRED_U=() DBS_CRED_P=() DBS_CONNECTED=()

# ---------------------------------------------------------------- helpers

dbs_engine_label() {
  case "$1" in
    postgresql) printf 'PostgreSQL';; mysql) printf 'MySQL';; mariadb) printf 'MariaDB';;
    mongodb) printf 'MongoDB';; mssql) printf 'SQL Server';; *) printf '%s' "$1";;
  esac
}

dbs_default_port() {
  case "$1" in postgresql) echo 5432;; mysql|mariadb) echo 3306;; mongodb) echo 27017;; mssql) echo 1433;; esac
}

dbs_is_mysql() { [[ "$1" == mysql || "$1" == mariadb ]]; }

dbs_is_loopback() { [[ "$1" == 127.* || "$1" == ::1 || "$1" == localhost || "$1" == ::ffff:127.* ]]; }

# Names OpsForge creates: letters, digits, _ and -, starting with a letter or _.
dbs_valid_name() { [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_-]{0,62}$ ]]; }

dbs_valid_host_pattern() { [[ "$1" =~ ^[A-Za-z0-9.%:_-]{1,255}$ ]]; }

# Engine-quoted identifier and string literal for the selected engine.
dbs_qi() {
  local s="$1"
  # shellcheck disable=SC2016  # literal backticks
  case "$DBS_ENGINE" in
    postgresql) printf '"%s"' "${s//\"/\"\"}";;
    mysql|mariadb) printf '`%s`' "${s//\`/\`\`}";;
    mssql) printf '[%s]' "${s//]/]]}";;
  esac
}
dbs_ql() {
  local s="$1"
  case "$DBS_ENGINE" in
    mysql|mariadb) s="${s//\\/\\\\}"; printf "'%s'" "${s//\'/\'\'}";;
    mssql) printf "N'%s'" "${s//\'/\'\'}";;
    *) printf "'%s'" "${s//\'/\'\'}";;
  esac
}
# JavaScript string literal (for mongosh).
dbs_js() { jq -Rn --arg v "$1" '$v'; }

# Print TSV rows (first row is the header) as aligned columns.
dbs_table() {
  awk -F '\t' '
    { rows[NR] = $0; n = split($0, f, "\t"); if (n > cols) cols = n
      for (i = 1; i <= n; i++) if (length(f[i]) > w[i]) w[i] = length(f[i]) }
    END { for (r = 1; r <= NR; r++) { n = split(rows[r], f, "\t"); line = ""
            for (i = 1; i <= n; i++) line = line (i < n ? sprintf("%-" w[i] + 2 "s", f[i]) : f[i])
            print line } }'
}

dbs_pager() { if [[ -t 1 ]] && command -v gum >/dev/null 2>&1; then gum pager; else cat; fi; }

# Run a command as another OS user (root uses runuser, others sudo).
dbs_as_user() {
  local user="$1"; shift
  if ((EUID == 0)) && command -v runuser >/dev/null 2>&1; then (cd / && runuser -u "$user" -- "$@")
  else (cd / || exit; sudo -u "$user" -- "$@"); fi
}

dbs_has_docker() { declare -F docker_cli >/dev/null && command -v docker >/dev/null 2>&1; }

# ---------------------------------------------------------------- detection

# Listening TCP sockets as "pid|process|address|port".
dbs_listeners() {
  if command -v ss >/dev/null 2>&1; then
    opsforge_sudo ss -ltnpH 2>/dev/null | awk '{
      local_addr = $4; i = match(local_addr, /:[0-9]+$/); if (!i) next
      addr = substr(local_addr, 1, i - 1); port = substr(local_addr, i + 1)
      gsub(/^\[|\]$/, "", addr); sub(/%.*/, "", addr); if (addr == "*") addr = "0.0.0.0"
      proc = ""; pid = ""
      if (match($0, /\("[^"]+"/)) proc = substr($0, RSTART + 2, RLENGTH - 3)
      if (match($0, /pid=[0-9]+/)) pid = substr($0, RSTART + 4, RLENGTH - 4)
      print pid "|" proc "|" addr "|" port }'
  else
    dbs_listeners_proc
  fi
}

# Fallback without ss: join /proc/net/tcp* listening sockets to process fds.
dbs_listeners_proc() {
  local net="${DBS_PROC:-/proc}"
  { cat "$net/net/tcp" "$net/net/tcp6" 2>/dev/null | awk '$4 == "0A" { print "S", $2, $10 }'
    opsforge_sudo find "$net" -maxdepth 3 -path "$net/[0-9]*/fd/*" -lname 'socket:*' -printf '%p %l\n' 2>/dev/null |
      awk '{ split($1, p, "/"); gsub(/[^0-9]/, "", $2); print "F", p[length(p) - 2], $2 }'
  } | awk -v net="$net" '
    function hex(h,   i, n) { n = 0; h = toupper(h)
      for (i = 1; i <= length(h); i++) n = n * 16 + index("0123456789ABCDEF", substr(h, i, 1)) - 1
      return n }
    function v4(h) { return hex(substr(h,7,2)) "." hex(substr(h,5,2)) "." hex(substr(h,3,2)) "." hex(substr(h,1,2)) }
    function addr(h) {
      if (length(h) == 8) return v4(h)
      if (h == "00000000000000000000000000000000") return "::"
      if (h == "00000000000000000000000001000000") return "::1"
      if (substr(h, 1, 24) == "0000000000000000FFFF0000") return "::ffff:" v4(substr(h, 25, 8))
      return h }
    $1 == "S" { split($2, a, ":"); sock[$3] = addr(a[1]) "|" hex(a[2]) }
    $1 == "F" { owner[$3] = $2 }
    END { for (s in sock) if (s in owner) { pid = owner[s]; comm = ""
            getline comm < (net "/" pid "/comm"); close(net "/" pid "/comm")
            print pid "|" comm "|" sock[s] } }'
}

dbs_engine_for_process() {
  case "$1" in
    postgres|postmaster) echo postgresql;;
    mariadbd) echo mariadb;;
    mysqld) if mysqld --version 2>/dev/null | grep -qi mariadb; then echo mariadb; else echo mysql; fi;;
    mongod) echo mongodb;;
    sqlservr) echo mssql;;
    *) return 1;;
  esac
}

dbs_engine_for_unit() {
  case "$1" in
    postgresql*) echo postgresql;; mariadb*) echo mariadb;; mysql*) echo mysql;;
    mongod*) echo mongodb;; mssql-server*) echo mssql;; *) return 1;;
  esac
}

dbs_engine_for_image() {
  local repo="${1%%@*}"; repo="${repo%:*}"; repo="${repo##*/}"
  case "$repo" in
    postgres|postgresql|postgis|timescaledb*|pgvector) echo postgresql;;
    mysql|mysql-server|percona-server|percona) echo mysql;;
    mariadb) echo mariadb;;
    mongo|mongodb|mongodb-community-server) echo mongodb;;
    server|mssql-server*|azure-sql-edge) [[ "$1" == *mssql* || "$1" == *azure-sql-edge* ]] && echo mssql || return 1;;
    *) return 1;;
  esac
}

# The systemd unit a process belongs to, from its cgroup.
dbs_unit_for_pid() {
  local net="${DBS_PROC:-/proc}"
  grep -o '[^/]*\.service' "$net/$1/cgroup" 2>/dev/null | tail -n 1
}

dbs_systemd_units() {
  command -v systemctl >/dev/null 2>&1 || return 0
  { systemctl list-units --all --type=service --no-legend --plain --no-pager 2>/dev/null | awk '{print $1}'
    # Aliases (mysql.service -> mariadb.service) are the same server.
    systemctl list-unit-files --type=service --no-legend --no-pager 2>/dev/null | awk '$2 != "alias" {print $1}'; } |
    grep -E '^(postgresql(@.+)?|mysql|mysqld|mariadb|mongod|mongodb|mssql-server)\.service$' | grep -v '@\.service$' | sort -u
}

dbs_unit_active() { [[ "$(systemctl is-active -- "$1" 2>/dev/null)" == active ]]; }

# Native servers, one line each: engine|native|target|port|binds|state|port
dbs_detect_native() {
  local -A seen_pid=() pid_engine=() pid_proc=() pid_ports=() seen_unit=() unitless_engine=()
  local pid proc addr port engine
  while IFS='|' read -r pid proc addr port; do
    [[ -n "$pid" ]] || continue
    engine="$(dbs_engine_for_process "$proc")" || continue
    seen_pid[$pid]=1; pid_engine[$pid]="$engine"; pid_proc[$pid]="$proc"
    pid_ports[$pid]+="$port $addr"$'\n'
  done < <(dbs_listeners)
  for pid in "${!seen_pid[@]}"; do
    engine="${pid_engine[$pid]}"
    local def ports chosen binds unit target
    def="$(dbs_default_port "$engine")"
    ports="$(printf '%s' "${pid_ports[$pid]}" | awk 'NF {print $1}' | sort -un)"
    # Prefer the engine's standard port (MySQL also listens on 33060 for X protocol).
    if grep -qx "$def" <<<"$ports"; then chosen="$def"
    else chosen="$(grep -vx 33060 <<<"$ports" | head -n 1)"; chosen="${chosen:-$(head -n 1 <<<"$ports")}"; fi
    binds="$(printf '%s' "${pid_ports[$pid]}" | awk -v p="$chosen" '$1 == p {print $2}' | sort -u | paste -sd , -)"
    unit="$(dbs_unit_for_pid "$pid")"
    target="${unit:-${pid_proc[$pid]}}"
    if [[ -n "$unit" ]]; then seen_unit[$unit]=1; else unitless_engine[$engine]=1; fi
    printf '%s|native|%s|%s|%s|running|%s\n' "$engine" "$target" "$chosen" "$binds" "$chosen"
  done
  local units=() u has_instances=0
  mapfile -t units < <(dbs_systemd_units)
  for u in "${units[@]}"; do [[ "$u" == postgresql@* ]] && has_instances=1; done
  for u in "${units[@]}"; do
    [[ -z "${seen_unit[$u]:-}" ]] || continue
    # Debian's postgresql.service only starts the postgresql@VER-main instances.
    [[ "$u" == postgresql.service && "$has_instances" == 1 ]] && continue
    engine="$(dbs_engine_for_unit "$u")" || continue
    # A running server outside systemd's view (e.g. started by hand) is already listed.
    [[ -z "${unitless_engine[$engine]:-}" ]] || continue
    local state=stopped; dbs_unit_active "$u" && state=running
    [[ "$state" == running && "$u" == postgresql.service ]] && continue
    printf '%s|native|%s|%s||%s|%s\n' "$engine" "$u" "$(dbs_default_port "$engine")" "$state" "$(dbs_default_port "$engine")"
  done
}

# Containers, one line each: engine|docker|name|host port|host binds|state|container port
dbs_detect_docker() {
  dbs_has_docker || return 0
  docker_daemon_running || return 0
  local name image state engine cport info
  while IFS='|' read -r name image state; do
    [[ -n "$name" ]] || continue
    engine="$(dbs_engine_for_image "$image")" || continue
    cport="$(dbs_default_port "$engine")"
    info="$(docker_cli inspect --format '{{.HostConfig.NetworkMode}}|{{json .HostConfig.PortBindings}}' "$name" 2>/dev/null)" || continue
    local mode="${info%%|*}" bindings="${info#*|}" hport binds
    if [[ "$mode" == host ]]; then hport="$cport"; binds='host'
    else
      hport="$(jq -r --arg p "$cport/tcp" '(.[$p] // [])[0].HostPort // ""' <<<"$bindings" 2>/dev/null)"
      binds="$(jq -r --arg p "$cport/tcp" '(.[$p] // []) | map(if (.HostIp // "") == "" then "0.0.0.0" else .HostIp end) | unique | join(",")' <<<"$bindings" 2>/dev/null)"
    fi
    printf '%s|docker|%s|%s|%s|%s|%s\n' "$engine" "$name" "$hport" "$binds" "$state" "$cport"
  done < <(docker_cli ps -a --format '{{.Names}}|{{.Image}}|{{.State}}' 2>/dev/null)
}

dbs_detect() { { dbs_detect_native; dbs_detect_docker; } | sort -t '|' -k2,2 -k1,1 -k3,3; }

# Make a detected line the selected server.
dbs_select() {
  IFS='|' read -r DBS_ENGINE DBS_KIND DBS_TARGET DBS_PORT DBS_BINDS DBS_STATE DBS_CPORT <<<"$1"
  DBS_ID="$DBS_KIND:$DBS_TARGET"
}

dbs_where_of() {
  if [[ "$1" == docker ]]; then printf 'container %s' "$2"
  elif [[ "$2" == *.service ]]; then printf 'service %s' "$2"
  else printf 'process %s' "$2"; fi
}
dbs_where() { dbs_where_of "$DBS_KIND" "$DBS_TARGET"; }

dbs_label() {
  local engine kind target port binds state cport
  IFS='|' read -r engine kind target port binds state cport <<<"$1"
  printf '%s · %s · port %s · %s' "$(dbs_engine_label "$engine")" "$(dbs_where_of "$kind" "$target")" "${port:-not published}" "$state"
}

# ---------------------------------------------------------------- SQL runner

# Shell run inside a container. stdin starts with two lines, user and password
# (both empty to use the image's own root credentials), then the statements.
dbs_container_script() {
  # shellcheck disable=SC2016  # expanded by the container's shell
  local tab='"$(printf "\t")"'
  case "$DBS_ENGINE" in
    postgresql) cat <<SH
IFS= read -r U; IFS= read -r P
if [ -n "\$U" ]; then export PGPASSWORD="\$P"; set -- -h 127.0.0.1 -U "\$U" -d "\$1"
else set -- -U "\${POSTGRES_USER:-postgres}" -d "\$1"; fi
exec psql -X -q -A -t -F $tab -v ON_ERROR_STOP=1 "\$@"
SH
    ;;
    mysql|mariadb) cat <<'SH'
IFS= read -r U; IFS= read -r P
if [ -z "$U" ]; then
  U=root; P="${MARIADB_ROOT_PASSWORD:-${MYSQL_ROOT_PASSWORD:-}}"
  for f in "${MARIADB_ROOT_PASSWORD_FILE:-}" "${MYSQL_ROOT_PASSWORD_FILE:-}"; do
    if [ -z "$P" ] && [ -n "$f" ] && [ -r "$f" ]; then P="$(cat "$f")"; fi
  done
fi
C="$(command -v mariadb || command -v mysql)"
if [ -n "$1" ]; then set -- "$1"; else set --; fi
MYSQL_PWD="$P" exec "$C" -N -B -u "$U" "$@"
SH
    ;;
    mongodb) cat <<'SH'
IFS= read -r U; IFS= read -r P
if [ -z "$U" ]; then U="${MONGO_INITDB_ROOT_USERNAME:-}"; P="${MONGO_INITDB_ROOT_PASSWORD:-}"; fi
export OPF_U="$U" OPF_P="$P" OPF_URI="mongodb://127.0.0.1:$2/?directConnection=true"
exec mongosh --quiet --nodb --eval "$3"
SH
    ;;
    mssql) cat <<SH
IFS= read -r U; IFS= read -r P
if [ -z "\$U" ]; then U=sa; P="\${MSSQL_SA_PASSWORD:-\${SA_PASSWORD:-}}"; fi
for C in /opt/mssql-tools18/bin/sqlcmd /opt/mssql-tools/bin/sqlcmd sqlcmd; do [ -x "\$C" ] && break; done
SQLCMDPASSWORD="\$P" exec "\$C" -S 127.0.0.1 -U "\$U" -C -b -h -1 -W -s $tab -d "\${1:-master}"
SH
    ;;
  esac
}

# mongosh bootstrap: connect, authenticate from the environment, then run the
# script read from stdin (load applies mongosh's await rewriting) with `adm` (the admin database) and `conn` in scope.
DBS_MONGO_BOOT='const conn = new Mongo(process.env.OPF_URI); const adm = conn.getDB("admin");
if (process.env.OPF_U) { adm.auth(process.env.OPF_U, process.env.OPF_P); }
const out = (...a) => print(a.map(v => (v === undefined || v === null) ? "" : String(v)).join("\t"));
load("/dev/stdin"); undefined'

# Run statements from stdin on the selected server, in database $1 (optional).
# Rows come out tab-separated, without headers.
dbs_sql() {
  local db="${1:-}" u="${DBS_CRED_U[$DBS_ID]:-}" p="${DBS_CRED_P[$DBS_ID]:-}"
  if [[ "$DBS_KIND" == docker ]]; then
    local script; script="$(dbs_container_script)"
    case "$DBS_ENGINE" in
      mongodb) { printf '%s\n%s\n' "$u" "$p"; cat; } | docker_cli exec -i "$DBS_TARGET" sh -c "$script" sh "$db" "$DBS_CPORT" "$DBS_MONGO_BOOT";;
      postgresql) { printf '%s\n%s\n' "$u" "$p"; cat; } | docker_cli exec -i "$DBS_TARGET" sh -c "$script" sh "${db:-postgres}";;
      mssql) { printf '%s\n%s\nSET NOCOUNT ON;\n' "$u" "$p"; cat; } | docker_cli exec -i "$DBS_TARGET" sh -c "$script" sh "$db";;
      *) { printf '%s\n%s\n' "$u" "$p"; cat; } | docker_cli exec -i "$DBS_TARGET" sh -c "$script" sh "$db";;
    esac
    return
  fi
  case "$DBS_ENGINE" in
    postgresql) dbs_native_pg "$db" "$u" "$p";;
    mysql|mariadb) dbs_native_mysql "$db" "$u" "$p";;
    mongodb) OPF_U="$u" OPF_P="$p" OPF_URI="mongodb://127.0.0.1:$DBS_PORT/?directConnection=true" mongosh --quiet --nodb --eval "$DBS_MONGO_BOOT";;
    mssql)
      local c; for c in /opt/mssql-tools18/bin/sqlcmd /opt/mssql-tools/bin/sqlcmd sqlcmd; do command -v "$c" >/dev/null 2>&1 && break; done
      { printf 'SET NOCOUNT ON;\n'; cat; } | SQLCMDPASSWORD="$p" "$c" -S "127.0.0.1,$DBS_PORT" -U "${u:-sa}" -C -b -h -1 -W -s $'\t' -d "${db:-master}";;
  esac
}

dbs_native_pg() {
  local db="${1:-postgres}" u="$2" p="$3" rc=0
  local args=(-X -q -A -t -F $'\t' -v ON_ERROR_STOP=1 -p "$DBS_PORT" -d "$db")
  if [[ -z "$u" ]]; then dbs_as_user postgres psql "${args[@]}"; return; fi
  local dir; dir="$(mktemp -d)"; chmod 700 "$dir"
  local esc="${p//\\/\\\\}"; esc="${esc//:/\\:}"
  printf '127.0.0.1:%s:*:%s:%s\n' "$DBS_PORT" "${u//:/\\:}" "$esc" > "$dir/pgpass"; chmod 600 "$dir/pgpass"
  PGPASSFILE="$dir/pgpass" psql -w -h 127.0.0.1 -U "$u" "${args[@]}" || rc=$?
  rm -rf -- "$dir"; return "$rc"
}

dbs_native_mysql() {
  local db="$1" u="$2" p="$3" rc=0 c
  c="$(command -v mariadb || command -v mysql)" || { ui_error 'The mysql client is not installed.'; return 127; }
  if [[ -z "$u" ]]; then opsforge_sudo "$c" -N -B ${db:+"$db"}; return; fi
  local dir; dir="$(mktemp -d)"; chmod 700 "$dir"
  local esc="${p//\\/\\\\}"; esc="${esc//\"/\\\"}"
  printf '[client]\nuser="%s"\npassword="%s"\n' "${u//\"/\\\"}" "$esc" > "$dir/my.cnf"; chmod 600 "$dir/my.cnf"
  "$c" --defaults-extra-file="$dir/my.cnf" -N -B -h 127.0.0.1 -P "$DBS_PORT" ${db:+"$db"} || rc=$?
  rm -rf -- "$dir"; return "$rc"
}

# Run statements given as arguments (no secrets in them, but still sent on stdin).
dbs_q() { local db=''; if [[ "$1" == --db ]]; then db="$2"; shift 2; fi; printf '%s\n' "$@" | dbs_sql "$db"; }

dbs_probe() {
  case "$DBS_ENGINE" in
    mongodb) dbs_q 'out(adm.runCommand({listDatabases: 1, nameOnly: true}).ok)';;
    *) dbs_q 'SELECT 1;';;
  esac
}

# ---------------------------------------------------------------- credentials

dbs_admin_default_user() {
  case "$DBS_ENGINE" in postgresql) echo postgres;; mysql|mariadb) echo root;; mssql) echo sa;; mongodb) echo admin;; esac
}

# Saved OpsForge connections for this engine and port whose password variable is set.
dbs_saved_connections() {
  local f engine port envvar
  [[ -n "${db_dir:-}" && -d "$db_dir" ]] || return 0
  while IFS= read -r f; do
    engine="$(yq -r '.engine' < "$f")"; port="$(yq -r '.port' < "$f")"; envvar="$(yq -r '.password_env' < "$f")"
    [[ "$engine" == "$DBS_ENGINE" || ( "$engine" =~ ^(mysql|mariadb)$ && "$DBS_ENGINE" =~ ^(mysql|mariadb)$ ) ]] || continue
    [[ "$port" == "$DBS_PORT" && -n "${!envvar:-}" ]] || continue
    basename "$f" .yml
  done < <(find "$db_dir" -maxdepth 1 -name '*.yml' 2>/dev/null | sort)
}

# Connect once per session: try automatic credentials, then saved
# connections, then ask. Returns 0 when a test query succeeds.
dbs_connect() {
  [[ "${DBS_CONNECTED[$DBS_ID]:-}" == 1 ]] && return 0
  if [[ "$DBS_STATE" != running ]]; then ui_error "$(dbs_engine_label "$DBS_ENGINE") is not running. Start it first."; return 1; fi
  local err; err="$(mktemp)"
  if [[ "$DBS_ENGINE" != mssql || "$DBS_KIND" == docker ]] && dbs_probe >/dev/null 2>"$err"; then
    DBS_CONNECTED[$DBS_ID]=1; rm -f -- "$err"; return 0
  fi
  [[ "$DBS_ENGINE" == mssql && "$DBS_KIND" == native ]] || ui_info "OpsForge could not sign in automatically: $(head -n 1 "$err")" >&2
  local saved=() choice u p tries
  mapfile -t saved < <(dbs_saved_connections)
  for ((tries = 0; tries < 3; tries++)); do
    if ((${#saved[@]})) && ((tries == 0)); then
      choice="$(ui_choose 'Sign in with' "${saved[@]/#/Saved connection: }" 'Enter an admin user and password')" || { rm -f -- "$err"; return "$UI_BACK"; }
    else choice='Enter an admin user and password'; fi
    if [[ "$choice" == 'Saved connection: '* ]]; then
      local f="$db_dir/${choice#Saved connection: }.yml" envvar
      u="$(yq -r '.username' < "$f")"; envvar="$(yq -r '.password_env' < "$f")"; p="${!envvar:-}"
    else
      u="$(ui_input 'Admin user' "$(dbs_admin_default_user)")" || { rm -f -- "$err"; return "$UI_BACK"; }
      [[ -n "$u" && "$u" != *$'\n'* ]] || continue
      p="$(ui_password 'Password')" || { rm -f -- "$err"; return "$UI_BACK"; }
    fi
    DBS_CRED_U[$DBS_ID]="$u"; DBS_CRED_P[$DBS_ID]="$p"
    if dbs_probe >/dev/null 2>"$err"; then DBS_CONNECTED[$DBS_ID]=1; rm -f -- "$err"; ui_success "Signed in as $u." >&2; return 0; fi
    ui_error "Sign-in failed: $(grep -v '^$' "$err" | head -n 1)"
    unset 'DBS_CRED_U[$DBS_ID]' 'DBS_CRED_P[$DBS_ID]'
  done
  rm -f -- "$err"; return 1
}

# The admin user OpsForge is signed in as (so it is never dropped).
dbs_current_user() {
  case "$DBS_ENGINE" in
    postgresql) dbs_q 'SELECT current_user;';;
    mysql|mariadb) dbs_q "SELECT SUBSTRING_INDEX(CURRENT_USER(), '@', 1);";;
    mssql) dbs_q 'SELECT SUSER_SNAME();';;
    mongodb) dbs_q 'const s = adm.runCommand({connectionStatus: 1}).authInfo.authenticatedUsers; out(s.length ? s[0].user : "")';;
  esac
}

dbs_version() {
  case "$DBS_ENGINE" in
    postgresql) dbs_q 'SHOW server_version;';;
    mysql|mariadb) dbs_q 'SELECT VERSION();';;
    mssql) dbs_q "SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(64)) + ' ' + CAST(SERVERPROPERTY('Edition') AS nvarchar(128));";;
    mongodb) dbs_q 'out(adm.runCommand({buildInfo: 1}).version)';;
  esac
}
