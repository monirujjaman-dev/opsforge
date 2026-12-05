#!/usr/bin/env bash
set -Eeuo pipefail
command -v restic >/dev/null 2>&1 || { echo 'restic is required' >&2; exit 127; }
: "${RESTIC_REPOSITORY:?Set RESTIC_REPOSITORY}"
: "${RESTIC_PASSWORD:?Set RESTIC_PASSWORD through a protected secret source}"
restic forget --keep-daily "${KEEP_DAILY:-7}" --keep-weekly "${KEEP_WEEKLY:-4}" --keep-monthly "${KEEP_MONTHLY:-12}" --prune
