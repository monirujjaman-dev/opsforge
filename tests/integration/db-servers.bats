#!/usr/bin/env bats
# Installed database servers against real engines in Docker.
#
#   OPSFORGE_IT_DOCKER=1 bats tests/integration/db-servers.bats
#
# Starts disposable PostgreSQL, MySQL, MariaDB, MongoDB and SQL Server
# containers (names opf-it-*), removes them afterwards, and drives the same
# functions the console menus call. Gum is a stub that answers from $ANSWERS;
# an answer starting with ~ picks the first option containing the rest.
# Set OPSFORGE_IT_ENGINES to a subset, e.g. "postgresql mysql".

IT_ENGINES="${OPSFORGE_IT_ENGINES:-postgresql mysql mariadb mongodb mssql}"
ADMIN_PW="Adm1n_pw:x#z%"  # the mysql image entrypoint does not escape quotes or backslashes
APP_PW="App'p@ss\"w\\0rd:9"

it_docker() { if docker info >/dev/null 2>&1; then docker "$@"; else sudo docker "$@"; fi; }

setup_file() {
  [[ "${OPSFORGE_IT_DOCKER:-0}" == 1 ]] || return 0
  local e
  for e in $IT_ENGINES; do
    it_docker rm -f "opf-it-$e" >/dev/null 2>&1 || true
    case "$e" in
      postgresql) it_docker run -d --name opf-it-postgresql -e POSTGRES_PASSWORD="$ADMIN_PW" -p 127.0.0.1:25432:5432 postgres:16 >/dev/null;;
      mysql) it_docker run -d --name opf-it-mysql -e MYSQL_ROOT_PASSWORD="$ADMIN_PW" -p 23306:3306 mysql:8.4 >/dev/null;;
      mariadb) it_docker run -d --name opf-it-mariadb -e MARIADB_ROOT_PASSWORD="$ADMIN_PW" mariadb:11 >/dev/null;;
      mongodb) it_docker run -d --name opf-it-mongodb -e MONGO_INITDB_ROOT_USERNAME=admin -e MONGO_INITDB_ROOT_PASSWORD="$ADMIN_PW" -p 127.0.0.1:27018:27017 mongo:7 >/dev/null;;
      mssql) it_docker run -d --name opf-it-mssql -e ACCEPT_EULA=Y -e MSSQL_SA_PASSWORD='Str0ng!Adm1n' -p 21433:1433 mcr.microsoft.com/mssql/server:2022-latest >/dev/null;;
    esac
  done
}

teardown_file() {
  [[ "${OPSFORGE_IT_DOCKER:-0}" == 1 ]] || return 0
  local e; for e in $IT_ENGINES; do it_docker rm -f "opf-it-$e" >/dev/null 2>&1 || true; done
}

setup() {
  [[ "${OPSFORGE_IT_DOCKER:-0}" == 1 ]] || skip 'set OPSFORGE_IT_DOCKER=1 to run against real engines'
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" NO_COLOR=1 ANSWERS="$TEST_TMP/answers" CALLS="$TEST_TMP/docker-args.log"
  export OPFORGE_LOG_DIR="$TEST_TMP/log" OPFORGE_DATA_DIR="$TEST_TMP/data" OPFORGE_CONFIG_DIR="$TEST_TMP/config"
  mkdir -p "$TEST_TMP/bin" "$OPFORGE_LOG_DIR" "$OPFORGE_DATA_DIR/state" "$OPFORGE_CONFIG_DIR/databases" "$OPFORGE_CONFIG_DIR/secrets"
  : > "$ANSWERS"
  cat > "$TEST_TMP/bin/gum" <<'GUM'
#!/usr/bin/env bash
case "$1" in
  style) printf '%s\n' "${@: -1}";;
  pager) cat;;
  choose|input|confirm)
    a="$(head -n1 "$ANSWERS")"; sed -i 1d "$ANSWERS"
    [[ "$a" == ESC ]] && exit 1
    if [[ "$1" == confirm ]]; then [[ "$a" == yes ]]; exit; fi
    if [[ "$1" == choose && "$a" == '~'* ]]; then
      shift; while [[ "$1" == --* ]]; do shift 2; done
      for o in "$@"; do [[ "$o" == *"${a#\~}"* ]] && { printf '%s\n' "$o"; exit 0; }; done
      exit 1
    fi
    printf '%s\n' "$a";;
