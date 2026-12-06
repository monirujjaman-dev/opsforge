#!/usr/bin/env bats
# System tools: services, swap, disk cleanup and timezone. Every system
# command (systemctl, swapon, timedatectl, ...) is a stub that records its
# arguments, so nothing on the test machine changes.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" NO_COLOR=1 CMD_LOG="$TEST_TMP/cmd.log" GUM_LOG="$TEST_TMP/gum.log"
  export OPFORGE_LOG_DIR="$TEST_TMP/log" OPFORGE_SYSTEMD_RUN_DIR="$TEST_TMP"
  export STUB_RC=0 STUB_CHOICE='' STUB_VALUE='' STUB_CONFIRM_RC=0
  mkdir -p "$TEST_TMP/bin" "$OPFORGE_LOG_DIR"
  cat > "$TEST_TMP/bin/gum" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GUM_LOG"
case "$1" in
  style) printf '%s\n' "${@: -1}";;
  choose|filter) [[ "$1" != filter ]] || cat >/dev/null; [[ "$STUB_RC" == 0 ]] || exit "$STUB_RC"; printf '%s\n' "$STUB_CHOICE";;
  input) [[ "$STUB_RC" == 0 ]] || exit "$STUB_RC"; printf '%s\n' "$STUB_VALUE";;
  confirm) exit "$STUB_CONFIRM_RC";;
  pager) cat;;
esac
STUB
  # Recording stub: logs "name args" and prints $STUB_OUT_<name> if set.
  local c
  for c in systemctl journalctl swapon swapoff mkswap sysctl timedatectl apt-get dnf chronyc; do
    cat > "$TEST_TMP/bin/$c" <<STUB
#!/usr/bin/env bash
printf '%s %s\n' "$c" "\$*" >> "\$CMD_LOG"
var="STUB_OUT_${c//-/_}"
[[ -z "\${!var:-}" ]] || printf '%s\n' "\${!var}"
exit "\${STUB_EXIT_${c//-/_}:-0}"
STUB
  done
  cat > "$TEST_TMP/bin/fallocate" <<'STUB'
#!/usr/bin/env bash
printf 'fallocate %s\n' "$*" >> "$CMD_LOG"
truncate -s "${2%M}M" "${@: -1}"
STUB
  printf '#!/usr/bin/env bash\n[[ "$1" == -- ]] && shift\nexec "$@"\n' > "$TEST_TMP/bin/sudo"
  chmod +x "$TEST_TMP/bin/"*
  export PATH="$TEST_TMP/bin:$PATH"
  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/executor.sh"
  source "$ROOT/ui/ui.sh"
  source "$ROOT/modules/system/system.sh"
  ui_pause() { :; }
  clear() { :; }
}

teardown() { rm -rf "$TEST_TMP"; }

# --- services --------------------------------------------------------------

@test "services table merges loaded units with unit files and filters by state" {
  export STUB_OUT_systemctl=''
  systemctl() {
    case "$1" in
      list-units) printf '%s\n' 'nginx.service loaded active running A high performance web server' \
        'cron.service loaded failed failed Regular background program processing daemon';;
      list-unit-files) printf '%s\n' 'nginx.service enabled enabled' 'cron.service enabled enabled' \
        'redis.service disabled enabled' 'getty@.service enabled enabled';;
    esac
  }
  run services_table all
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [[ "$output" == *$'nginx.service\tactive\trunning\tenabled\tA high performance web server'* ]]
  [[ "$output" == *$'redis.service\tinactive\tdead\tdisabled'* ]]
  [[ "$output" != *'getty@.service'* ]]
  run services_table running
  [ "$output" = $'nginx.service\tactive\trunning\tenabled\tA high performance web server' ]
  run services_table failed
  [[ "$output" == cron.service* ]]
  [ "${#lines[@]}" -eq 1 ]
}

@test "unit names are validated and normalised" {
  services_valid_name nginx.service
  services_valid_name php8.2-fpm
  services_valid_name 'getty@tty1.service'
  ! services_valid_name '--now'
  ! services_valid_name 'a;rm -rf /'
  ! services_valid_name 'a b'
  [ "$(services_unit nginx)" = nginx.service ]
  [ "$(services_unit php8.2-fpm)" = php8.2-fpm.service ]
  [ "$(services_unit docker.socket)" = docker.socket ]
}

