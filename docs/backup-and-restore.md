# Backup and restore operations

## Backup profiles

OpsForge v0.3.0 adds reusable backup profiles under `~/.config/opsforge/backups`. A profile connects one registered database to one registered S3-compatible storage profile and defines a systemd `OnCalendar` schedule and Restic retention policy.

Create a profile from **Backup & restore → Create backup profile**. Run it immediately from **Run backup profile now**, or install its systemd user timer from **Scheduler → Install/enable backup timer**.

The non-interactive runner is also available for automation and troubleshooting:

```bash
opsforge backup run nightly-production
opsforge backup catalog
```

The runner requires the profile's database password environment variable, the storage profile's access-key and secret-key environment variables, and `RESTIC_PASSWORD`. The Restic repository must already be initialized. OpsForge intentionally does not initialize a repository automatically during a scheduled run.

## Scheduled credentials and systemd

When a timer is installed, OpsForge creates a mode-0600 environment file at:

```text
~/.config/opsforge/secrets/backup-<profile>.env
```

Add the environment variable names referenced by the selected database and storage profiles, plus `RESTIC_PASSWORD`. Use plain `KEY=value` entries (no `export` keyword); quote values containing whitespace or special characters according to systemd `EnvironmentFile` syntax. Never commit this file or copy it into a backup profile. The timer runs as the current user through the systemd user manager.

Check timers and service logs with:

```bash
systemctl --user list-timers 'opsforge-*' --all
systemctl --user status opsforge-backup-nightly-production.service
journalctl --user -u opsforge-backup-nightly-production.service
```

For timers to continue after logout and start at boot without an active login session, enable lingering for the account (administrator action):

```bash
sudo loginctl enable-linger "$USER"
```

Confirm your distribution's systemd user-manager policy before relying on unattended jobs. Timer installation requires a running systemd user manager and `systemd-analyze` for calendar validation.

## Backup catalog and retention

Successful profile runs append metadata to `~/.local/share/opsforge/backups/catalog.jsonl`. The catalog records the profile, database engine, storage profile, Restic repository/snapshot ID, timestamp, SHA-256 checksum, host, and retention result. The catalog is local operational metadata; it is not a substitute for the Restic repository or an off-host copy.

After a successful upload, the runner applies the profile's daily, weekly and monthly retention values to snapshots tagged for that profile. A retention failure is reported separately and does not mark an already-uploaded backup as failed. `restic forget --prune` can permanently delete data; review retention values and maintain independent recovery copies.

## Database adapters

PostgreSQL, MySQL/MariaDB and MongoDB use their native logical dump tools. SQL Server uses native `BACKUP DATABASE` through `sqlcmd` with `COPY_ONLY`, `COMPRESSION` and `CHECKSUM`. See [the SQL Server adapter notes](../adapters/databases/mssql/README.md) for the important co-located/shared-filesystem constraint.

## Prerequisites

- `restic` and the native database dump/backup client.
- Database profile under `~/.config/opsforge/databases`.
- Storage profile under `~/.config/opsforge/storage`.
- `RESTIC_PASSWORD` and S3 credentials supplied securely.
- An initialized Restic repository.
- For scheduled jobs: systemd user manager and a protected per-profile environment file.

## Restore safety

Always restore into a new database first. Validate schema, row counts, application connectivity and critical business data before switching production traffic. Never treat a successful process exit alone as proof of a valid recovery.

The guided restore supports PostgreSQL, MySQL/MariaDB, MongoDB and SQL Server snapshots, and only targets a different database name. It does not overwrite the registered source database. Automated recovery-drill reports remain future work.

### SQL Server restore

1. OpsForge checks that the target database does not exist yet.
2. The snapshot is restored into a temporary folder inside the profile's `backup_directory`, so SQL Server can read the `.bak`.
3. The `.bak` is checked against the `.sha256` file stored with it at backup time.
4. SQL Server runs `RESTORE VERIFYONLY ... WITH CHECKSUM`, reads the file list with `RESTORE FILELISTONLY`, and restores with `RESTORE DATABASE ... WITH CHECKSUM, RECOVERY, MOVE ...`. Data and log files get new names based on the target (`<target>.mdf`, `<target>_log.ldf`) in the server's default data and log folders. Set `restore_data_directory` and `restore_log_directory` in the database profile to use other folders.
5. The restore only counts as successful when the new database is `ONLINE`.

The staged `.bak` is made readable (mode 0644) so the SQL Server service account can open it, and is deleted afterwards whatever the outcome. Keep `backup_directory` itself closed to other users. `REPLACE` is never used.
