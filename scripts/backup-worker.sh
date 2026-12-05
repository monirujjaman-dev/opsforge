#!/usr/bin/env bash
# Non-interactive backup worker entry point. Requires a future job-specific profile.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$ROOT/core/bootstrap.sh"
opsforge_paths; opsforge_log_init; opsforge_config_init
opsforge_error 'No unattended job profile was supplied. Configure a job-specific worker invocation; interactive secrets are not supported.'
exit 64
