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

## Server hardening (Security menu)

The interactive console has a **Security** menu with Overview, Firewall, Fail2Ban, SSH port and Root login. Every change is guarded so it can't lock you out:

- **Firewall** uses UFW on Debian/Ubuntu and firewalld on RHEL-family systems. Enabling it first allows every port sshd listens on plus the port of your current SSH session. OpsForge refuses to block or remove a rule that covers an SSH port. After installing firewalld, the SSH ports are added offline so a reboot that starts it can't lock you out.
- **Fail2Ban** writes one jail file, `/etc/fail2ban/jail.d/opsforge-sshd.local`, for the `sshd` jail. Your current client IP is suggested for the never-ban list. The config is checked with `fail2ban-client -t` and the previous file is restored if it is rejected. You can list banned IPs per jail and unban them.
- **SSH port**: the new port is labelled for SELinux (when enabled), opened in the firewall and added to the Fail2Ban jail before sshd changes. sshd then listens on the old and new ports. Test a new connection, then choose to keep the new port (the old one closes) or go back. Until you choose, both stay open, and the menu picks up the pending change in a later session. On Ubuntu 22.10+ (`ssh.socket`) OpsForge runs `daemon-reload` and restarts the socket. Existing sessions stay connected.
- **Root login**: disabling root login, or allowing keys only when root has no key, requires another account that is in `sudo`/`wheel` and can log in over SSH (a key in `authorized_keys`, or a password when password login is on). You also have to confirm that you tested that account in another session.

sshd changes go into a marked block at the top of `/etc/ssh/sshd_config`, which wins over later lines and drop-ins. Other active `Port` lines are commented out with `#opsforge#`. Each change is validated with `sshd -t`, the previous file is backed up as `sshd_config.opsforge-<time>`, and the backup is restored if the reload fails. A port change is refused when a drop-in in `sshd_config.d` or a `ListenAddress` sets the port, because OpsForge couldn't control it safely.
