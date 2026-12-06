#!/usr/bin/env bash
# SQL Server native restore adapter.
#
# Restores a native .bak (written by mssql_backup_database) into a NEW database
# with RESTORE DATABASE ... WITH CHECKSUM, MOVE. The .bak must sit in a directory
# that the SQL Server service can read (the profile's backup_directory).

# Run a sqlcmd query against master with headers, row counts and padding removed.
# Columns are separated by a tab.
mssql_restore_query() {
  local host="$1" port="$2" username="$3" password="$4" query="$5"
  SQLCMDPASSWORD="$password" sqlcmd -S "$host,$port" -U "$username" -d master -b -h -1 -W -s $'\t' -Q "SET NOCOUNT ON; $query"
}

# Quote a value as a T-SQL N'' string literal.
mssql_restore_literal() { printf "N'%s'" "${1//\'/\'\'}"; }

# Quote a value as a T-SQL [identifier].
mssql_restore_identifier() { printf '[%s]' "${1//]/]]}"; }

# Join a SQL Server directory and a file name using the directory's separator.
mssql_restore_join_path() {
  local dir="$1" name="$2" sep=/
  [[ "$dir" == *\\* ]] && sep=\\
  dir="${dir%/}"; dir="${dir%\\}"
  printf '%s%s%s' "$dir" "$sep" "$name"
}

# Read RESTORE FILELISTONLY rows (LogicalName<TAB>PhysicalName<TAB>Type...) on stdin
# and print the WITH MOVE clauses that place every file under new names for the target.
mssql_restore_move_clauses() {
  local target="$1" data_dir="$2" log_dir="$3"
  local logical type rest file_name data_count=0 log_count=0 other_count=0 clauses=()
  while IFS=$'\t' read -r logical _ type rest; do
    [[ -n "$logical" && -n "$type" ]] || continue
    case "$type" in
      D) data_count=$((data_count + 1))
         if ((data_count == 1)); then file_name="${target}.mdf"; else file_name="${target}_${data_count}.ndf"; fi
         clauses+=("MOVE $(mssql_restore_literal "$logical") TO $(mssql_restore_literal "$(mssql_restore_join_path "$data_dir" "$file_name")")");;
      L) log_count=$((log_count + 1))
         if ((log_count == 1)); then file_name="${target}_log.ldf"; else file_name="${target}_log_${log_count}.ldf"; fi
         clauses+=("MOVE $(mssql_restore_literal "$logical") TO $(mssql_restore_literal "$(mssql_restore_join_path "$log_dir" "$file_name")")");;
      S|F) other_count=$((other_count + 1))
         clauses+=("MOVE $(mssql_restore_literal "$logical") TO $(mssql_restore_literal "$(mssql_restore_join_path "$data_dir" "${target}_fs_${other_count}")")");;
      *) continue;;
    esac
  done
  ((data_count > 0 && log_count > 0)) || { printf 'Backup file list has no data or no log file; refusing to restore.\n' >&2; return 1; }
  local IFS=,
  printf '%s' "${clauses[*]}"
}

# Succeed only if no database named $target exists (return 2 if it does).
mssql_restore_target_absent() {
  local host="$1" port="$2" username="$3" password="$4" target="$5" exists
  exists="$(mssql_restore_query "$host" "$port" "$username" "$password" "SELECT CASE WHEN DB_ID($(mssql_restore_literal "$target")) IS NULL THEN 'absent' ELSE 'present' END;")" || {
    printf 'Could not query SQL Server for existing databases.\n' >&2; return 1
  }
  [[ "$(printf '%s' "$exists" | tr -d '[:space:]')" == absent ]] || {
    printf 'Database %s already exists. OpsForge only restores into a new database.\n' "$target" >&2; return 2
  }
}

mssql_restore_database() {
  local host="$1" port="$2" username="$3" password="$4" backup_directory="$5" backup_file="$6" target="$7"
  local data_dir="${8:-}" log_dir="${9:-}"
  local disk file_list moves defaults state default_data default_log
  [[ "$backup_directory" == /* && -d "$backup_directory" ]] || {
    printf 'SQL Server backup directory must be an existing absolute path: %s\n' "$backup_directory" >&2; return 2
  }
  [[ "$backup_file" == "$backup_directory"/* && "$backup_file" != */../* && -s "$backup_file" ]] || {
    printf 'Backup file must be a non-empty file inside the configured backup directory.\n' >&2; return 2
  }
  [[ "$target" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,62}$ ]] || { printf 'Invalid target database name: %s\n' "$target" >&2; return 2; }
  disk="$(mssql_restore_literal "$backup_file")"

  mssql_restore_target_absent "$host" "$port" "$username" "$password" "$target" || return

  mssql_restore_query "$host" "$port" "$username" "$password" "RESTORE VERIFYONLY FROM DISK = $disk WITH CHECKSUM;" || {
    printf 'RESTORE VERIFYONLY failed. The backup is damaged, or SQL Server cannot read %s (check the service account can read the backup directory).\n' "$backup_file" >&2; return 1
  }

  file_list="$(mssql_restore_query "$host" "$port" "$username" "$password" "RESTORE FILELISTONLY FROM DISK = $disk;")" || {
    printf 'Could not read the backup file list.\n' >&2; return 1
  }

  if [[ -z "$data_dir" || -z "$log_dir" ]]; then
    defaults="$(mssql_restore_query "$host" "$port" "$username" "$password" "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(4000)), CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS nvarchar(4000));")" || {
      printf 'Could not read the SQL Server default data and log paths.\n' >&2; return 1
    }
    IFS=$'\t' read -r default_data default_log <<< "$defaults"
    data_dir="${data_dir:-$default_data}"; log_dir="${log_dir:-$default_log}"
  fi
  [[ -n "$data_dir" && -n "$log_dir" && "$data_dir" != NULL && "$log_dir" != NULL ]] || {
    printf 'SQL Server data/log directories are unknown. Set restore_data_directory and restore_log_directory in the database profile.\n' >&2; return 1
  }

  moves="$(printf '%s\n' "$file_list" | mssql_restore_move_clauses "$target" "$data_dir" "$log_dir")" || return 1

  mssql_restore_query "$host" "$port" "$username" "$password" \
    "RESTORE DATABASE $(mssql_restore_identifier "$target") FROM DISK = $disk WITH CHECKSUM, RECOVERY, STATS = 10, $moves;" || {
    printf 'RESTORE DATABASE failed. Inspect the SQL Server error log; a partially restored %s may need to be dropped manually.\n' "$target" >&2; return 1
  }

  state="$(mssql_restore_query "$host" "$port" "$username" "$password" "SELECT state_desc FROM sys.databases WHERE name = $(mssql_restore_literal "$target");")" || return 1
  [[ "$(printf '%s' "$state" | tr -d '[:space:]')" == ONLINE ]] || {
    printf 'Restored database %s is not ONLINE (state: %s).\n' "$target" "${state:-unknown}" >&2; return 1
  }
}