esac
GUM
  chmod +x "$TEST_TMP/bin/gum"
  export PATH="$TEST_TMP/bin:$PATH"
  source "$ROOT/core/common.sh"; source "$ROOT/core/logger.sh"; source "$ROOT/core/executor.sh"; source "$ROOT/ui/ui.sh"
  source "$ROOT/modules/docker/docker.sh"; source "$ROOT/modules/security/security.sh"
  source "$ROOT/modules/database/database.sh"
  ui_pause() { :; }
  # Record every docker argument list, to prove no password is passed as an argument.
  docker_cli() { printf '%s\n' "$*" >> "$CALLS"; if docker info >/dev/null 2>&1; then docker "$@"; else sudo docker "$@"; fi; }
  IFS=$'\n\t'
}

teardown() { [[ -z "${TEST_TMP:-}" ]] || rm -rf "$TEST_TMP"; }

answers() { printf '%s\n' "$@" > "$ANSWERS"; }

# Select the opf-it container for engine $1 and wait until it answers.
use_engine() {
  [[ " $IT_ENGINES " == *" $1 "* ]] || skip "$1 not in OPSFORGE_IT_ENGINES"
  local line i
  line="$(dbs_detect_docker | awk -F '|' -v n="opf-it-$1" '$3 == n')"
  [ -n "$line" ]
  dbs_select "$line"
  for ((i = 0; i < 90; i++)); do dbs_probe >/dev/null 2>&1 && break; sleep 2; done
  # MySQL's entrypoint restarts the server once after initialising.
  sleep 3; for ((i = 0; i < 30; i++)); do dbs_probe >/dev/null 2>&1 && break; sleep 2; done
  dbs_connect
}

# Can $1 sign in with $2? Uses a separate credentials slot.
signs_in() {
  local saved="$DBS_ID" rc=0
  # The postgres image trusts every connection from inside the container, so
  # check the password from the host through the published port.
  if [[ "$DBS_ENGINE" == postgresql ]]; then
    PGPASSWORD="$2" psql -w -h 127.0.0.1 -p "$DBS_PORT" -U "$1" -d postgres -c 'SELECT 1' >/dev/null 2>&1; return
  fi
  DBS_ID="$saved:check"; DBS_CRED_U[$DBS_ID]="$1"; DBS_CRED_P[$DBS_ID]="$2"
  dbs_probe >/dev/null 2>&1 || rc=$?
  unset 'DBS_CRED_U[$DBS_ID]' 'DBS_CRED_P[$DBS_ID]'; DBS_ID="$saved"
  return "$rc"
}