@test "restart runs systemctl as root without asking" {
  run services_control restart nginx
  [ "$status" -eq 0 ]
  grep -qx 'systemctl restart -- nginx.service' "$CMD_LOG"
  ! grep -q '^confirm' "$GUM_LOG"
}

@test "stop asks first and does nothing when answered No" {
  STUB_CONFIRM_RC=1
  run services_control stop nginx
  [ "$status" -eq "$UI_BACK" ]
  ! grep -q 'systemctl stop' "$CMD_LOG"
  STUB_CONFIRM_RC=0
  run services_control stop nginx
  [ "$status" -eq 0 ]
  grep -qx 'systemctl stop -- nginx.service' "$CMD_LOG"
}

@test "restarting SSH warns and needs confirmation" {
  STUB_CONFIRM_RC=1
  run services_control restart sshd
  [ "$status" -eq "$UI_BACK" ]
  [[ "$output" == *'locked out'* ]]
  ! grep -q 'systemctl restart' "$CMD_LOG"
}

@test "enable adds --now only when the user also wants it started" {
  run services_control enable redis
  grep -qx 'systemctl enable --now -- redis.service' "$CMD_LOG"
  : > "$CMD_LOG"; STUB_CONFIRM_RC=1
  run services_control enable redis
  grep -qx 'systemctl enable -- redis.service' "$CMD_LOG"
}

@test "a failed systemctl call reports the error and shows the unit's journal" {
  export STUB_EXIT_systemctl=1
  run services_control restart nginx
  [ "$status" -ne 0 ]
  [[ "$output" == *'systemctl restart nginx.service failed'* ]]
  grep -q 'journalctl -u nginx.service -n 15' "$CMD_LOG"
  grep -q 'service-restart:nginx.service result=failure' "$OPFORGE_LOG_DIR/audit.log"
}

@test "services need systemd" {
  OPFORGE_SYSTEMD_RUN_DIR="$TEST_TMP/missing"
  run system_require_systemd
  [ "$status" -ne 0 ]
  [[ "$output" == *'needs systemd'* ]]
}

# --- swap ------------------------------------------------------------------

@test "swap sizes parse M and G and reject bad input" {
  [ "$(swap_size_mib 2G)" = 2048 ]
  [ "$(swap_size_mib 512m)" = 512 ]
  [ "$(swap_size_mib 1GiB)" = 1024 ]
  [ "$(swap_size_mib 4)" = 4096 ]
  ! swap_size_mib 0
  ! swap_size_mib -1G
  ! swap_size_mib 1.5G
  ! swap_size_mib lots
}

@test "suggested swap size follows installed RAM" {
  [ "$(swap_suggest_size 1000000)" = 2G ]
  [ "$(swap_suggest_size 2097152)" = 4G ]
  [ "$(swap_suggest_size 4194304)" = 4G ]
  [ "$(swap_suggest_size 16777216)" = 4G ]
}

@test "fstab entry is added once and removed cleanly with a backup" {
  export OPFORGE_FSTAB="$TEST_TMP/fstab"
  printf 'UUID=abc / ext4 defaults 0 1\n' > "$OPFORGE_FSTAB"
  swap_fstab_add /swapfile
  swap_fstab_add /swapfile
  [ "$(grep -c '^/swapfile none swap sw 0 0$' "$OPFORGE_FSTAB")" -eq 1 ]
  swap_fstab_remove /swapfile
  [ "$(cat "$OPFORGE_FSTAB")" = 'UUID=abc / ext4 defaults 0 1' ]
  grep -q '^/swapfile' "$OPFORGE_FSTAB.opsforge.bak"
}

@test "creating a swap file allocates, formats, enables and persists it" {
  export OPFORGE_SWAPFILE="$TEST_TMP/swapfile" OPFORGE_FSTAB="$TEST_TMP/fstab" OPFORGE_PROC="$TEST_TMP/proc"
  mkdir -p "$OPFORGE_PROC"; printf 'MemTotal: 1000000 kB\n' > "$OPFORGE_PROC/meminfo"; : > "$OPFORGE_FSTAB"
  system_avail_bytes() { echo $((10 * 1024 * 1024 * 1024)); }
  STUB_VALUE=1M
  run swap_create
  [ "$status" -eq 0 ]
  grep -q "^fallocate -l 1M -- $OPFORGE_SWAPFILE$" "$CMD_LOG"
  grep -qx "mkswap -- $OPFORGE_SWAPFILE" "$CMD_LOG"
  grep -qx "swapon -- $OPFORGE_SWAPFILE" "$CMD_LOG"
  [ "$(stat -c %a "$OPFORGE_SWAPFILE")" = 600 ]
  grep -qx "$OPFORGE_SWAPFILE none swap sw 0 0" "$OPFORGE_FSTAB"
  grep -q 'suggested for this RAM: 2G' "$GUM_LOG"
}

