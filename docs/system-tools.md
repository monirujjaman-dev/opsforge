# System tools

Main menu → **System tools**. Every change runs as root (through `sudo` when OpsForge is not run as root), asks before anything that takes a service down or deletes data, and is written to the audit log.

## Services

Browse all, running or failed systemd services with a type-to-filter list. For a service: status, start, stop, restart, reload, enable or disable at boot (optionally starting or stopping it now), the last 500 journal lines, or follow its logs. Stopping, disabling, and restarting the SSH service ask for confirmation, with a warning about being locked out. A failed action shows the unit's last journal lines.

## Swap

- Show RAM, swap areas and swappiness.
- Create or resize a swap file (default `/swapfile`). The suggested size follows RAM: twice RAM up to 2 GiB, equal to RAM up to 8 GiB, otherwise 4 GiB. OpsForge checks free disk space (keeping 512 MiB free), refuses btrfs and ZFS, turns the old file off before resizing, uses `fallocate` (falling back to `dd`), sets mode 600, and adds one `/etc/fstab` line.
- Remove the swap file and its fstab line (the previous fstab is kept as `/etc/fstab.opsforge.bak`).
- Set swappiness (0–100), applied now and kept in `/etc/sysctl.d/99-opsforge-swap.conf`.

## Disk cleanup

- **Disk usage overview**: filesystems plus how much each cleanup would reclaim.
- **Largest directories**: `du` one level deep on one filesystem.
- **Clean up disk space**: pick any of the items below (all are preselected), confirm, and OpsForge reports the space each step freed and the total.

| Item | What runs |
|------|-----------|
| Package manager cache | `apt-get clean`, `dnf clean all`, `yum clean all` or `zypper clean --all` |
| Journal logs | `journalctl --vacuum-time=14d` (`OPFORGE_CLEANUP_JOURNAL_KEEP`) |
| Old kernels and unused packages | `apt-get autoremove --purge`; on dnf, removes all but the two newest install-only packages and never the running kernel |
| Temporary files | files in `/tmp` and `/var/tmp` neither modified nor read for 10 days (`OPFORGE_CLEANUP_TMP_DAYS`) |
| Docker | `docker system prune -f` (no volumes, no tagged images), only when Docker is reachable |

## Timezone & time sync

Show `timedatectl` status (and `chronyc tracking` when chrony is installed), pick a timezone from a type-to-filter list, turn NTP sync on or off, or sync now (`chronyc makestep`, or a restart of `systemd-timesyncd` and a wait of up to 15 seconds for sync).

Services and timezone need systemd; inside containers without systemd they say so instead of failing.
