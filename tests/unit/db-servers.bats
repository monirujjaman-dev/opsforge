#!/usr/bin/env bats
# Installed database servers: detection, quoting, exposure, firewall and
# config changes. ss, systemctl, ufw, docker and sudo-like calls are stubs;
# the real-engine tests are in tests/integration/db-servers.bats.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" NO_COLOR=1 CALLS="$TEST_TMP/calls.log" ANSWERS="$TEST_TMP/answers"
  export OPFORGE_LOG_DIR="$TEST_TMP/log" OPFORGE_DATA_DIR="$TEST_TMP/data" OPFORGE_CONFIG_DIR="$TEST_TMP/config"
  export SEC_SSHD_CONFIG="$TEST_TMP/sshd_config" SEC_OS_RELEASE="$TEST_TMP/os-release" DBS_ETC="$TEST_TMP/etc" DBS_PROC="$TEST_TMP/proc"
  export SS_FILE="$TEST_TMP/ss.out" UFW_STATE=active UFW_STATUS="$TEST_TMP/ufw.status" UFW_NUMBERED="$TEST_TMP/ufw.numbered" DBS_WAIT=0
  unset SSH_CONNECTION SEC_FW_BACKEND
  mkdir -p "$TEST_TMP/bin" "$OPFORGE_LOG_DIR" "$OPFORGE_DATA_DIR/state" "$OPFORGE_CONFIG_DIR/databases" "$DBS_ETC" "$DBS_PROC/net"
  printf 'ID=ubuntu\nID_LIKE=debian\n' > "$SEC_OS_RELEASE"
  printf 'Port 22\n' > "$SEC_SSHD_CONFIG"
  : > "$ANSWERS"; : > "$CALLS"; : > "$UFW_STATUS"; : > "$UFW_NUMBERED"; : > "$SS_FILE"

  stub() { printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "%s" "$*" >> "$CALLS"\n%s\n' "$1" "$2" > "$TEST_TMP/bin/$1"; chmod +x "$TEST_TMP/bin/$1"; }
  stub gum 'case "$1" in
  style) printf "%s\n" "${@: -1}";;
  pager) cat;;
  choose|input|confirm) a="$(head -n1 "$ANSWERS")"; sed -i 1d "$ANSWERS"
    [[ "$a" == ESC ]] && exit 1
    if [[ "$1" == confirm ]]; then [[ "$a" == yes ]]; exit; fi
    printf "%s\n" "$a";;
esac'
  stub ss 'cat "$SS_FILE"'
  stub sshd 'echo "port 22"'
  stub mysqld 'echo "mysqld  Ver 8.4.3 for Linux on x86_64 (MySQL Community Server - GPL)"'
  stub systemctl 'case "$1" in
  list-units) printf "%s\n" ${UNITS:-};;
  list-unit-files) for u in ${UNITS:-}; do printf "%s enabled enabled\n" "$u"; done;;
  is-active) [[ " ${ACTIVE_UNITS:-} " == *" ${3:-$2} "* ]] && echo active || echo inactive;;
esac'
  stub ufw 'case "$1" in
  status) if [[ "${2:-}" == numbered ]]; then cat "$UFW_NUMBERED"; else echo "Status: $UFW_STATE"; cat "$UFW_STATUS"; fi;;
esac'
  export PATH="$TEST_TMP/bin:$PATH"

  source "$ROOT/core/common.sh"; source "$ROOT/core/logger.sh"; source "$ROOT/core/executor.sh"; source "$ROOT/ui/ui.sh"
  source "$ROOT/modules/docker/docker.sh"; source "$ROOT/modules/security/security.sh"
  source "$ROOT/modules/database/database.sh"
  opsforge_sudo() { "$@"; }
  ui_pause() { :; }
  IFS=$'\n\t'
}

teardown() { rm -rf "$TEST_TMP"; }

answers() { printf '%s\n' "$@" > "$ANSWERS"; }

native() { dbs_select "$1|native|$2|$3|$4|running|$3"; }

# ---------------------------------------------------------------- detection

@test "ss listeners are parsed, including IPv6 and wildcard addresses" {
  cat > "$SS_FILE" <<'SS'
LISTEN 0 244 127.0.0.1:5432 0.0.0.0:* users:(("postgres",pid=101,fd=6))
LISTEN 0 244 [::1]:5432 [::]:* users:(("postgres",pid=101,fd=5))
LISTEN 0 151 *:3306 *:* users:(("mysqld",pid=202,fd=21))
LISTEN 0 70 *:33060 *:* users:(("mysqld",pid=202,fd=19))
LISTEN 0 4096 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=1,fd=3))
SS
  run dbs_listeners
  [[ "$output" == *'101|postgres|127.0.0.1|5432'* ]]
  [[ "$output" == *'101|postgres|::1|5432'* ]]
  [[ "$output" == *'202|mysqld|0.0.0.0|3306'* ]]
}

