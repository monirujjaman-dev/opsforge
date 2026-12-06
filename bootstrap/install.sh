#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ "${EUID}" -ne 0 ]] || { echo 'Run as a normal user; installer will use sudo only for system installation.' >&2; exit 1; }
command -v sudo >/dev/null 2>&1 || { echo 'sudo is required.' >&2; exit 1; }
command -v bash >/dev/null 2>&1 || exit 1
# shellcheck source=/dev/null
. /etc/os-release
case " ${ID:-} ${ID_LIKE:-} " in *" ubuntu "*|*" debian "*|*" fedora "*|*" rhel "*|*" centos "*) ;; *) echo "Unsupported distribution: ${ID:-unknown}. See docs/installation.md"; exit 2;; esac
# shellcheck source=core/deps.sh
. "$ROOT/core/deps.sh"
missing=()
for b in "${DEPS_REQUIRED[@]}"; do deps_present "$b" || missing+=("$b"); done
if ((${#missing[@]})); then
  echo "Missing dependencies: ${missing[*]}"
  answer=''
  if [[ "${OPFORGE_ASSUME_YES:-0}" == 1 ]]; then answer=y
  elif [[ -t 0 ]]; then read -r -p 'Install them now with sudo? [Y/n] ' answer || answer=n; answer="${answer:-y}"
  fi
  if [[ ! "$answer" =~ ^[Yy] ]]; then
    echo 'Install them (see docs/installation.md), or rerun this script and answer yes.'
    exit 1
  fi
  deps_ensure "${missing[@]}" || { echo "Could not install: ${DEPS_FAILED[*]}"; exit 1; }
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
