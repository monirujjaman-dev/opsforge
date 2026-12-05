#!/usr/bin/env bash
set -Eeuo pipefail
DEST="${OPFORGE_INSTALL_DIR:-$HOME/.local/opt/opsforge}"
rm -f "$HOME/.local/bin/opsforge"
echo "Removed launcher. Project files remain at $DEST."
echo 'To remove project code, manually remove the installation directory.'
echo 'User configuration, state, logs, application data and backups are intentionally preserved.'
