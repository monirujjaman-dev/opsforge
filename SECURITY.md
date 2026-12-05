# Security Policy

## Supported versions

Security fixes are currently intended for the latest release and the default development branch.

## Reporting a vulnerability

Do not open a public issue for an exploitable vulnerability. Contact the repository maintainers privately using GitHub's private vulnerability reporting feature when enabled.

Include affected version, reproduction steps, impact and a suggested mitigation if available. Do not attach credentials, private keys or production backup data.

## Operational guidance

OpsForge can invoke privileged system commands and database utilities. Run it only as a trusted local operator. Review configuration and scripts before execution. Use least privilege, protected secret sources, encrypted backups and tested recovery procedures.