@test "native servers are grouped per process with their systemd unit" {
  cat > "$SS_FILE" <<'SS'
LISTEN 0 244 127.0.0.1:5432 0.0.0.0:* users:(("postgres",pid=101,fd=6))
LISTEN 0 244 [::1]:5432 [::]:* users:(("postgres",pid=101,fd=5))
LISTEN 0 151 *:3306 *:* users:(("mysqld",pid=202,fd=21))
LISTEN 0 70 127.0.0.1:33060 *:* users:(("mysqld",pid=202,fd=19))
LISTEN 0 4096 0.0.0.0:5433 0.0.0.0:* users:(("docker-proxy",pid=303,fd=4))
SS
  mkdir -p "$DBS_PROC/101" "$DBS_PROC/202"
  echo '0::/system.slice/system-postgresql.slice/postgresql@16-main.service' > "$DBS_PROC/101/cgroup"
  echo '0::/system.slice/mysql.service' > "$DBS_PROC/202/cgroup"
  export UNITS='postgresql.service postgresql@16-main.service mysql.service mongod.service' ACTIVE_UNITS='postgresql.service postgresql@16-main.service mysql.service'
  run dbs_detect_native
  echo "$output"
  [[ "$output" == *'postgresql|native|postgresql@16-main.service|5432|127.0.0.1,::1|running|5432'* ]]
  [[ "$output" == *'mysql|native|mysql.service|3306|0.0.0.0|running|3306'* ]]
  [[ "$output" == *'mongodb|native|mongod.service|27017||stopped|27017'* ]]
  [[ "$output" != *'postgresql|native|postgresql.service'* ]]
  [[ "$output" != *docker-proxy* ]]
}

@test "without ss, listeners come from /proc" {
  rm "$TEST_TMP/bin/ss"
  local p; p="$(command -v ss || true)"; [[ -z "$p" ]] || skip 'ss is installed on this machine'
  printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' > "$DBS_PROC/net/tcp"
  printf '   0: 0100007F:1538 00000000:0000 0A 00000000:00000000 00:00000000 00000000   112        0 4242 1\n' >> "$DBS_PROC/net/tcp"
  printf '   1: 00000000:0CEA 00000000:0000 0A 00000000:00000000 00:00000000 00000000   112        0 4343 1\n' >> "$DBS_PROC/net/tcp"
  printf '  sl  local_address remote_address st\n   0: 00000000000000000000000000000000:6989 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000 999 0 4444 1\n' > "$DBS_PROC/net/tcp6"
  mkdir -p "$DBS_PROC/101/fd" "$DBS_PROC/202/fd" "$DBS_PROC/303/fd"
  ln -s 'socket:[4242]' "$DBS_PROC/101/fd/5"; echo postgres > "$DBS_PROC/101/comm"
  ln -s 'socket:[4343]' "$DBS_PROC/202/fd/7"; echo mysqld > "$DBS_PROC/202/comm"
  ln -s 'socket:[4444]' "$DBS_PROC/303/fd/9"; echo mongod > "$DBS_PROC/303/comm"
  run dbs_listeners
  echo "$output"
  [[ "$output" == *'101|postgres|127.0.0.1|5432'* ]]
  [[ "$output" == *'202|mysqld|0.0.0.0|3306'* ]]
  [[ "$output" == *'303|mongod|::|27017'* ]]
}

@test "engines are recognised from images, processes and units" {
  [ "$(dbs_engine_for_image postgres:16-alpine)" = postgresql ]
  [ "$(dbs_engine_for_image docker.io/bitnami/postgresql:15)" = postgresql ]
  [ "$(dbs_engine_for_image timescale/timescaledb:latest-pg16)" = postgresql ]
  [ "$(dbs_engine_for_image mysql:8.4)" = mysql ]
  [ "$(dbs_engine_for_image mariadb:11)" = mariadb ]
  [ "$(dbs_engine_for_image mongo:7)" = mongodb ]
  [ "$(dbs_engine_for_image mcr.microsoft.com/mssql/server:2022-latest)" = mssql ]
  run dbs_engine_for_image nginx:latest; [ "$status" -ne 0 ]
  run dbs_engine_for_image myorg/server:1; [ "$status" -ne 0 ]
  [ "$(dbs_engine_for_process mariadbd)" = mariadb ]
  [ "$(dbs_engine_for_process sqlservr)" = mssql ]
  [ "$(dbs_engine_for_unit postgresql@16-main.service)" = postgresql ]
  [ "$(dbs_engine_for_unit mongod.service)" = mongodb ]
}

