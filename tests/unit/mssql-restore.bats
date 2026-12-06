#!/usr/bin/env bats
# SQL Server restore: adapter and Restic snapshot staging, with stubbed sqlcmd, restic and yq.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" OPFORGE_CONFIG_DIR="$TEST_TMP/config" OPFORGE_DATA_DIR="$TEST_TMP/data" OPFORGE_LOG_DIR="$TEST_TMP/log"
  mkdir -p "$OPFORGE_CONFIG_DIR" "$OPFORGE_DATA_DIR" "$OPFORGE_LOG_DIR" "$TEST_TMP/bin" "$TEST_TMP/backups"
  export SQLCMD_LOG="$TEST_TMP/sqlcmd.log" STUB_EXISTS=absent STUB_VERIFY_RC=0 STUB_RESTORE_RC=0 STUB_STATE=ONLINE
  export STUB_FILELIST=$'Sample\t/var/opt/mssql/data/Sample.mdf\tD\tPRIMARY\nSample_log\t/var/opt/mssql/data/Sample_log.ldf\tL\tNULL'

  cat > "$TEST_TMP/bin/sqlcmd" <<'STUB'
#!/usr/bin/env bash
all_args="$*"; query=""
while (($#)); do [[ "$1" == -Q ]] && { query="$2"; shift; }; shift; done
printf 'PASSWORD=%s\nARGS=%s\nQUERY=%s\n' "$SQLCMDPASSWORD" "$all_args" "$query" >> "$SQLCMD_LOG"
case "$query" in
  *DB_ID*) printf '%s\n' "$STUB_EXISTS";;
  *VERIFYONLY*) exit "$STUB_VERIFY_RC";;
  *FILELISTONLY*) printf '%s\n' "$STUB_FILELIST";;
  *SERVERPROPERTY*) printf '/var/opt/mssql/data/\t/var/opt/mssql/log/\n';;
  *"RESTORE DATABASE"*) exit "$STUB_RESTORE_RC";;
  *state_desc*) printf '%s\n' "$STUB_STATE";;
esac
STUB
  # restic restore SNAP --target DIR: copy the fake snapshot tree into DIR.
  cat > "$TEST_TMP/bin/restic" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == restore ]] || exit 1
[[ "$3" == --target ]] || exit 1
cp -a "$STUB_SNAPSHOT_DIR/." "$4/"
STUB
  # Minimal yq: reads `key: value` lines for expressions like '.key // ""'.
  cat > "$TEST_TMP/bin/yq" <<'STUB'
#!/usr/bin/env bash
key="${2#.}"; key="${key%% *}"
value="$(sed -n "s/^${key}: *//p" "${3:-/dev/stdin}" | head -1)"
printf '%s\n' "$value"
STUB
  chmod +x "$TEST_TMP/bin/"*
  export PATH="$TEST_TMP/bin:$PATH"

  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/adapters/databases/mssql/restore.sh"
  source "$ROOT/modules/backup/backup.sh"

  BAK="$TEST_TMP/backups/sample.bak"
  printf 'fake backup' > "$BAK"
}

teardown() {
  rm -rf "$TEST_TMP"
}

# Build a fake snapshot holding one .bak (as written by a profile run) and its sidecar.
make_snapshot() {
  export STUB_SNAPSHOT_DIR="$TEST_TMP/snapshot"
  local dir="$STUB_SNAPSHOT_DIR/var/opt/mssql/backup"
  mkdir -p "$dir"
  printf 'native backup bytes' > "$dir/opsforge-1.bak"
  (cd "$dir" && sha256sum opsforge-1.bak > opsforge-1.bak.sha256)
}

make_profile() {
  DBFILE="$TEST_TMP/config/sample.yml"
  printf 'engine: mssql\nbackup_directory: %s\n' "${1:-$TEST_TMP/backups}" > "$DBFILE"
}

@test "move clauses rename data and log files for the target database" {
  run mssql_restore_move_clauses Sample_restored /var/opt/mssql/data/ /var/opt/mssql/log <<< "$STUB_FILELIST"
  [ "$status" -eq 0 ]
  [ "$output" = "MOVE N'Sample' TO N'/var/opt/mssql/data/Sample_restored.mdf',MOVE N'Sample_log' TO N'/var/opt/mssql/log/Sample_restored_log.ldf'" ]
}

@test "move clauses number extra data files and keep Windows separators" {
  run mssql_restore_move_clauses T 'D:\Data\' 'E:\Logs' <<< $'a\tx\tD\nb\tx\tD\nc\tx\tL'
  [ "$status" -eq 0 ]
  [ "$output" = "MOVE N'a' TO N'D:\\Data\\T.mdf',MOVE N'b' TO N'D:\\Data\\T_2.ndf',MOVE N'c' TO N'E:\\Logs\\T_log.ldf'" ]
}

@test "move clauses escape quotes in logical names" {
  run mssql_restore_move_clauses T /d /l <<< $'it\'s\tx\tD\nlog\tx\tL'
  [ "$status" -eq 0 ]
  [[ "$output" == *"MOVE N'it''s' TO N'/d/T.mdf'"* ]]
}

@test "move clauses refuse a file list without a log file" {
  run mssql_restore_move_clauses T /d /l <<< $'a\tx\tD'
  [ "$status" -ne 0 ]
}

@test "restore rejects a backup file outside the backup directory" {
  printf 'x' > "$TEST_TMP/elsewhere.bak"
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$TEST_TMP/elsewhere.bak" Sample_restored
  [ "$status" -eq 2 ]
  [ ! -e "$SQLCMD_LOG" ]
}

