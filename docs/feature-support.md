# Feature support matrix — v0.4.0

| Area | Status | Notes |
|---|---|---|
| Gum CLI | Implemented | Interactive menus and basic components |
| Server inspection | Implemented | Read-only host information |
| Docker engine and containers | Implemented | Install, service control, disk usage, prune; container logs, start/stop/restart, shell, inspect, stats, remove. Destructive actions ask first |
| Docker Compose lifecycle | Implemented | Uses compose file in registered app directory |
| Dockerfile lifecycle | Basic | Builds a local image and runs a named container; supports one host/container port mapping and an optional env file |
| systemd lifecycle | Implemented | Existing unit must already be configured |
| Git clone/status/pull | Implemented | Pull requires clean working tree and fast-forward |
| Docker Compose deploy | Basic | Compose config validation, build/up, optional HTTP health gate and Git rollback |
| Dockerfile deploy | Basic | Builds a commit-tagged image, switches containers, retains old container until health passes; supports one port mapping and env file |
| systemd deploy | Basic | Pull and restart; build/publish is expected in unit or external workflow |
| PostgreSQL connectivity | Implemented | pg_isready |
| MySQL/MariaDB connectivity | Implemented | mysqladmin |
| MongoDB connectivity | Basic | Requires mongosh and credentials; auth configuration may need adjustment |
| SQL Server connectivity | Basic | sqlcmd, not fully compatibility-tested |
| PostgreSQL backup/restore | Implemented path | Logical pg_dump custom format; restore to new database |
| MySQL/MariaDB backup/restore | Implemented path | Logical dump; restore to new database |
| MongoDB backup/restore | Implemented path | mongodump archive; restore namespace remapping |
| SQL Server backup | Basic | Native BACKUP DATABASE via sqlcmd; SQL Server-local/shared backup path required |
| SQL Server restore | Basic | Native RESTORE DATABASE into a new database with checksum verification and MOVE to new file names; same shared backup path as backup |
| Installed database servers | Basic | Detects PostgreSQL, MySQL, MariaDB, MongoDB, SQL Server (native or Docker); sessions, settings, users, grants, databases. Tested against official images (PG 16, MySQL 8.4, MariaDB 11, Mongo 7, SQL Server 2022) and native PG 16 / MariaDB 10.11 on Ubuntu 24.04 |
| Database public/local access | Basic | Native servers: bind address + UFW/firewalld rule, verified and rolled back. Containers: reported with the port mapping to change |
| S3-compatible storage | Implemented via Restic | Requires provider endpoint compatibility and valid credentials |
| Scheduled unattended backups | Basic | systemd user timers; requires user manager, protected EnvironmentFile and optional lingering for boot-time runs |
| Backup retention | Implemented command path | Restic forget/prune; operator confirmation required |
| Logs | Implemented | Docker, systemd and OpsForge logs |
| Monitoring | Basic | On-demand host inspection |
| Node.js runtimes | Basic | Official tarballs with SHA-256 check, side by side in /opt/nodejs; default version; per-app choice for systemd apps |
| .NET runtimes | Basic | dotnet-install.sh into one shared /opt/dotnet; per-app channel for systemd apps; global.json SDK pinning |
| Multi-server | Not implemented | Future SSH adapter |

This matrix is deliberately conservative. Test all workflows against your exact OS, database versions, storage provider and permissions before production use.


## v0.2.0 additions

- Public GitHub release installer with SHA-256 archive verification (requires published release assets).
- Optional HTTP health-check gating for Docker Compose deployments. Set `health.enabled: true` and a full `http://` or `https://` `health.endpoint` in an application profile. The deploy polls up to 12 times at five-second intervals (each request has a five-second timeout). The deploy waits for the endpoint and enters the existing Git rollback path if it does not become healthy.

The GitHub Actions workflows use `actions/checkout@v6` and `softprops/action-gh-release@v3`, which target the Node.js 24 Actions runtime. The checksum manifest is not a signed provenance statement. Review release artifacts and installer source before root installation. Robust systemd deployment health checks, Nginx configuration management, and multi-host orchestration remain outside this release.


## v0.2.0 Dockerfile notes

- Register the application with hosting type `dockerfile`.
- The Dockerfile path is relative to the registered application directory; build context is that directory.
- `deployment.port` maps the same host and container TCP port (`HOST:CONTAINER` with identical values).
- `deployment.env_file` is optional and should point to a file outside the Git checkout where possible. Keep it mode `0600`; never commit it.
- Standalone Dockerfile mode currently does not configure custom networks, named volumes, multiple port mappings, build secrets, build arguments, or healthcheck commands. Use Docker Compose when the application needs those features.
- On deployment, the previous container is renamed and retained until the new container starts and the optional HTTP health endpoint passes. Rollback is best-effort; validate it with your actual Docker daemon and application before production use.


## v0.3.0 backup notes

- Backup profiles bind one database profile to one S3-compatible storage profile.
- Scheduled execution uses systemd user timers and a per-profile mode-0600 EnvironmentFile. Enable user lingering if jobs must continue after logout.
- Backup catalog metadata is local JSONL; Restic remains the source of backup data and encryption.
- Automatic retention is scoped by the profile tag; `prune` permanently removes unreferenced repository data.
- SQL Server backup requires a SQL Server-local/shared backup directory accessible to both SQL Server and OpsForge. SQL Server restore stages the `.bak` in that same directory.
