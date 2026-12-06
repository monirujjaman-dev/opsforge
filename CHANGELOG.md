# Changelog

## [Unreleased]

## [0.5.0] - 2026-12-06

- Added **Databases > Installed database servers**: finds PostgreSQL, MySQL, MariaDB, MongoDB and SQL Server running natively or in Docker, signs in automatically where possible, and manages active sessions (list, end), connection settings and max connections, public or local-only access (bind address plus UFW/firewalld rule, verified after restart and rolled back on failure), users (create, password, grant/revoke, delete) and databases (list with sizes, create, delete with typed confirmation). Passwords are never printed or passed as arguments. See docs/databases.md.

## [0.4.0] - 2026-12-06

- Redesigned the interactive menus: every screen has a title bar, breadcrumb and key hints; Esc goes back one level everywhere (and exits at the main menu); Ctrl+C while following logs returns to the menu; the main menu shows a compact host status. Fixed `Register application` always failing.
- Added runtime management for .NET and Node.js (menu **Runtimes**, `opsforge runtime ...`): install several versions side by side, set the default Node.js, remove unused versions, pin a .NET SDK with global.json, and pick a runtime per systemd app through a drop-in unit. See docs/runtimes.md.
- Added a Docker menu: engine status, install (Docker's get.docker.com script, optional docker group), start/stop/restart/start on boot, disk usage and cleanup (prune) with a confirmation per action; container list, logs (tail or follow), start/stop/restart, open shell, inspect, resource usage and remove; image list. Docker runs through sudo when the user is not in the docker group.
- Added Caddy reverse proxy management (Applications > Domains & HTTPS (Caddy)): install Caddy as a background systemd service, serve a registered application on a domain with automatic HTTPS, stop serving it, list served apps, validate and reload, and view service or per-domain access logs. Each app gets its own snippet in `/etc/caddy/sites/`; every change is checked with `caddy validate` and rolled back if Caddy rejects it.
- Added `opsforge update`: downloads a GitHub release, checks it against `SHA256SUMS` and the tag like the installer does, and replaces the installation in place (restoring the old version if the swap fails). `--check`, `--version TAG`, `--force`, `--yes`.
- Added `opsforge uninstall`: removes the launcher and program directory, keeps configuration, data and logs unless `--purge` is given. Uses sudo only for root-owned paths.
- Added `opsforge help [COMMAND]` and `opsforge COMMAND --help`.
- Console: new "OpsForge (help, update, uninstall)" menu entry.
- Added a **System tools** menu: manage systemd services (status, start/stop/restart/reload, enable/disable, logs), create/resize/remove a swap file and set swappiness, disk cleanup with a per-step report of space freed, and timezone/NTP settings. See docs/system-tools.md.
- The installer now installs the tools OpsForge uses: gum, yq (release binary, never the snap), jq, git, curl and flock, plus Docker Engine and Caddy unless declined (`--no-docker`, `--no-caddy`, or answering no). Tools already present are skipped; downloads are SHA-256 checked. Works with apt and dnf on amd64 and arm64. `--tools-only` adds the tools to an existing install. The shared code is in `core/deps.sh`.
- Added a Security menu: firewall (UFW or firewalld), Fail2Ban (install, status, banned IPs, unban, SSH jail settings), SSH port change and root login control, with lockout safeguards. See docs/security.md.

## [0.3.3] - 2026-12-06

- Fixed `open ~/.config/opsforge/...: permission denied` when yq is the snap package (Ubuntu's `snap install yq`). Snap confinement blocks yq from opening files in hidden directories, so OpsForge now always feeds YAML to yq on stdin and no longer uses `yq -i`.

## [0.3.2] - 2026-12-06

- Added SQL Server restore from Restic snapshots into a new database: SHA-256 sidecar check, `RESTORE VERIFYONLY ... WITH CHECKSUM`, `RESTORE DATABASE ... WITH CHECKSUM, MOVE` to new file names, and an ONLINE check afterwards. Existing databases are never overwritten.
- SQL Server database registration now asks for the shared `backup_directory`.
- Fixed the release workflow (tag name variable, archive built outside the checkout) and made it fail when `VERSION` does not match the tag.
- Fixed ShellCheck findings so CI runs the bats tests.

## [0.3.1] - 2026-12-06

- Release workflow fix only. Its archive still contained `VERSION` 0.3.0, so the installer rejects it; use v0.3.2.

## [0.3.0] - 2026-12-06

- Added reusable database backup profiles and non-interactive `opsforge backup run` command.
- Added systemd user timer generation, protected per-profile EnvironmentFile templates, and timer enable/disable workflows.
- Added a local JSONL backup catalog with Restic snapshot IDs and SHA-256 checksums.
- Added profile-scoped automatic daily/weekly/monthly Restic retention after successful uploads.
- Added SQL Server native `BACKUP DATABASE` support using `sqlcmd`, `COPY_ONLY`, `COMPRESSION`, and `CHECKSUM` (co-located/shared-filesystem constraint; restore remains pending).

## [0.2.1] - 2026-12-06

- Updated GitHub Actions to Node.js 24-compatible checkout v6 and release action v3.
- Added standalone Dockerfile application registration, lifecycle, image builds and deployment with previous-container rollback.
- Added optional Dockerfile deployment HTTP health checks and env-file support.


## [0.2.0] - 2026-12-05

- Updated GitHub Actions to Node.js 24-compatible `actions/checkout@v6` and `softprops/action-gh-release@v3`.
- Added Dockerfile-hosted application registration, lifecycle, image build and commit-tagged deployment with previous-container rollback.
- Added optional Dockerfile deployment HTTP health checks and env-file support.

- Added a public root-level installer for versioned GitHub Releases.
- Installer verifies the release archive against the published SHA-256 checksum.
- Added system-wide installation at `/opt/opsforge` with `/usr/local/bin/opsforge` launcher.
- Release workflow now publishes a checksum manifest with the source archive.
- Added optional HTTP health-check gating to Docker Compose deployments; failed checks trigger the existing rollback path.

## [0.1.0]

- Initial interactive Bash CLI foundation for Linux application, database, backup, storage, Git and server operations.
