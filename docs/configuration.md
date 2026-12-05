# Configuration

OpsForge stores user configuration under `~/.config/opsforge` by default. Runtime state and logs live under XDG-style directories. Override with:

- `OPFORGE_CONFIG_DIR`
- `OPFORGE_DATA_DIR`
- `OPFORGE_LOG_DIR`
- `OPFORGE_CONFIG`

Profiles are YAML and should include a `version` field. Files are created with restrictive permissions. Validate edited YAML with `yq -e '.' file.yml`.

## Secrets

Database profiles refer to an environment variable such as `APP_DB_PASSWORD`; they do not store the password. Storage profiles refer to access-key environment variables. Restic uses `RESTIC_PASSWORD` or a protected Restic password file. Prefer a secrets manager or root/user-owned environment file with mode 0600. Avoid exporting secrets globally for all interactive shells.

Do not place secrets in shell command history, Git repositories, process arguments, logs or screenshots.
