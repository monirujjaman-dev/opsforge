#!/usr/bin/env bash
# Run commands as arrays. Never pass user input through eval or a shell string.
opsforge_run() {
  local label="$1"; shift
  local started rc
  started="$(opsforge_now_epoch)"
  opsforge_log INFO "operation_start label=$label command=$(printf '%q ' "$@")"
  "$@"; rc=$?
  opsforge_log INFO "operation_end label=$label exit_code=$rc duration_seconds=$(( $(opsforge_now_epoch)-started ))"
  return "$rc"
}
opsforge_run_capture() {
  local output_file="$1" label="$2"; shift 2
  local rc
  if "$@" >"$output_file" 2>&1; then rc=0; else rc=$?; fi
  opsforge_log INFO "operation_capture label=$label exit_code=$rc output=$output_file"
  return "$rc"
}
opsforge_sudo() {
  if (( EUID == 0 )); then "$@"; else sudo -- "$@"; fi
}
opsforge_confirm() {
  local prompt="$1"
  [[ "${OPFORGE_ASSUME_YES:-0}" == 1 ]] && return 0
  gum confirm --default=false "$prompt"
}
