#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
OPFORGE_ALLOW_MISSING_DEPS=1 "$ROOT/opsforge.sh" --check