full_cycle() {
  local engine="$1"
  use_engine "$engine"
  [ -n "$(dbs_version)" ]
  run dbs_settings_rows; [ "$status" -eq 0 ]; [ -n "$output" ]
  run dbs_databases_rows; [ "$status" -eq 0 ]; [ -n "$output" ]

  # Create a database, then a user for it with read/write access.
  local create=(itdb)
  case "$engine" in postgresql) create+=('(the admin account)');; mongodb) create+=(app);; esac
  create+=(yes itapp)
  dbs_is_mysql "$engine" && create+=('%')
  create+=('Type a password' "$APP_PW" "$APP_PW" yes 'Read and write' no)
  answers "${create[@]}"
  run dbs_database_create; echo "$output"; [ "$status" -eq 0 ]
  dbs_databases_rows | awk -F '\t' '{print $1}' | grep -qx itdb
  dbs_users_rows | awk -F '\t' '{print $1}' | grep -qx itapp
  signs_in itapp "$APP_PW"
  if signs_in itapp 'wrong-password'; then false; fi

  answers "~itapp"
  run dbs_user_access; echo "$output"; [ "$status" -eq 0 ]; [[ "$output" == *itdb* || "$output" == *db_data* ]]

  # Change the password.
  answers "~itapp" 'Type a password' 'N3w-pass;word' 'N3w-pass;word'
  run dbs_user_password; echo "$output"; [ "$status" -eq 0 ]
  signs_in itapp 'N3w-pass;word'

  # A generated password goes to a private file and is never printed.
  answers 'itgen' ; dbs_is_mysql "$engine" && printf '%s\n' localhost >> "$ANSWERS"
  printf '%s\n' 'Generate a strong password (saved to a private file)' no >> "$ANSWERS"
  run dbs_user_create; echo "$output"; [ "$status" -eq 0 ]
  local f; f="$(dbs_secret_file itgen)"
  [ "$(stat -c %a "$f")" = 600 ]
  [[ "$output" != *"$(cat "$f")"* ]]
  signs_in itgen "$(cat "$f")"

  # Revoke, then delete the users and the database.
  answers "~itapp" itdb yes
  run dbs_revoke; echo "$output"; [ "$status" -eq 0 ]
  answers "~itapp" itapp
  run dbs_user_drop; echo "$output"; [ "$status" -eq 0 ]
  answers "~itgen" itgen
  run dbs_user_drop; [ "$status" -eq 0 ]
  [ -z "$(dbs_users_rows | awk -F '\t' '$1 == "itapp"')" ]
  answers itdb wrong-name
  run dbs_database_drop; [ "$status" -ne 0 ] || [[ "$output" == *'did not match'* ]]
  dbs_databases_rows | awk -F '\t' '{print $1}' | grep -qx itdb
  answers itdb itdb
  run dbs_database_drop; echo "$output"; [ "$status" -eq 0 ]
  [ -z "$(dbs_databases_rows | awk -F '\t' '$1 == "itdb"')" ]

  # The admin account can't be deleted.
  answers "~$(dbs_current_user)"
  run dbs_user_drop; [ "$status" -ne 0 ]; [[ "$output" == *"won't delete"* ]]

  # No password ever appeared in a docker argument list.
  run grep -F -e "$APP_PW" -e 'N3w-pass;word' -e "$ADMIN_PW" -e "$(cat "$f")" "$CALLS"
  [ "$status" -eq 1 ]
}

@test "PostgreSQL: databases, users, grants and passwords" { full_cycle postgresql; }
@test "MySQL: databases, users, grants and passwords" { full_cycle mysql; }
@test "MariaDB: databases, users, grants and passwords" { full_cycle mariadb; }
@test "MongoDB: databases, users, grants and passwords" { full_cycle mongodb; }
@test "SQL Server: databases, users, grants and passwords" { full_cycle mssql; }

@test "sessions are listed and can be ended" {
  use_engine postgresql
  it_docker exec -d opf-it-postgresql psql -U postgres -c 'SELECT pg_sleep(60)'
  local i; for ((i = 0; i < 20; i++)); do dbs_sessions_rows | grep -q pg_sleep && break; sleep 0.5; done
  run dbs_sessions_rows; [[ "$output" == *pg_sleep* ]]
  local pid; pid="$(dbs_sessions_rows | awk -F '\t' '/pg_sleep/ {print $1; exit}')"
  answers "~$pid  " yes
  run dbs_session_kill; echo "$output"; [ "$status" -eq 0 ]
  sleep 1
  [ -z "$(dbs_sessions_rows | grep pg_sleep)" ]
}

@test "MySQL sessions and max connections" {
  use_engine mysql
  it_docker exec -d opf-it-mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot -e "SELECT SLEEP(60)"'
  local i; for ((i = 0; i < 20; i++)); do dbs_sessions_rows | grep -q 'SLEEP' && break; sleep 0.5; done
  local id; id="$(dbs_sessions_rows | awk -F '\t' '/SLEEP/ {print $1; exit}')"
  [ -n "$id" ]
  answers "~$id  " yes
  run dbs_session_kill; [ "$status" -eq 0 ]
  answers 321
  run dbs_set_max_connections; echo "$output"; [ "$status" -eq 0 ]
  [ "$(dbs_q 'SELECT @@max_connections;')" = 321 ]
}

@test "detection reports how containers are published" {
  use_engine postgresql
  dbs_exposure; [ "$DBS_EXPO" = local ]
  if [[ " $IT_ENGINES " == *' mysql '* ]]; then
    dbs_select "$(dbs_detect_docker | awk -F '|' '$3 == "opf-it-mysql"')"; dbs_exposure; [ "$DBS_EXPO" = public ]
  fi
  if [[ " $IT_ENGINES " == *' mariadb '* ]]; then
    dbs_select "$(dbs_detect_docker | awk -F '|' '$3 == "opf-it-mariadb"')"; dbs_exposure; [ "$DBS_EXPO" = unpublished ]
  fi
}
