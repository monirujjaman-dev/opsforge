#!/usr/bin/env bash
server_overview() {
  ui_header 'Server overview'
  printf 'Hostname: %s\n' "$(hostname)"
  # shellcheck source=/dev/null
  . /etc/os-release 2>/dev/null || true
  printf 'OS: %s\nKernel: %s\nUptime: %s\n' "${PRETTY_NAME:-unknown}" "$(uname -r)" "$(uptime -p 2>/dev/null || true)"
  printf '\nCPU\n'; nproc 2>/dev/null || true; lscpu 2>/dev/null | grep -E 'Model name|CPU\(s\)' | head -2 || true
  printf '\nMemory\n'; free -h 2>/dev/null || true
  printf '\nDisk\n'; df -hT -x tmpfs -x devtmpfs 2>/dev/null || df -h
  printf '\nDocker: '; docker info --format '{{.ServerVersion}}' 2>/dev/null || echo unavailable
  ui_pause
}
server_services() { systemctl --no-pager --type=service --state=running 2>/dev/null | gum pager || true; }
server_menu() {
  while true; do
    local c; c="$(ui_choose 'Server management' 'Overview' 'Running services' 'Listening ports' 'Disk usage' 'Back')" || return
    case "$c" in Overview) server_overview;; 'Running services') server_services;; 'Listening ports') ss -lntup 2>/dev/null | gum pager || true;; 'Disk usage') df -hT | gum pager;; Back) return;; esac
  done
}
