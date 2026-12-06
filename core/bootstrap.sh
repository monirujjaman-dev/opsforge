#!/usr/bin/env bash
source "$OPSFORGE_ROOT/core/common.sh"
source "$OPSFORGE_ROOT/core/logger.sh"
source "$OPSFORGE_ROOT/core/config.sh"
source "$OPSFORGE_ROOT/core/executor.sh"
source "$OPSFORGE_ROOT/core/operation.sh"
source "$OPSFORGE_ROOT/ui/ui.sh"
# shellcheck source=modules/help/help.sh
source "$OPSFORGE_ROOT/modules/help/help.sh"

opsforge_init() {
  opsforge_paths
  opsforge_log_init
  opsforge_config_init
  if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then
    printf 'OpsForge %s\n' "$(cat "$OPSFORGE_ROOT/VERSION")"; return 0
  fi
  if [[ "${1:-}" == "--check" ]]; then opsforge_doctor; return 0; fi
  if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then opsforge_help; return 0; fi
  case "${1:-}" in
    help) opsforge_help "${2:-}"; return $?;;
    update|uninstall)
      # shellcheck source=modules/self/self.sh
      source "$OPSFORGE_ROOT/modules/self/self.sh"
      "opsforge_self_$1" "${@:2}"; return $?;;
  esac
  if [[ "${2:-}" == "--help" || "${2:-}" == "-h" ]] && opsforge_help_topic "${1:-}"; then return 0; fi
  if [[ "${1:-}" == "backup" && "${2:-}" == "run" ]]; then
    for bin in jq yq flock; do opsforge_require "$bin" || return $?; done
    source "$OPSFORGE_ROOT/modules/backup/backup.sh"
    backup_profile_run "${3:-}"
    return $?
  fi
  if [[ "${1:-}" == "backup" && "${2:-}" == "catalog" ]]; then
    opsforge_require jq || return $?
    source "$OPSFORGE_ROOT/modules/backup/backup.sh"
    backup_catalog_list
    return $?
  fi
  if [[ "${1:-}" == "runtime" ]]; then
    # shellcheck source=modules/runtimes/runtimes.sh
    source "$OPSFORGE_ROOT/modules/runtimes/runtimes.sh"
    runtime_cli "${@:2}"
    return $?
  fi
  opsforge_check_runtime || return $?
  # shellcheck source=modules/menu.sh
  source "$OPSFORGE_ROOT/modules/menu.sh"
  # Run the interactive controller in a conditional context so one failed
  # external operation does not terminate the entire console under `set -e`.
  if main_menu; then return 0; else opsforge_error 'The interactive session ended with an error.'; return 1; fi
}

opsforge_paths() {
  local base="${OPFORGE_HOME:-${HOME}/.local/share/opsforge}"
  export OPFORGE_CONFIG_DIR="${OPFORGE_CONFIG_DIR:-${HOME}/.config/opsforge}"
  export OPFORGE_DATA_DIR="${OPFORGE_DATA_DIR:-$base}"
  export OPFORGE_LOG_DIR="${OPFORGE_LOG_DIR:-${HOME}/.local/state/opsforge/log}"
  export OPFORGE_CONFIG="$OPFORGE_CONFIG_DIR/config.yml"
  mkdir -p "$OPFORGE_CONFIG_DIR"/{applications,databases,storage,backups,pipelines,schedules,secrets} \
    "$OPFORGE_DATA_DIR"/{state,deployments,operations,repositories,cache,releases} "$OPFORGE_LOG_DIR"
  chmod 700 "$OPFORGE_CONFIG_DIR" "$OPFORGE_CONFIG_DIR/secrets" "$OPFORGE_DATA_DIR" 2>/dev/null || true
}

opsforge_check_runtime() {
  local missing=()
  for bin in bash gum jq yq git curl flock; do command -v "$bin" >/dev/null 2>&1 || missing+=("$bin"); done
  if ((${#missing[@]})); then
    opsforge_warn "Missing recommended/required tools: ${missing[*]}"
    opsforge_warn "Install them with: curl -fsSL https://raw.githubusercontent.com/monirujjaman-dev/opsforge/main/install.sh | sudo bash -s -- --tools-only"
    opsforge_warn "(from a source checkout: ./bootstrap/install.sh) or see docs/installation.md"
    [[ "${OPFORGE_ALLOW_MISSING_DEPS:-0}" == 1 ]] || return 1
  fi
}

opsforge_doctor() {
  printf 'OpsForge system check\n=====================\n'
  printf 'Version: '; cat "$OPSFORGE_ROOT/VERSION"
  # Read os-release in a subshell so its NAME/VERSION_ID/etc. do not leak
  # into the caller's environment.
  # shellcheck source=/dev/null
  ( . /etc/os-release 2>/dev/null; printf 'OS: %s %s\n' "${NAME:-unknown}" "${VERSION_ID:-}" )
  printf 'Bash: %s\n' "${BASH_VERSION:-unknown}"
  for bin in gum jq yq git curl flock docker caddy restic pg_dump mysqldump mongodump sqlcmd systemctl systemd-analyze; do
    if command -v "$bin" >/dev/null 2>&1; then printf '  [OK] %s\n' "$bin"; else printf '  [--] %s (optional unless using related feature)\n' "$bin"; fi
  done
  printf 'Config: %s\nData: %s\nLogs: %s\n' "$OPFORGE_CONFIG_DIR" "$OPFORGE_DATA_DIR" "$OPFORGE_LOG_DIR"
}
