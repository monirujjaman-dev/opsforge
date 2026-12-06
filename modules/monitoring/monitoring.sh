#!/usr/bin/env bash
monitoring_menu() { ui_action 'Snapshot' monitoring_snapshot; }
monitoring_snapshot() {
  printf '\nCPU load: '; uptime
  printf '\nMemory:\n'; free -h
  printf '\nDisk:\n'; df -hT -x tmpfs -x devtmpfs
  printf '\nDocker containers:\n'; docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null || echo 'Docker unavailable'
  printf '\nTop processes:\n'; ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -10
}
