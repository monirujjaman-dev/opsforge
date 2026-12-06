#!/usr/bin/env bash
# Swap: show usage, create or resize a swap file, remove it, and tune swappiness.
# Paths can be overridden for testing.
swap_file() { printf '%s' "${OPFORGE_SWAPFILE:-/swapfile}"; }
swap_fstab() { printf '%s' "${OPFORGE_FSTAB:-/etc/fstab}"; }
swap_sysctl_conf() { printf '%s' "${OPFORGE_SYSCTL_CONF:-/etc/sysctl.d/99-opsforge-swap.conf}"; }
swap_proc() { printf '%s' "${OPFORGE_PROC:-/proc}"; }

swap_menu() {
  while true; do
    local c; c="$(UI_MENU_INTRO="$(swap_summary)" ui_menu 'Swap' 'Show swap usage' 'Create or resize swap file' 'Remove swap file' 'Set swappiness')" || return 0
    case "$c" in
      'Show swap usage') ui_action "$c" swap_show;;
      'Create or resize swap file') ui_action "$c" swap_create;;
      'Remove swap file') ui_action "$c" swap_remove;;
      'Set swappiness') ui_action "$c" swap_set_swappiness;;
    esac
  done
}

swap_swappiness() { cat "$(swap_proc)/sys/vm/swappiness" 2>/dev/null || printf 'unknown'; }

# Total swap and RAM in KiB, from /proc/meminfo.
swap_meminfo_kib() { awk -v k="$1:" '$1 == k { print $2; exit }' "$(swap_proc)/meminfo" 2>/dev/null; }

swap_summary() {
  local total free
  total="$(swap_meminfo_kib SwapTotal)"; free="$(swap_meminfo_kib SwapFree)"
  if [[ -z "$total" || "$total" == 0 ]]; then
    printf '  %s none  %s %s' "$(ui_dim 'Swap')" "$(ui_dim '· Swappiness')" "$(swap_swappiness)"
  else
    printf '  %s %s used of %s  %s %s' "$(ui_dim 'Swap')" "$(system_human_bytes $(((total - free) * 1024)))" \
      "$(system_human_bytes $((total * 1024)))" "$(ui_dim '· Swappiness')" "$(swap_swappiness)"
  fi
}

swap_show() {
  printf 'Memory and swap\n'; free -h 2>/dev/null || true
  printf '\nActive swap areas\n'
  if [[ -n "$(swapon --show --noheadings 2>/dev/null)" ]]; then swapon --show 2>/dev/null; else printf '  none\n'; fi
  printf '\nSwappiness: %s (0-100; lower keeps more in RAM)\n' "$(swap_swappiness)"
}

# Suggested swap size for the installed RAM: 2x up to 2 GiB, equal up to
# 8 GiB, otherwise 4 GiB. Printed as e.g. "2G".
swap_suggest_size() {
  local ram_kib="${1:-0}" gib
  gib=$(( (ram_kib + 1048575) / 1048576 ))
  if ((gib <= 2)); then printf '%sG' $((gib * 2))
  elif ((gib <= 8)); then printf '%sG' "$gib"
  else printf '4G'; fi
}