@test "containers are detected with their published ports" {
  docker_cli() {
    case "$1" in
      info) return 0;;
      ps) printf '%s\n' 'pg|postgres:16|running' 'web|nginx:1|running' 'my|mysql:8.4|exited' 'mongo|mongo:7|running' 'hostpg|postgres:15|running';;
      inspect) case "${*: -1}" in
        pg) echo 'bridge|{"5432/tcp":[{"HostIp":"127.0.0.1","HostPort":"5433"}]}';;
        my) echo 'bridge|{"3306/tcp":[{"HostIp":"","HostPort":"3306"}]}';;
        mongo) echo 'bridge|{}';;
        hostpg) echo 'host|{}';;
      esac;;
    esac
  }
  docker() { :; }
  run dbs_detect_docker
  echo "$output"
  [[ "$output" == *'postgresql|docker|pg|5433|127.0.0.1|running|5432'* ]]
  [[ "$output" == *'mysql|docker|my|3306|0.0.0.0|exited|3306'* ]]
  [[ "$output" == *'mongodb|docker|mongo|||running|27017'* ]]
  [[ "$output" == *'postgresql|docker|hostpg|5432|host|running|5432'* ]]
  [[ "$output" != *web* ]]
}

# ---------------------------------------------------------------- quoting

@test "identifiers and strings are quoted for each engine" {
  DBS_ENGINE=postgresql
  [ "$(dbs_qi 'a"b')" = '"a""b"' ]; [ "$(dbs_ql "it's")" = "'it''s'" ]
  DBS_ENGINE=mysql
  [ "$(dbs_qi 'a`b')" = '`a``b`' ]; [ "$(dbs_ql "a'b\\c")" = "'a''b\\\\c'" ]
  DBS_ENGINE=mssql
  [ "$(dbs_qi 'a]b')" = '[a]]b]' ]; [ "$(dbs_ql "it's")" = "N'it''s'" ]
  [ "$(dbs_js 'a"b\c')" = '"a\"b\\c"' ]
}

@test "new names are validated" {
  dbs_valid_name app_db; dbs_valid_name _x; dbs_valid_name my-app
  run dbs_valid_name '1abc'; [ "$status" -ne 0 ]
  run dbs_valid_name "x'; DROP TABLE y; --"; [ "$status" -ne 0 ]
  run dbs_valid_name 'a b'; [ "$status" -ne 0 ]
  dbs_valid_host_pattern '%'; dbs_valid_host_pattern '10.0.%'
  run dbs_valid_host_pattern "x'@y"; [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------- passwords

@test "a typed password is sent on stdin, never as an argument" {
  native postgresql postgresql@16-main.service 5432 127.0.0.1
  DBS_CONNECTED[$DBS_ID]=1
  dbs_sql() { printf '%s\n' "$*" >> "$TEST_TMP/args"; cat >> "$TEST_TMP/stdin"; }
  dbs_current_user() { echo postgres; }
  answers newapp 'Type a password' "s3cret'pass" "s3cret'pass" no
  run dbs_user_create
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qF "CREATE ROLE \"newapp\" LOGIN PASSWORD 's3cret''pass';" "$TEST_TMP/stdin"
  run grep -F s3cret "$TEST_TMP/args" "$CALLS" "$OPFORGE_LOG_DIR/audit.log"
  [ "$status" -eq 1 ]
  [[ "$output" != *s3cret* ]]
}

@test "mismatched or short passwords are refused" {
  native mysql mysql.service 3306 127.0.0.1
  answers 'Type a password' 'longenough1' 'different11'
  run dbs_ask_password app; [ "$status" -ne 0 ]; [[ "$output" == *'did not match'* ]]
  answers 'Type a password' 'short'
  run dbs_ask_password app; [ "$status" -ne 0 ]; [[ "$output" == *'at least 8'* ]]
}

@test "a generated password goes to a private file and is not printed" {
  native mysql mysql.service 3306 127.0.0.1
  answers 'Generate a strong password (saved to a private file)'
  dbs_ask_password app
  [ -n "$DBS_NEW_PASSWORD" ]
  [ "$DBS_NEW_PASSWORD_FILE" = "$OPFORGE_CONFIG_DIR/secrets/db-mysql.service-app.password" ]
  [ "$(stat -c %a "$DBS_NEW_PASSWORD_FILE")" = 600 ]
  [ "$(cat "$DBS_NEW_PASSWORD_FILE")" = "$DBS_NEW_PASSWORD" ]
  [[ "$DBS_NEW_PASSWORD" =~ ^[A-Za-z0-9]{24}$ ]]
}

# ---------------------------------------------------------------- protections

@test "admin and system accounts can't be deleted" {
  dbs_current_user() { echo appadmin; }
  DBS_ENGINE=mysql; dbs_user_protected root localhost; dbs_user_protected mysql.sys localhost
  dbs_user_protected appadmin '%'
  run dbs_user_protected app '%'; [ "$status" -ne 0 ]
  DBS_ENGINE=postgresql; dbs_user_protected postgres ''
  DBS_ENGINE=mssql; dbs_user_protected sa ''; dbs_user_protected '##MS_PolicyTsqlExecutionLogin##' ''
  DBS_ENGINE=mongodb; dbs_user_protected appadmin admin
  run dbs_user_protected appadmin otherdb; [ "$status" -ne 0 ]
}

@test "dropping a database needs its name typed exactly" {
  native postgresql postgresql@16-main.service 5432 127.0.0.1
  DBS_CONNECTED[$DBS_ID]=1
  dbs_databases_rows() { printf 'postgres\t8 MB\npayments\t120 MB\n'; }
  dbs_database_sessions() { echo 2; }
  dbs_sql() { cat >> "$TEST_TMP/stdin"; }
  answers payments Payments
  run dbs_database_drop
  [[ "$output" == *'did not match'* ]]
  [ ! -e "$TEST_TMP/stdin" ]
  answers payments payments
  run dbs_database_drop
  [ "$status" -eq 0 ]
  [[ "$output" == *'2 session(s)'* ]]
  grep -qF 'DROP DATABASE "payments";' "$TEST_TMP/stdin"
}

@test "system databases are not offered for grants or deletion" {
  DBS_ENGINE=mysql
  dbs_databases_rows() { printf 'app\t1 MB\nmysql\t2 MB\nsys\t0 MB\nperformance_schema\t0 MB\n'; }
  answers app
  run dbs_pick_database 'Database'
  [ "$output" != "" ]
  grep -q 'gum choose --header Database app$' "$CALLS" || grep -q 'choose --header Database app' "$CALLS"
  run grep -E 'choose .*(mysql|sys|performance_schema)' "$CALLS"; [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------- grants

@test "grant statements per engine and level" {
  DBS_ENGINE=mysql
  run dbs_grant_sql 'Read only' app '%' shop; [ "$output" = 'GRANT SELECT, SHOW VIEW ON `shop`.* TO '"'app'@'%';" ]
  DBS_ENGINE=postgresql
  run dbs_grant_sql 'Full control (owner)' app '' shop
  [[ "$output" == *'ALTER DATABASE "shop" OWNER TO "app";'* ]]; [[ "$output" == *'\connect "shop"'* ]]
  DBS_ENGINE=mssql
  run dbs_grant_sql 'Read and write' app '' shop
  [[ "$output" == *'USE [shop];'* ]]; [[ "$output" == *'db_datawriter ADD MEMBER [app]'* ]]
  DBS_ENGINE=mongodb
  run dbs_grant_sql 'Full control (owner)' app admin shop
  [ "$output" = 'conn.getDB("admin").grantRolesToUser("app", [{role: "dbOwner", db: "shop"}]);' ]
}

# ---------------------------------------------------------------- exposure

@test "loopback-only servers are local" {
  native postgresql pg.service 5432 '127.0.0.1,::1'
  dbs_exposure; [ "$DBS_EXPO" = local ]
}

@test "public bind with no firewall is public" {
  native postgresql pg.service 5432 '0.0.0.0'
  UFW_STATE=inactive
  dbs_exposure; [ "$DBS_EXPO" = public ]; [[ "$DBS_EXPO_TEXT" == *'no firewall'* ]]
}

@test "the firewall decides between blocked, restricted and public" {
  native mysql mysql.service 3306 '0.0.0.0'
  printf '%s\n' 'To                         Action      From' '--                         ------      ----' \
    '22/tcp                     ALLOW       Anywhere' '80,443/tcp                 ALLOW       Anywhere' > "$UFW_STATUS"
  dbs_exposure; [ "$DBS_EXPO" = blocked ]
  printf '%s\n' '3306/tcp                   ALLOW       10.0.0.0/8                 # OpsForge database' >> "$UFW_STATUS"
  dbs_exposure; [ "$DBS_EXPO" = restricted ]; [[ "$DBS_EXPO_TEXT" == *10.0.0.0/8* ]]
  printf '%s\n' '3000:4000/tcp (v6)         ALLOW       Anywhere (v6)' >> "$UFW_STATUS"
  dbs_exposure; [ "$DBS_EXPO" = public ]
}

@test "published container ports are public whatever the firewall says" {
  dbs_select 'postgresql|docker|pg|5432|0.0.0.0|running|5432'
  dbs_exposure; [ "$DBS_EXPO" = public ]; [[ "$DBS_EXPO_TEXT" == *'Docker bypasses'* ]]
  dbs_select 'postgresql|docker|pg|5432|127.0.0.1|running|5432'
  dbs_exposure; [ "$DBS_EXPO" = local ]
  dbs_select 'postgresql|docker|pg|||running|5432'
  dbs_exposure; [ "$DBS_EXPO" = unpublished ]
}

@test "closing a port deletes its numbered UFW rules from the highest down" {
  printf '%s\n' '[ 1] 22/tcp                     ALLOW IN    Anywhere' '[ 2] 5432/tcp                   ALLOW IN    10.0.0.0/8' \
    '[ 3] 5432                       ALLOW IN    Anywhere' '[ 4] 5433/tcp                   ALLOW IN    Anywhere' '[ 5] 5432/tcp (v6)              ALLOW IN    Anywhere (v6)' > "$UFW_NUMBERED"
  dbs_fw_close 5432
  run grep -o 'ufw --force delete [0-9]*' "$CALLS"
  [ "${lines[0]}" = 'ufw --force delete 5' ]; [ "${lines[1]}" = 'ufw --force delete 3' ]; [ "${lines[2]}" = 'ufw --force delete 2' ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "an SSH port is never closed" {
  run dbs_fw_close 22
  [ "$status" -ne 0 ]; [[ "$output" == *'SSH port 22'* ]]
  run grep 'delete' "$CALLS"; [ "$status" -eq 1 ]
}

@test "remote access from one subnet adds a source-limited rule" {
  dbs_fw_open 5432 10.1.0.0/16
  grep -q 'ufw allow from 10.1.0.0/16 to any port 5432 proto tcp' "$CALLS"
}

@test "MongoDB is not opened while authorization is off" {
  native mongodb mongod.service 27017 127.0.0.1
  DBS_CONNECTED[$DBS_ID]=1
  dbs_q() { echo disabled; }
  run dbs_make_public
  [ "$status" -ne 0 ]; [[ "$output" == *'authorization disabled'* ]]
  run grep -E 'ufw (allow|--force)' "$CALLS"; [ "$status" -eq 1 ]
}

@test "containers get instructions instead of changes" {
  dbs_select 'postgresql|docker|pg|5432|0.0.0.0|running|5432'
  docker_cli() { echo '/srv/app/compose.yml|db|/srv/app'; }
  run dbs_make_local
  [[ "$output" == *'"127.0.0.1:5432:5432"'* ]]; [[ "$output" == *'docker compose up -d db'* ]]
}

# ---------------------------------------------------------------- config changes

@test "MySQL bind-address goes in OpsForge's own option file" {
  mkdir -p "$DBS_ETC/mysql/mysql.conf.d"
  dbs_mycnf_set max_connections 300
  dbs_mycnf_set bind-address 0.0.0.0
  dbs_mycnf_set bind_address 127.0.0.1
  run cat "$DBS_ETC/mysql/mysql.conf.d/zz-opsforge.cnf"
  [[ "$output" == *'[mysqld]'* ]]
  [[ "$output" == *'max_connections = 300'* ]]
  [ "$(grep -c bind "$DBS_ETC/mysql/mysql.conf.d/zz-opsforge.cnf")" -eq 1 ]
  [[ "$output" == *'bind_address = 127.0.0.1'* ]]
}

@test "MariaDB's own config directory is preferred" {
  mkdir -p "$DBS_ETC/mysql/mariadb.conf.d" "$DBS_ETC/mysql/conf.d"
  [ "$(dbs_mycnf_file)" = "$DBS_ETC/mysql/mariadb.conf.d/zz-opsforge.cnf" ]
}

@test "pg_hba.conf gets tagged lines for remote access and loses them for local" {
  native postgresql pg.service 5432 127.0.0.1
  dbs_q() { echo scram-sha-256; }
  printf '%s\n' 'local all postgres peer' 'host all all 127.0.0.1/32 scram-sha-256' > "$TEST_TMP/pg_hba.conf"
  dbs_pg_hba_write "$TEST_TMP/pg_hba.conf" 203.0.113.9 public
  grep -qx 'host all all 203.0.113.9/32 scram-sha-256 # opsforge-remote' "$TEST_TMP/pg_hba.conf"
  dbs_pg_hba_write "$TEST_TMP/pg_hba.conf" '' public
  [ "$(grep -c opsforge-remote "$TEST_TMP/pg_hba.conf")" -eq 2 ]
  grep -q '0.0.0.0/0' "$TEST_TMP/pg_hba.conf"; grep -q '::/0' "$TEST_TMP/pg_hba.conf"
  dbs_pg_hba_write "$TEST_TMP/pg_hba.conf" '' local
  run grep -c opsforge-remote "$TEST_TMP/pg_hba.conf"; [ "$output" = 0 ]
  grep -qx 'local all postgres peer' "$TEST_TMP/pg_hba.conf"
}

@test "a failed restart restores the previous MongoDB config" {
  native mongodb mongod.service 27017 127.0.0.1
  export DBS_MONGOD_CONF="$TEST_TMP/mongod.conf"
  printf 'net:\n  port: 27017\n  bindIp: 127.0.0.1\n' > "$DBS_MONGOD_CONF"
  dbs_restart_service() { echo restart >> "$CALLS"; }
  dbs_verify_bind() { grep -q 'bindIp: 0.0.0.0' "$DBS_MONGOD_CONF" && return 1; return 0; }
  dbs_refresh_binds() { :; }
  run dbs_bind_apply public
  [ "$status" -ne 0 ]; [[ "$output" == *'Restoring the previous settings'* ]]
  grep -q 'bindIp: 127.0.0.1' "$DBS_MONGOD_CONF"
  [ ! -e "$DBS_MONGOD_CONF.opsforge-bak" ]
  [ "$(grep -c restart "$CALLS")" -eq 2 ]
}

@test "a verified change keeps the new MongoDB config" {
  native mongodb mongod.service 27017 127.0.0.1
  export DBS_MONGOD_CONF="$TEST_TMP/mongod.conf"
  printf 'net:\n  port: 27017\n  bindIpAll: true\n' > "$DBS_MONGOD_CONF"
  dbs_restart_service() { :; }; dbs_verify_bind() { :; }
  dbs_bind_apply local
  grep -q '^  bindIp: 127.0.0.1$' "$DBS_MONGOD_CONF"
  [ ! -e "$DBS_MONGOD_CONF.opsforge-bak" ]
}

@test "going local shows connected remote clients first" {
  native postgresql pg.service 5432 0.0.0.0
  DBS_CONNECTED[$DBS_ID]=1
  dbs_sessions_rows() { printf '1\tapp\tshop\t10.0.0.5\tidle\t00:01\t\n2\tapp\tshop\t10.0.0.5\tidle\t00:01\t\n3\tadmin\tpostgres\tlocal\tactive\t00:01\t\n'; }
  answers no
  run dbs_make_local
  [[ "$output" == *'app@10.0.0.5 (2)'* ]]
  [[ "$output" != *admin@* ]]
}

# ---------------------------------------------------------------- registrations

@test "connections can be saved without a password" {
  yq --version 2>/dev/null | grep -q mikefarah || skip "needs mikefarah yq"
  database_write_registration shop postgresql 127.0.0.1 5432 shop app SHOP_PASSWORD ''
  run cat "$OPFORGE_CONFIG_DIR/databases/shop.yml"
  [[ "$output" == *'password_env: SHOP_PASSWORD'* ]]
  [ "$(stat -c %a "$OPFORGE_CONFIG_DIR/databases/shop.yml")" = 600 ]
}

@test "the table helper aligns columns" {
  run dbs_table <<<$'NAME\tSIZE\nshop\t12 MB\nanalytics\t1 GB'
  [ "${lines[0]}" = 'NAME       SIZE' ]
  [ "${lines[2]}" = 'analytics  1 GB' ]
}
