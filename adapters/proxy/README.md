# Reverse proxy

## Caddy

OpsForge manages Caddy from **Applications > Domains & HTTPS (Caddy)**. The code is in `modules/proxy/caddy.sh`.

- **Install Caddy** adds the official package repository (apt or dnf, as in the [Caddy install guide](https://caddyserver.com/docs/install)), installs Caddy and enables the `caddy` systemd service, so it runs in the background and starts on boot.
- **Serve an application on a domain** asks for a domain and the port the app listens on, writes `/etc/caddy/sites/<app>.caddy`, and records the domain and port in the app's registration. Caddy gets a certificate for the domain automatically, so its DNS must point to the server and ports 80 and 443 must be open.
- The main `/etc/caddy/Caddyfile` gets one line, `import /etc/caddy/sites/*.caddy`; a copy of the original is kept as `Caddyfile.opsforge.bak`. Anything else in it is left alone.
- Every change is checked with `caddy validate` before Caddy reloads. If Caddy rejects it, the previous snippet is put back and Caddy is not reloaded.
- Access logs go to the journal (`journalctl -u caddy`); **View logs** filters them by the app's domain.

Each snippet proxies to `127.0.0.1:<port>`. Docker apps must publish that port on the host. Override the locations with `OPFORGE_CADDY_DIR` and `OPFORGE_CADDY_SERVICE`.

## Nginx

Not managed yet. It should follow the same flow: candidate config, `nginx -t`, keep a rollback copy, reload only after validation succeeds.
