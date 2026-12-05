#!/usr/bin/env bash
opsforge_log_init() { mkdir -p "$OPFORGE_LOG_DIR"; chmod 700 "$OPFORGE_LOG_DIR"; touch "$OPFORGE_LOG_DIR/opsforge.log" "$OPFORGE_LOG_DIR/audit.log"; chmod 600 "$OPFORGE_LOG_DIR"/*.log; }
opsforge_log() {
  local level="$1"; shift
  local msg="$*"; msg="${msg//$'\n'/ }"
  printf '%s [%s] %s\n' "$(opsforge_timestamp)" "$level" "$msg" >> "$OPFORGE_LOG_DIR/opsforge.log"
}
opsforge_audit() { printf '%s actor=%s action=%s result=%s\n' "$(opsforge_timestamp)" "${USER:-unknown}" "$1" "${2:-unspecified}" >> "$OPFORGE_LOG_DIR/audit.log"; }
opsforge_info() { printf '\033[36m[INFO]\033[0m %s\n' "$*"; opsforge_log INFO "$*"; }
opsforge_warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*" >&2; opsforge_log WARN "$*"; }
opsforge_error() { printf '\033[31m[ERROR]\033[0m %s\n' "$*" >&2; opsforge_log ERROR "$*"; }
opsforge_success() { printf '\033[32m[OK]\033[0m %s\n' "$*"; opsforge_log INFO "$*"; }
