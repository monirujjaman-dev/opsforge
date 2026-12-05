# Changelog

## [0.2.0] - 2026-12-05

- Added a public root-level installer for versioned GitHub Releases.
- Installer verifies the release archive against the published SHA-256 checksum.
- Added system-wide installation at `/opt/opsforge` with `/usr/local/bin/opsforge` launcher.
- Release workflow now publishes a checksum manifest with the source archive.
- Added optional HTTP health-check gating to Docker Compose deployments; failed checks trigger the existing rollback path.

## [0.1.0]

- Initial interactive Bash CLI foundation for Linux application, database, backup, storage, Git and server operations.
