# Roadmap

## v0.1.0 — Foundation and first workflows

- Gum UI, core services, configuration, logs and audit.
- Server inspection.
- Docker Compose/systemd application lifecycle.
- Git basics and initial deployment workflows.
- Database profiles and connectivity checks.
- Restic/S3 backup and limited restore paths.
- Basic monitoring and documentation.

## v0.2 — Operational hardening

- Robust operation state machine and cancellation.
- Health-check-driven rollback for both hosting types.
- Application release directory strategy.
- Profile schema validation and migration.
- Safe non-interactive CLI commands.
- Integration test environment with MinIO and supported databases.

## v0.3 — Backup maturity

- Unattended backup profiles and systemd timers.
- Backup catalog with source identifiers and metadata.
- SQL Server native backup/restore adapter.
- Restore selection by database and backup metadata.
- Integrity verification and recovery drill reports.

## v0.4 — Extensibility

- Adapter contracts and module discovery.
- Notifications.
- More proxy and application templates.
- Better metrics history.

## Future

- SSH-based multi-server execution adapter.
- Optional SQLite operation catalog.
- More deployment strategies and policy controls.
