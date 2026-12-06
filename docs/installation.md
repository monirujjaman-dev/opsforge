# Installation

## Public install (Ubuntu/Debian)

After the repository is public and a tagged GitHub Release exists:

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo bash
```

Pin a release rather than following latest:

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo env OPFORGE_VERSION=v0.3.2 bash
```

Override the repository if you publish under a different owner/name:

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo env OPFORGE_REPOSITORY=OWNER/REPO OPFORGE_VERSION=v0.3.2 bash
```

The installer requires `curl`, `tar`, `sha256sum`, `grep`, `install`, and Python 3. It downloads the release archive and `SHA256SUMS` over HTTPS, verifies the archive, then installs to `/opt/opsforge` and creates `/usr/local/bin/opsforge`. It refuses to overwrite an existing installation. The checksum protects against transfer corruption and mismatched assets; it is not a cryptographic publisher signature. Review the script and release before running it as root.

The public command is not live until the repository is published and the matching release assets are uploaded. The default repository is `monirujjaman-dev/opsforge`; change `OPFORGE_REPOSITORY` if needed.

## Supported baseline

- Ubuntu 22.04/24.04 and Debian 12+ are the initial targets.
- Bash 5+, Git, Gum, jq, yq, curl and flock are required for the interactive shell. Docker Engine with the Compose plugin is required for Docker Compose or Dockerfile hosting.
- Docker, Restic and database-native tools are optional until their feature is used.

## Install dependencies

Install Git, jq, curl, util-linux (flock), ShellCheck and Bats from your distribution. Install Gum from Charmbracelet's official instructions and Mike Farah yq from its official release/package instructions. Verify that `yq --version` reports Mike Farah yq; the Python yq package is not compatible.

Install Docker Engine and Compose plugin for Docker Compose hosting; Docker Engine alone is sufficient for standalone Dockerfile hosting. Install Restic for backup operations. Install the relevant native client for each database engine (`sqlcmd` for SQL Server backup). Scheduled backups additionally require a working systemd user manager; enable lingering if timers must run while logged out.

## Install from a source checkout

```bash
./bootstrap/install.sh
```

This installs for the current user under `~/.local/opt/opsforge` and creates `~/.local/bin/opsforge`.

## Run from source

```bash
./opsforge.sh --check
./opsforge.sh
```

## Update

```bash
opsforge update --check   # is a newer release out?
opsforge update           # install it (asks first; --yes to skip)
opsforge update --version v0.3.3
```

Run it as your normal user; it uses sudo only to replace a root-owned install such as `/opt/opsforge`. The release archive is verified against `SHA256SUMS` and its `VERSION`, as the installer does, and the old version is restored if the replacement fails. Configuration, data and logs are not touched. A Git checkout is not replaced: use `git pull --ff-only`.

## Uninstall

```bash
opsforge uninstall            # remove launcher and program, keep config/data/logs
opsforge uninstall --purge    # also delete config, data, logs and OpsForge backup timers
```

Run it as the user whose configuration you want to keep or remove, not with sudo; it uses sudo only for root-owned paths. Remote backups and running applications are never touched. Both commands are also in the console under "OpsForge (help, update, uninstall)". `./bootstrap/uninstall.sh` still removes only the user launcher.

## First-run checks

Run `opsforge --check` and confirm required commands are present. Configure credentials through a protected environment file or secret manager; do not commit secrets or put passwords in YAML.
