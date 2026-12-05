# Feature support matrix — v0.1.0

| Area | Status | Notes |
|---|---|---|
| Gum CLI | Implemented | Interactive menus and basic components |
| Server inspection | Implemented | Read-only host information |
| Docker Compose lifecycle | Implemented | Uses compose file in registered app directory |
| systemd lifecycle | Implemented | Existing unit must already be configured |
| Git clone/status/pull | Implemented | Pull requires clean working tree and fast-forward |
| Docker Compose deploy | Basic | No generic app build/test pipeline DSL yet; inspect compose and health manually |
| systemd deploy | Basic | Pull and restart; build/publish is expected in unit or external workflow |
| PostgreSQL connectivity | Implemented | pg_isready |
| MySQL/MariaDB connectivity | Implemented | mysqladmin |
| MongoDB connectivity | Basic | Requires mongosh and credentials; auth configuration may need adjustment |
| SQL Server connectivity | Basic | sqlcmd, not fully compatibility-tested |
| PostgreSQL backup/restore | Implemented path | Logical pg_dump custom format; restore to new database |
| MySQL/MariaDB backup/restore | Implemented path | Logical dump; restore to new database |
| MongoDB backup/restore | Implemented path | mongodump archive; restore namespace remapping |
| SQL Server backup/restore | Not implemented | Must use native backup/restore adapter in a later release |
| S3-compatible storage | Implemented via Restic | Requires provider endpoint compatibility and valid credentials |
| Scheduled unattended backups | Not implemented | Interactive scheduling is guidance only; worker rejects unspecified profile |
| Backup retention | Implemented command path | Restic forget/prune; operator confirmation required |
| Logs | Implemented | Docker, systemd and OpsForge logs |
| Monitoring | Basic | On-demand host inspection |
| Multi-server | Not implemented | Future SSH adapter |

This matrix is deliberately conservative. Test all workflows against your exact OS, database versions, storage provider and permissions before production use.


## v0.2.0 additions

- Public GitHub release installer with SHA-256 archive verification (requires published release assets).
- Optional HTTP health-check gating for Docker Compose deployments. Set `health.enabled: true` and a full `http://` or `https://` `health.endpoint` in an application profile. The deploy polls up to 12 times at five-second intervals (each request has a five-second timeout). The deploy waits for the endpoint and enters the existing Git rollback path if it does not become healthy.

The checksum manifest is not a signed provenance statement. Review release artifacts and installer source before root installation. Scheduled backup execution, SQL Server native backup/restore, robust systemd deployment health checks, proxy configuration management, and multi-host orchestration remain outside this release.