@test "resizing turns the old swap file off first" {
  export OPFORGE_SWAPFILE="$TEST_TMP/swapfile" OPFORGE_FSTAB="$TEST_TMP/fstab" OPFORGE_PROC="$TEST_TMP/proc"
  mkdir -p "$OPFORGE_PROC"; printf 'MemTotal: 1000000 kB\n' > "$OPFORGE_PROC/meminfo"; : > "$OPFORGE_FSTAB"
  truncate -s 1M "$OPFORGE_SWAPFILE"
  export STUB_OUT_swapon="$OPFORGE_SWAPFILE"
  system_avail_bytes() { echo $((10 * 1024 * 1024 * 1024)); }
  STUB_VALUE=2M
  run swap_create
  [ "$status" -eq 0 ]
  [ "$(grep -n "swapoff -- $OPFORGE_SWAPFILE" "$CMD_LOG" | cut -d: -f1)" -lt "$(grep -n 'fallocate' "$CMD_LOG" | cut -d: -f1)" ]
  [ "$(stat -c %s "$OPFORGE_SWAPFILE")" -eq $((2 * 1048576)) ]
  grep -q 'Resize swap file' "$GUM_LOG"
}

@test "swap creation refuses a size that does not fit on disk" {
  export OPFORGE_SWAPFILE="$TEST_TMP/swapfile" OPFORGE_PROC="$TEST_TMP/proc"
  mkdir -p "$OPFORGE_PROC"; printf 'MemTotal: 1000000 kB\n' > "$OPFORGE_PROC/meminfo"
  system_avail_bytes() { echo $((1024 * 1048576)); }
  STUB_VALUE=1G
  run swap_create
  [ "$status" -eq 1 ]
  [[ "$output" == *'Not enough free disk space'* ]]
  [ ! -e "$CMD_LOG" ] || ! grep -q fallocate "$CMD_LOG"
}

@test "removing swap turns it off, drops the fstab line and deletes the file" {
  export OPFORGE_SWAPFILE="$TEST_TMP/swapfile" OPFORGE_FSTAB="$TEST_TMP/fstab"
  touch "$OPFORGE_SWAPFILE"; printf '%s none swap sw 0 0\n' "$OPFORGE_SWAPFILE" > "$OPFORGE_FSTAB"
  export STUB_OUT_swapon="$OPFORGE_SWAPFILE"
  run swap_remove
  [ "$status" -eq 0 ]
  grep -qx "swapoff -- $OPFORGE_SWAPFILE" "$CMD_LOG"
  [ ! -e "$OPFORGE_SWAPFILE" ]
  [ ! -s "$OPFORGE_FSTAB" ]
}

@test "swappiness is validated, applied and persisted" {
  export OPFORGE_SYSCTL_CONF="$TEST_TMP/99-swap.conf" OPFORGE_PROC="$TEST_TMP/proc"
  STUB_VALUE=101
  run swap_set_swappiness
  [ "$status" -eq 2 ]
  [ ! -e "$OPFORGE_SYSCTL_CONF" ]
  STUB_VALUE=10
  run swap_set_swappiness
  [ "$status" -eq 0 ]
  grep -qx 'sysctl -q -w vm.swappiness=10' "$CMD_LOG"
  grep -qx 'vm.swappiness = 10' "$OPFORGE_SYSCTL_CONF"
}

# --- disk cleanup ----------------------------------------------------------

