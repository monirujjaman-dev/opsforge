# SQL Server native backup adapter

OpsForge uses `sqlcmd` and SQL Server's native `BACKUP DATABASE` command with `COPY_ONLY`, `COMPRESSION`, and `CHECKSUM`.

## Requirements and constraints

- `sqlcmd` must be installed on the OpsForge host.
- The configured `backup_directory` must be an absolute directory that exists and is writable by the OpsForge process.
- The same path must be visible to the SQL Server service and writable by its service account. This currently means a co-located SQL Server host or a deliberately shared filesystem mounted at the same path; a remote SQL Server's private filesystem cannot be read by OpsForge.
- The temporary `.bak` file is uploaded to the configured Restic repository and removed after a successful upload. A failed upload leaves no intentional retained copy; check disk and SQL Server logs after interrupted jobs.
- Native SQL Server restore is not included yet. Restore must be handled separately until the validated restore workflow is released.

Never point the backup directory at a path containing untrusted files. Ensure the SQL Server service account and OpsForge user have only the access they need.
