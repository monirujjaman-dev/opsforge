#!/usr/bin/env bash

mssql_backup_database() {
  local host="$1" port="$2" database="$3" username="$4" password="$5" backup_directory="$6" output_file="$7"
  local escaped_database escaped_file
  [[ "$backup_directory" == /* && -d "$backup_directory" && -w "$backup_directory" ]] || {
    printf 'SQL Server backup directory must be an existing absolute path writable by OpsForge: %s\n' "$backup_directory" >&2
    return 2
  }
  escaped_database="${database//]/]]}"
  escaped_file="${output_file//\'/\'\'}"
  [[ "$output_file" == "$backup_directory"/* ]] || { printf 'Backup output must be inside the configured backup directory.\n' >&2; return 2; }
  SQLCMDPASSWORD="$password" sqlcmd -S "$host,$port" -U "$username" -d master -b -Q \
    "BACKUP DATABASE [$escaped_database] TO DISK = N'$escaped_file' WITH COPY_ONLY, COMPRESSION, CHECKSUM, INIT, STATS = 5;"
  [[ -s "$output_file" ]] || { printf 'SQL Server did not create a non-empty backup file. Verify the SQL Server service account can write to the configured directory.\n' >&2; return 1; }
}