# Parse "512M", "2G" or "2" (GiB) into MiB. Fails on anything else or zero.
swap_size_mib() {
  local v="${1^^}"
  v="${v%B}"; v="${v%I}"
  [[ "$v" =~ ^([0-9]+)([MG]?)$ ]] || return 1
  local n="${BASH_REMATCH[1]}" unit="${BASH_REMATCH[2]:-G}"
  ((10#$n > 0)) || return 1
  if [[ "$unit" == G ]]; then printf '%s' $((10#$n * 1024)); else printf '%s' $((10#$n)); fi
}

swap_is_active() { swapon --show=NAME --noheadings 2>/dev/null | grep -qxF -- "$1"; }

# Add the swap file to fstab once; leaves other lines untouched.
swap_fstab_add() {
  local file="$1" fstab; fstab="$(swap_fstab)"
  awk -v f="$file" '$1 == f && $3 == "swap" { found = 1 } END { exit !found }' "$fstab" 2>/dev/null && return 0
  printf '%s none swap sw 0 0\n' "$file" | system_root tee -a "$fstab" >/dev/null
}

# Remove the swap file's fstab entry, keeping a backup of the old file.
swap_fstab_remove() {
  local file="$1" fstab tmp; fstab="$(swap_fstab)"
  [[ -f "$fstab" ]] || return 0
  awk -v f="$file" '$1 == f && $3 == "swap" { found = 1 } END { exit !found }' "$fstab" || return 0
  tmp="$(mktemp)"
  awk -v f="$file" '!($1 == f && $3 == "swap")' "$fstab" > "$tmp"
  system_root cp -p -- "$fstab" "$fstab.opsforge.bak"
  system_root tee "$fstab" < "$tmp" >/dev/null
  rm -f -- "$tmp"
}

swap_create() {
  local file size mib suggest fstype avail_mib current_mib=0
  file="$(swap_file)"
  suggest="$(swap_suggest_size "$(swap_meminfo_kib MemTotal)")"
  [[ ! -f "$file" ]] || current_mib=$(( $(stat -c %s -- "$file") / 1048576 ))
  ((current_mib == 0)) || ui_info "Current swap file $file is $(system_human_bytes $((current_mib * 1048576)))."
  size="$(ui_input "Swap file size, e.g. 1G or 512M (suggested for this RAM: $suggest)" "$suggest")" || return
  mib="$(swap_size_mib "$size")" || { ui_error "Not a valid size: $size. Use a number followed by M or G."; return 2; }
  fstype="$(df -P --output=fstype -- "$(dirname -- "$file")" 2>/dev/null | awk 'NR==2')"
  if [[ "$fstype" == btrfs || "$fstype" == zfs ]]; then
    ui_error "$file is on $fstype, where a plain swap file does not work. Create swap on another filesystem or a partition."
    return 1
  fi
  avail_mib=$(( $(system_avail_bytes "$(dirname -- "$file")") / 1048576 + current_mib ))
  if ((mib + 512 > avail_mib)); then
    ui_error "Not enough free disk space: $mib MiB requested, $avail_mib MiB available (512 MiB is kept free)."
    return 1
  fi
  local verb='Create'
  ((current_mib == 0)) || verb='Resize'
  ui_confirm "$verb swap file $file to $mib MiB?" || return "$UI_BACK"
  if swap_is_active "$file"; then
    ui_info "Turning off $file (its pages move back to RAM; this can take a while)..."
    opsforge_run swap-off system_root swapoff -- "$file" || { ui_error "swapoff failed. Free some RAM and try again."; return 1; }
  fi
  system_root rm -f -- "$file"
  ui_info "Allocating $mib MiB..."
  if ! system_root fallocate -l "${mib}M" -- "$file" 2>/dev/null; then
    system_root dd if=/dev/zero of="$file" bs=1M count="$mib" status=none || { system_root rm -f -- "$file"; ui_error 'Could not allocate the swap file.'; return 1; }
  fi
  system_root chmod 600 -- "$file"
  opsforge_run swap-mkswap system_root mkswap -- "$file" >/dev/null || { ui_error 'mkswap failed.'; return 1; }
  opsforge_run swap-on system_root swapon -- "$file" || { ui_error 'swapon failed.'; return 1; }
  swap_fstab_add "$file"
  opsforge_audit "swap-create:$mib" success
  ui_success "Swap file $file is active ($mib MiB) and listed in $(swap_fstab) for reboots."
  swapon --show 2>/dev/null || true
}

swap_remove() {
  local file; file="$(swap_file)"
  if [[ ! -e "$file" ]] && ! swap_is_active "$file"; then ui_info "There is no swap file at $file."; return 0; fi
  ui_confirm "Turn off and delete $file?" || return "$UI_BACK"
  if swap_is_active "$file"; then
    ui_info 'Turning off swap (its pages move back to RAM)...'
    opsforge_run swap-off system_root swapoff -- "$file" || { ui_error 'swapoff failed, probably not enough free RAM. Nothing was changed.'; return 1; }
  fi
  swap_fstab_remove "$file"
  system_root rm -f -- "$file"
  opsforge_audit swap-remove success
  ui_success "Removed $file and its $(swap_fstab) entry."
}

swap_valid_swappiness() { [[ "$1" =~ ^[0-9]{1,3}$ ]] && ((10#$1 <= 100)); }

swap_set_swappiness() {
  local v conf; conf="$(swap_sysctl_conf)"
  ui_info "Current swappiness: $(swap_swappiness). 10 suits most servers, 60 is the kernel default."
  v="$(ui_input 'Swappiness (0-100)' '10')" || return
  swap_valid_swappiness "$v" || { ui_error "Swappiness must be a whole number from 0 to 100."; return 2; }
  v=$((10#$v))
  opsforge_run swap-swappiness system_root sysctl -q -w "vm.swappiness=$v" || { ui_error 'sysctl failed.'; return 1; }
  printf '# Managed by OpsForge\nvm.swappiness = %s\n' "$v" | system_root tee "$conf" >/dev/null
  opsforge_audit "swap-swappiness:$v" success
  ui_success "Swappiness is now $v and is kept across reboots in $conf."
}
