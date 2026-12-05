# Reverse proxy adapters

Caddy and Nginx configuration management is planned but not enabled in v0.1.0. The first implementation should generate a candidate configuration, validate it (`caddy validate` or `nginx -t`), back up the previous configuration, then reload only after validation succeeds. Never overwrite a working proxy configuration without a rollback copy.
