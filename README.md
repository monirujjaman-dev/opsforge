# OpsForge

**Your infrastructure. Your terminal. Your control.**

OpsForge is an open-source, Bash-based interactive Linux server and application management CLI. It provides a single terminal interface for inspecting servers, managing Docker Compose and systemd applications, working with Git, operating database connections, and managing Restic-backed S3-compatible database backups.

> **Project status: v0.5.0 early release.** OpsForge is an evolving operational tool; validate every workflow in a disposable environment before production use. Read [Feature support](docs/feature-support.md), [Security](docs/security.md), and [Backup & restore](docs/backup-and-restore.md) before using it on a production host.

## Features

- Gum-based interactive terminal menus.
- Server overview and basic operational inspection.
- Application registration and lifecycle for Docker Compose, standalone Dockerfile builds, and systemd.
- Git clone, inspect and fast-forward pull.
- Docker Compose and Dockerfile deployment workflows with optional HTTP health-check gating and rollback; systemd restart workflow.
- Database connection registration and connectivity checks.
- Installed database servers (PostgreSQL, MySQL, MariaDB, MongoDB, SQL Server; native or Docker): sessions, connection settings, public/local access with the firewall, users, grants and databases. See [Databases](docs/databases.md).
- Reusable backup profiles with non-interactive execution and systemd user timers.
- Backup catalog with snapshot IDs and SHA-256 metadata; profile-scoped Restic retention.
- PostgreSQL, MySQL/MariaDB and MongoDB logical backups plus SQL Server native `BACKUP DATABASE`.
- Restic repository integration with S3-compatible endpoints, including explicit repository initialization.
- Restore to a different database name for PostgreSQL, MySQL/MariaDB, MongoDB and SQL Server.
- Docker engine and container management: install, start/stop, cleanup, container logs, shell, restart and removal.
- Docker and systemd log inspection.
- Basic server monitoring.
- Operation and audit logs.

SQL Server backup and restore need a backup directory shared by SQL Server and OpsForge. Scheduled jobs require systemd user services and a protected credential EnvironmentFile; see [Backup & restore](docs/backup-and-restore.md).

## Quick install (Ubuntu/Debian, RHEL family)

After publishing a GitHub Release, install the latest tagged release with:

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo bash
```

Pin a specific release:

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo env OPFORGE_VERSION=v0.5.0 bash
```

Skip Docker or Caddy, or install only the tools for an existing install:

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo bash -s -- --no-docker --no-caddy
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo bash -s -- --tools-only
```

The installer downloads the GitHub release archive, verifies its SHA-256 checksum, and installs the CLI under `/opt/opsforge` with a launcher in `/usr/local/bin`. It then installs the tools OpsForge uses that are missing (gum, yq, jq, git, curl, flock), and asks whether to install Docker Engine and Caddy (without a terminal, or with `--yes`, it installs them). See [installation](docs/installation.md) for where each tool comes from. It does not create credentials or overwrite an existing installation. The command becomes usable only after the repository and release are public. Review the installer source before piping it to a root shell.

## Quick start

1. Review [installation](docs/installation.md) and install prerequisites.
2. Clone this repository.
3. Run `./bootstrap/install.sh` as a normal user.
4. Ensure `~/.local/bin` is in `PATH`.
5. Run `opsforge`. `opsforge help` lists commands; `opsforge update` and `opsforge uninstall` manage the installation.

For a source checkout without installing:

```bash
OPFORGE_ALLOW_MISSING_DEPS=1 ./opsforge.sh --check
./opsforge.sh
```

Interactive mode requires Gum, jq, yq, Git and flock. Optional feature tools are checked when the feature is used.

## Project structure

See [Architecture](docs/architecture.md) and [Directory structure](docs/directory-structure.md).

## Safety principles

- OpsForge does not run the whole UI as root.
- Secrets are referenced through environment variables; passwords must not be written into YAML.
- Destructive operations require confirmation.
- Restore-to-original-database is intentionally disabled in the initial release.
- `opsforge uninstall` preserves configuration, application data and backups unless `--purge` is given.
- Review every deployment and backup profile before running it.

## Development

```bash
shellcheck opsforge.sh core/*.sh ui/*.sh modules/*/*.sh bootstrap/*.sh scripts/*.sh
bats tests/unit
```

See [Contributing](CONTRIBUTING.md) and [Roadmap](docs/roadmap.md).

## License

MIT. See [LICENSE](LICENSE).
