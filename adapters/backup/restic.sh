#!/usr/bin/env bash
restic_adapter_init() { restic init; }
restic_adapter_backup() { restic backup "$@"; }
restic_adapter_snapshots() { restic snapshots; }
restic_adapter_restore() { local snapshot=$1 target=$2; restic restore "$snapshot" --target "$target"; }
