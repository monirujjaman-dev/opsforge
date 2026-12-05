# Backup and restore operations

## Design

OpsForge creates a native logical database dump, computes a SHA-256 checksum, then stores the dump and checksum in an encrypted Restic repository backed by an S3-compatible endpoint. Restic encrypts repository data. Keep the repository password and storage credentials independently protected.

## Prerequisites

- `restic` installed.
- Native database dump/restore tools installed.
- Database profile under `~/.config/opsforge/databases`.
- Storage profile under `~/.config/opsforge/storage`.
- Database password environment variable set.
- `RESTIC_PASSWORD` and S3 access key environment variables supplied securely.
- Initialize the Restic repository explicitly from Storage Providers after checking the bucket and prefix.

## Initialize storage first

Register the S3 endpoint, bucket and repository prefix. Supply the access-key environment variables and `RESTIC_PASSWORD`, then use **Storage Providers → Initialize Restic repository**. Initialization is deliberately separate from backup creation: a network or credential error must never silently create a repository at an unintended location.

## Important limitations

- v0.1.0 implements PostgreSQL, MySQL/MariaDB and MongoDB logical dump paths.
- SQL Server backup/restore is not implemented.
- The current backup workflow uses a temporary local dump before Restic upload. Ensure sufficient local disk space and protect the temporary directory. It is removed on normal function exit; hard termination may leave a temporary directory for manual cleanup.
- MongoDB backup/restore uses a temporary mode-0600 config file to avoid placing the password in process arguments. It requires a MongoDB Database Tools version that supports the `--config` URI option. MongoDB restore requires compatible source/target database versions and authentication setup; test in a disposable environment.
- The guided restore only targets a different database name. It does not overwrite the registered source database.
- The current profile selection assumes the snapshot contains the expected backup artifact; multi-database snapshot selection is a future enhancement.

## Restore safety

Always restore into a new database first. Validate schema, row counts, application connectivity and critical business data before switching production traffic. Never treat a successful process exit alone as proof of a valid recovery.

## Recovery credential policy

Store Restic repository passwords offline or in a separate secrets manager. Losing the password means encrypted backups cannot be recovered. Test recovery on a separate host and record the tested procedure.

## Retention

Restic `forget --prune` permanently removes data no longer referenced by retained snapshots. Review snapshot listing and retention values before confirmation. Consider object-lock/immutability at the storage-provider layer for ransomware resilience; OpsForge does not configure this automatically.
