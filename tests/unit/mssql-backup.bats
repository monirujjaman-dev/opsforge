#!/usr/bin/env bats
setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  source "$ROOT/adapters/databases/mssql/backup.sh"
  TEST_TMP="$(mktemp -d)"
}
teardown() {
  rm -rf "$TEST_TMP"
}
@test "SQL Server backup rejects a relative backup directory" {
  run mssql_backup_database localhost 1433 Sample sa secret relative "$TEST_TMP/sample.bak"
  [ "$status" -eq 2 ]
}
@test "SQL Server backup rejects an output outside the configured directory" {
  run mssql_backup_database localhost 1433 Sample sa secret "$TEST_TMP" /tmp/sample.bak
  [ "$status" -eq 2 ]
}