@test "old temporary files are found and deleted; recent ones stay" {
  export OPFORGE_CLEANUP_TMP_DIRS="$TEST_TMP/t1:$TEST_TMP/t2"
  mkdir -p "$TEST_TMP/t1/sub" "$TEST_TMP/t2"
  printf 'old' > "$TEST_TMP/t1/sub/old"; touch -d '30 days ago' "$TEST_TMP/t1/sub/old"
  printf 'new' > "$TEST_TMP/t2/new"
  run cleanup_tmp_find -print
  [ "$output" = "$TEST_TMP/t1/sub/old" ]
  [ "$(cleanup_estimate tmp)" = 3B ]
  cleanup_do tmp
  [ ! -e "$TEST_TMP/t1/sub/old" ]
  [ -e "$TEST_TMP/t2/new" ]
}

@test "cleanup reports space freed by each step and in total" {
  echo 1000000 > "$TEST_TMP/avail"
  system_avail_bytes() { cat "$TEST_TMP/avail"; }
  cleanup_do() { echo "ran $1" >> "$CMD_LOG"; echo $(( $(cat "$TEST_TMP/avail") + 2097152 )) > "$TEST_TMP/avail"; }
  run cleanup_execute pkgcache journal
  [ "$status" -eq 0 ]
  grep -qx 'ran pkgcache' "$CMD_LOG"
  grep -qx 'ran journal' "$CMD_LOG"
  [[ "$output" == *'Package manager cache: freed 2.0MiB'* ]]
  [[ "$output" == *'Total space freed: 4.0MiB'* ]]
  grep -q 'action=disk-cleanup:pkgcache,journal:4194304 result=success' "$OPFORGE_LOG_DIR/audit.log"
}

@test "cleanup runs only the selected items and nothing when not confirmed" {
  cleanup_available() { [[ "$1" == pkgcache || "$1" == tmp ]]; }
  cleanup_estimate() { echo 1MiB; }
  cleanup_execute() { echo "execute $*" >> "$CMD_LOG"; }
  STUB_CHOICE="Package manager cache — 1MiB"
  run cleanup_run
  [ "$status" -eq 0 ]
  grep -qx 'execute pkgcache' "$CMD_LOG"
  grep -q -- "--no-limit --header Choose what to clean --selected \*" "$GUM_LOG"
  : > "$CMD_LOG"; STUB_CONFIRM_RC=1
  run cleanup_run
  [ "$status" -eq "$UI_BACK" ]
  [ ! -s "$CMD_LOG" ]
}

@test "apt cleanup uses apt-get clean and autoremove --purge" {
  system_pkg_manager() { printf apt-get; }
  cleanup_do pkgcache
  cleanup_do packages
  grep -qx 'apt-get clean' "$CMD_LOG"
  grep -qx 'apt-get -y autoremove --purge' "$CMD_LOG"
}

@test "dnf old-kernel cleanup never removes the running kernel" {
  system_pkg_manager() { printf dnf; }
  export STUB_OUT_dnf="kernel-core-$(uname -r)"$'\n'"kernel-core-5.0.0-old"
  run cleanup_old_packages
  [ "$output" = 'kernel-core-5.0.0-old' ]
}

# --- timezone --------------------------------------------------------------

@test "timezone is set from the list after confirmation" {
  export STUB_OUT_timedatectl=$'Asia/Dhaka\nEurope/London\nUTC'
  STUB_CHOICE='Asia/Dhaka'
  run timezone_set
  [ "$status" -eq 0 ]
  grep -qx 'timedatectl set-timezone Asia/Dhaka' "$CMD_LOG"
}

@test "an unknown timezone is rejected" {
  export STUB_OUT_timedatectl=$'Asia/Dhaka\nUTC'
  STUB_CHOICE='Mars/Olympus'
  run timezone_set
  [ "$status" -eq 2 ]
  ! grep -q set-timezone "$CMD_LOG"
}

@test "turning NTP off asks first; on does not" {
  STUB_CONFIRM_RC=1
  run timezone_ntp false
  [ "$status" -eq "$UI_BACK" ]
  ! grep -q set-ntp "$CMD_LOG"
  run timezone_ntp true
  [ "$status" -eq 0 ]
  grep -qx 'timedatectl set-ntp true' "$CMD_LOG"
}

# --- menu ------------------------------------------------------------------

@test "main menu offers System tools" {
  grep -q "'System tools') ui_open 'System tools' system_menu" "$ROOT/modules/menu.sh"
  STUB_CHOICE='Swap'; STUB_RC=0
  run ui_menu 'System tools' 'Services' 'Swap' 'Disk cleanup' 'Timezone & time sync'
  [ "${lines[-1]}" = Swap ]
}
