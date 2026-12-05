#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'
OPSFORGE_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
export OPSFORGE_ROOT
# shellcheck source=core/bootstrap.sh
source "$OPSFORGE_ROOT/core/bootstrap.sh"
opsforge_init "$@"
