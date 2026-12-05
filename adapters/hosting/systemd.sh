#!/usr/bin/env bash
systemd_service_action() { local action=$1 unit=$2; case "$action" in start|stop|restart|status) systemctl "$action" "$unit";; *) return 2;; esac; }