@test "restore rejects an unsafe target name" {
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$BAK" 'x]; DROP DATABASE master;--'
  [ "$status" -eq 2 ]
  [ ! -e "$SQLCMD_LOG" ]
}

@test "restore refuses to overwrite an existing database" {
  STUB_EXISTS=present
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$BAK" Sample_restored
  [ "$status" -eq 2 ]
  [[ "$output" == *"already exists"* ]]
  [ "$(grep -c 'RESTORE DATABASE' "$SQLCMD_LOG")" -eq 0 ]
}

@test "restore stops when RESTORE VERIFYONLY fails" {
  STUB_VERIFY_RC=1
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$BAK" Sample_restored
  [ "$status" -eq 1 ]
  [ "$(grep -c 'RESTORE DATABASE' "$SQLCMD_LOG")" -eq 0 ]
}

@test "restore runs RESTORE DATABASE with CHECKSUM and MOVE, without REPLACE" {
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$BAK" Sample_restored
  [ "$status" -eq 0 ]
  grep -q "RESTORE DATABASE \[Sample_restored\] FROM DISK = N'$BAK' WITH CHECKSUM, RECOVERY" "$SQLCMD_LOG"
  grep -q "MOVE N'Sample_log' TO N'/var/opt/mssql/log/Sample_restored_log.ldf'" "$SQLCMD_LOG"
  [ "$(grep -c 'REPLACE' "$SQLCMD_LOG")" -eq 0 ]
}

@test "restore passes the password through the environment, not arguments" {
  run mssql_restore_database localhost 1433 sa 's3cret!' "$TEST_TMP/backups" "$BAK" Sample_restored
  [ "$status" -eq 0 ]
  grep -q '^PASSWORD=s3cret!$' "$SQLCMD_LOG"
  [ "$(grep '^ARGS=' "$SQLCMD_LOG" | grep -c 's3cret')" -eq 0 ]
}

@test "restore uses data and log directories from the profile when given" {
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$BAK" Sample_restored /srv/data /srv/log
  [ "$status" -eq 0 ]
  [ "$(grep -c SERVERPROPERTY "$SQLCMD_LOG")" -eq 0 ]
  grep -q "N'/srv/data/Sample_restored.mdf'" "$SQLCMD_LOG"
}

@test "restore fails when the restored database is not ONLINE" {
  STUB_STATE=RECOVERY_PENDING
  run mssql_restore_database localhost 1433 sa secret "$TEST_TMP/backups" "$BAK" Sample_restored
  [ "$status" -eq 1 ]
  [[ "$output" == *"not ONLINE"* ]]
}

@test "snapshot restore stages the .bak in backup_directory and cleans up" {
  make_snapshot; make_profile
  run backup_restore_mssql_snapshot abc123 "$DBFILE" Sample_restored localhost 1433 sa secret
  [ "$status" -eq 0 ]
  grep -q "RESTORE DATABASE \[Sample_restored\] FROM DISK = N'$TEST_TMP/backups/opsforge-restore-" "$SQLCMD_LOG"
  [ -z "$(ls -A "$TEST_TMP/backups" | grep -v '^sample.bak$')" ]
}

@test "snapshot restore refuses a .bak whose checksum does not match" {
  make_snapshot; make_profile
  printf 'tampered' > "$STUB_SNAPSHOT_DIR/var/opt/mssql/backup/opsforge-1.bak"
  run backup_restore_mssql_snapshot abc123 "$DBFILE" Sample_restored localhost 1433 sa secret
  [ "$status" -eq 1 ]
  [[ "$output" == *"Checksum"* ]]
  [ "$(grep -c VERIFYONLY "$SQLCMD_LOG")" -eq 0 ]
  [ -z "$(ls -A "$TEST_TMP/backups" | grep -v '^sample.bak$')" ]
}

@test "snapshot restore rejects a snapshot without a .bak" {
  export STUB_SNAPSHOT_DIR="$TEST_TMP/snapshot"
  mkdir -p "$STUB_SNAPSHOT_DIR/tmp"; printf 'x' > "$STUB_SNAPSHOT_DIR/tmp/opsforge-1.dump"
  make_profile
  run backup_restore_mssql_snapshot abc123 "$DBFILE" Sample_restored localhost 1433 sa secret
  [ "$status" -eq 1 ]
  [[ "$output" == *"exactly one SQL Server .bak"* ]]
}

@test "snapshot restore requires an absolute backup_directory" {
  make_snapshot; make_profile relative/path
  run backup_restore_mssql_snapshot abc123 "$DBFILE" Sample_restored localhost 1433 sa secret
  [ "$status" -eq 2 ]
}

@test "snapshot restore checks the target before downloading the snapshot" {
  make_snapshot; make_profile
  STUB_EXISTS=present
  run backup_restore_mssql_snapshot abc123 "$DBFILE" Sample_restored localhost 1433 sa secret
  [ "$status" -eq 2 ]
  [ -z "$(ls -A "$TEST_TMP/backups" | grep -v '^sample.bak$')" ]
  [ "$(grep -c VERIFYONLY "$SQLCMD_LOG")" -eq 0 ]
}

@test "snapshot restore removes the staged .bak when SQL Server restore fails" {
  make_snapshot; make_profile
  STUB_RESTORE_RC=1
  run backup_restore_mssql_snapshot abc123 "$DBFILE" Sample_restored localhost 1433 sa secret
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "$TEST_TMP/backups" | grep -v '^sample.bak$')" ]
}
