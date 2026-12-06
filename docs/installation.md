# Installation

## Public install (Ubuntu/Debian, RHEL family)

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

### Tools installed with OpsForge

After installing OpsForge, the installer installs the tools it uses that are missing, one at a time with progress, and skips what is already there:

| Tool | Source |
| --- | --- |
| gum | Charm's GitHub release tarball, pinned to v0.17.0 (`OPFORGE_GUM_VERSION`), SHA-256 checked |
| yq | Mike Farah's release binary in `/usr/local/bin` (`OPFORGE_YQ_VERSION`, default latest), SHA-256 checked. Never the snap or the Python `yq` package. |
| jq, git, curl, flock | distribution packages (`util-linux` for flock) |
| Docker Engine + Compose plugin | Docker's script from get.docker.com; on Rocky, Alma and Oracle Linux, Docker's dnf repository |
| Caddy | Caddy's apt repository (Cloudsmith) or its Fedora COPR |

Docker and Caddy are optional. On a terminal the installer asks about each (Enter means yes); without a terminal, or with `--yes`, it installs them. Options go after `bash -s --`:

| Option | Environment | Effect |
| --- | --- | --- |
| `--no-docker` | `OPFORGE_INSTALL_DOCKER=0` | do not install Docker |
| `--no-caddy` | `OPFORGE_INSTALL_CADDY=0` | do not install Caddy |
| `--no-tools` | `OPFORGE_INSTALL_TOOLS=0` | install OpsForge only |
| `--tools-only` | | install the tools for an existing OpsForge install |
| `-y`, `--yes` | `OPFORGE_ASSUME_YES=1` | do not ask |

```bash
curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo bash -s -- --no-caddy --yes
```

Supported: apt (Debian, Ubuntu) and dnf (Fedora, RHEL, Rocky, Alma) on amd64 and arm64. If a tool fails, OpsForge stays installed, the installer names the tool and exits non-zero; fix the cause and rerun with `--tools-only`. Docker group membership is not changed: the installer prints the `usermod` command instead. Releases before the one that ships `core/deps.sh` install OpsForge only.

The installer requires `curl`, `tar`, `sha256sum`, `grep`, `install`, and Python 3. It downloads the release archive and `SHA256SUMS` over HTTPS, verifies the archive, then installs to `/opt/opsforge` and creates `/usr/local/bin/opsforge`. It refuses to overwrite an existing installation. The checksum protects against transfer corruption and mismatched assets; it is not a cryptographic publisher signature. Review the script and release before running it as root.

The public command is not live until the repository is published and the matching release assets are uploaded. The default repository is `monirujjaman-dev/opsforge`; change `OPFORGE_REPOSITORY` if needed.

## Supported baseline

- Ubuntu 22.04/24.04 and Debian 12+ are the initial targets.
- Bash 5+, Git, Gum, jq, yq, curl and flock are required for the interactive shell. Docker Engine with the Compose plugin is required for Docker Compose or Dockerfile hosting.
- Docker, Restic and database-native tools are optional until their feature is used.

## Install dependencies

The public installer and `./bootstrap/install.sh` install these for you. To do it by hand: install Git, jq, curl, util-linux (flock), ShellCheck and Bats from your distribution. Install Gum from Charmbracelet's official instructions and Mike Farah yq from its official release/package instructions. Verify that `yq --version` reports Mike Farah yq; the Python yq package is not compatible.

Install Docker Engine and Compose plugin for Docker Compose hosting; Docker Engine alone is sufficient for standalone Dockerfile hosting. Install Restic for backup operations. Install the relevant native client for each database engine (`sqlcmd` for SQL Server backup). Scheduled backups additionally require a working systemd user manager; enable lingering if timers must run while logged out.

## Install from a source checkout

```bash
./bootstrap/install.sh
```

This installs for the current user under `~/.local/opt/opsforge` and creates `~/.local/bin/opsforge`. If gum, yq, jq, git, curl or flock is missing, it offers to install them with sudo (`OPFORGE_ASSUME_YES=1` answers yes).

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
