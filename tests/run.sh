#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
command -v shellcheck >/dev/null 2>&1 && shellcheck "$ROOT"/install.sh "$ROOT"/opsforge.sh "$ROOT"/core/*.sh "$ROOT"/ui/*.sh "$ROOT"/modules/**/*.sh || echo 'ShellCheck unavailable; skipped.'
command -v bats >/dev/null 2>&1 || { echo 'Install bats-core to run tests.' >&2; exit 127; }
bats "$ROOT/tests/unit"
