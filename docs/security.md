# Security

OpsForge controls host services and can invoke privileged commands. Treat it as privileged operational software.

## Required practices

- Run the CLI as a normal user.
- Grant only the specific sudo permissions required for selected operations.
- Do not run untrusted repository scripts as root.
- Review Docker Compose files before deployment; Docker group membership is effectively root-equivalent.
- Store credentials in protected environment files or a secrets manager.
- Use file permissions 0600 for secret-bearing files and 0700 for secret directories.
- Use SSH deploy keys with minimum repository permissions.
- Use HTTPS endpoints for object storage.
- Keep Restic password separate from S3 credentials.
- Restrict backup bucket permissions to required operations.
- Keep audit logs and review them.
- Test restores regularly.

## Command execution

Use argument arrays and quoted variables. Do not use `eval`, unquoted expansions or shell interpolation for user-controlled commands. Any future custom pipeline commands must be explicitly trusted by the operator and should run as an unprivileged deployment account.

## Reporting vulnerabilities

See `SECURITY.md` for responsible disclosure instructions.
