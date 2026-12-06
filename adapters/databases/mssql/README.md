# SQL Server native backup and restore adapter

OpsForge uses `sqlcmd` and SQL Server's native `BACKUP DATABASE` command with `COPY_ONLY`, `COMPRESSION`, and `CHECKSUM`.

## Requirements and constraints

- `sqlcmd` must be installed on the OpsForge host.
- The configured `backup_directory` must be an absolute directory that exists and is writable by the OpsForge process.
- The same path must be visible to the SQL Server service and writable by its service account. This currently means a co-located SQL Server host or a deliberately shared filesystem mounted at the same path; a remote SQL Server's private filesystem cannot be read by OpsForge.
- The temporary `.bak` file is uploaded to the configured Restic repository and removed after a successful upload. A failed upload leaves no intentional retained copy; check disk and SQL Server logs after interrupted jobs.
- Restore (`restore.sh`) stages the `.bak` from the Restic snapshot in the same `backup_directory`, verifies its SHA-256 and `RESTORE VERIFYONLY ... WITH CHECKSUM`, then runs `RESTORE DATABASE` into a new database with `MOVE` to new file names. It refuses to touch an existing database. Optional profile keys `restore_data_directory` and `restore_log_directory` override the server's default data/log folders.
- The restore login needs `CREATE DATABASE` permission (for example `dbcreator`).

Never point the backup directory at a path containing untrusted files. Ensure the SQL Server service account and OpsForge user have only the access they need.
