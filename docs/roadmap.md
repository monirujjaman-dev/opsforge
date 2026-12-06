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
- Health-check-driven rollback for Docker Compose and standalone Dockerfile deployments.
- Application release directory strategy.
- Dockerfile build/run lifecycle and versioned image deployment.
- Profile schema validation and migration.
- Safe non-interactive CLI commands.
- Integration test environment with MinIO and supported databases.

## v0.3.0 — Backup maturity

- Reusable backup profiles and non-interactive backup execution.
- systemd user timers with protected per-profile environment files.
- Local backup catalog with snapshot IDs, checksums and run metadata.
- Profile-scoped daily/weekly/monthly Restic retention.
- SQL Server native `BACKUP DATABASE` adapter with checksum/compression.
- SQL Server restore into a new database with checksum and ONLINE validation.
- Recovery-drill reports (remaining work).

## v0.4 — Extensibility

- Adapter contracts and module discovery.
- Notifications.
- More proxy and application templates.
- Better metrics history.

## Future

- SSH-based multi-server execution adapter.
- Optional SQLite operation catalog.
- More deployment strategies and policy controls.
