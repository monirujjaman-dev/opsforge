#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ "${EUID}" -ne 0 ]] || { echo 'Run as a normal user; installer will use sudo only for system installation.' >&2; exit 1; }
command -v sudo >/dev/null 2>&1 || { echo 'sudo is required.' >&2; exit 1; }
command -v bash >/dev/null 2>&1 || exit 1
# shellcheck source=/dev/null
. /etc/os-release
case "${ID:-}" in ubuntu|debian) ;; *) echo "Unsupported distribution: ${ID:-unknown}. See docs/installation.md"; exit 2;; esac
missing=()
for b in gum jq yq git curl flock; do command -v "$b" >/dev/null 2>&1 || missing+=("$b"); done
if ((${#missing[@]})); then
  echo "Missing dependencies: ${missing[*]}"
  echo 'Install gum, jq, yq and git using their official installation instructions, then rerun.'
  echo 'This installer intentionally does not add third-party package repositories automatically.'
  exit 1
fi
DEST="${OPFORGE_INSTALL_DIR:-$HOME/.local/opt/opsforge}"
mkdir -p "$(dirname "$DEST")"
if [[ -e "$DEST" ]]; then echo "Destination already exists: $DEST"; exit 1; fi
cp -a "$ROOT" "$DEST"
mkdir -p "$HOME/.local/bin"
ln -s "$DEST/opsforge.sh" "$HOME/.local/bin/opsforge"
chmod +x "$DEST/opsforge.sh" "$DEST/bootstrap/"*.sh
cat <<EOF
OpsForge installed.
Project: $DEST
Launcher: $HOME/.local/bin/opsforge
Ensure ~/.local/bin is in PATH, then run: opsforge
EOF
