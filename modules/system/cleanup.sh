#!/usr/bin/env bash
# Disk cleanup: show what uses space, then clean selected categories with a
# confirmation and a report of the space each step freed.

CLEANUP_TMP_DAYS="${OPFORGE_CLEANUP_TMP_DAYS:-10}"
CLEANUP_JOURNAL_KEEP="${OPFORGE_CLEANUP_JOURNAL_KEEP:-14d}"

cleanup_menu() {
  while true; do
    local c; c="$(ui_menu 'Disk cleanup' 'Disk usage overview' 'Largest directories' 'Clean up disk space')" || return 0
    case "$c" in
      'Disk usage overview') ui_action "$c" cleanup_overview;;
      'Largest directories') ui_action "$c" cleanup_largest;;
      'Clean up disk space') ui_action "$c" cleanup_run;;
    esac
  done
}

system_pkg_manager() {
  local pm
  for pm in apt-get dnf yum zypper; do command -v "$pm" >/dev/null 2>&1 && { printf '%s' "$pm"; return 0; }; done
  return 1
}

# Bytes used under a path (0 when it does not exist or cannot be read).
cleanup_du_bytes() {
  local p="$1"; [[ -e "$p" ]] || { printf '0'; return 0; }
  system_root du -sb -- "$p" 2>/dev/null | awk '{ s += $1 } END { print s + 0 }'
}

cleanup_pkg_cache_dir() {
  case "$(system_pkg_manager)" in
    apt-get) printf '/var/cache/apt/archives';; dnf) printf '/var/cache/dnf';;
    yum) printf '/var/cache/yum';; zypper) printf '/var/cache/zypp/packages';; *) return 1;;
  esac
}

cleanup_tmp_dirs() { printf '%s\n' "${OPFORGE_CLEANUP_TMP_DIRS:-/tmp:/var/tmp}" | tr ':' '\n'; }

# Old temporary files: regular files neither modified nor read for N days.
cleanup_tmp_find() {
  local dirs=() d
  while IFS= read -r d; do [[ -d "$d" ]] && dirs+=("$d"); done < <(cleanup_tmp_dirs)
  ((${#dirs[@]})) || return 0
  system_root find "${dirs[@]}" -xdev -mindepth 1 -type f -mtime +"$CLEANUP_TMP_DAYS" -atime +"$CLEANUP_TMP_DAYS" "$@" 2>/dev/null || true
}

# Old kernels and packages nothing depends on any more, one name per line.
cleanup_old_packages() {
  case "$(system_pkg_manager)" in
    apt-get) apt-get -s autoremove --purge 2>/dev/null | awk '/^Remv /{ print $2 }';;
    dnf) local running; running="$(uname -r)"
      dnf -q repoquery --installonly --latest-limit=-2 2>/dev/null | grep -vF -- "$running" || true;;
    *) return 0;;
  esac
}

# Task registry. Each task: id, label, availability check, size estimate, action.
CLEANUP_TASKS=(pkgcache journal packages tmp docker)

cleanup_label() {
  case "$1" in
    pkgcache) printf 'Package manager cache';;
    journal) printf 'Journal logs older than %s' "$CLEANUP_JOURNAL_KEEP";;
    packages) printf 'Old kernels and unused packages';;
    tmp) printf 'Temporary files unused for %s days' "$CLEANUP_TMP_DAYS";;
    docker) printf 'Docker: stopped containers, unused networks, dangling images, build cache';;
  esac
}

cleanup_available() {
  case "$1" in
    pkgcache) cleanup_pkg_cache_dir >/dev/null;;
    journal) system_has_systemd && command -v journalctl >/dev/null 2>&1;;
    packages) [[ "$(system_pkg_manager)" =~ ^(apt-get|dnf)$ ]];;
    tmp) return 0;;
    docker) command -v docker >/dev/null 2>&1 && cleanup_docker info >/dev/null 2>&1;;
  esac
}

# Directory whose filesystem a task frees space on (used to measure it).
cleanup_path() {
  case "$1" in
    pkgcache) cleanup_pkg_cache_dir;; journal) printf '/var/log/journal';;
    packages) printf '/boot';; tmp) cleanup_tmp_dirs | head -1;;
    docker) printf '/var/lib/docker';;
  esac
}

# Rough reclaimable size as text, e.g. "312.0MiB" or "3 packages".
cleanup_estimate() {
  case "$1" in
    pkgcache) system_human_bytes "$(cleanup_du_bytes "$(cleanup_pkg_cache_dir)")";;
    journal) printf '%s in total' "$(system_human_bytes "$(cleanup_du_bytes /var/log/journal)")";;
    packages) printf '%s packages' "$(cleanup_old_packages | grep -c . || true)";;
    tmp) system_human_bytes "$(cleanup_tmp_find -printf '%s\n' | awk '{ s += $1 } END { print s + 0 }')";;
    docker) cleanup_docker system df --format '{{.Type}} {{.Reclaimable}}' 2>/dev/null | paste -sd ',' | sed 's/,/, /g';;
  esac
}

# Docker through the Docker module's wrapper when present (adds sudo when the
# socket is not reachable), otherwise directly.
cleanup_docker() {
  if declare -F docker_cli >/dev/null; then docker_cli "$@"; else docker "$@"; fi
}

cleanup_do() {
  case "$1" in
    pkgcache)
      case "$(system_pkg_manager)" in
        apt-get) system_root apt-get clean;; dnf) system_root dnf -q clean all;;
        yum) system_root yum -q clean all;; zypper) system_root zypper -q clean --all;;
      esac;;
    journal) system_root journalctl --vacuum-time="$CLEANUP_JOURNAL_KEEP";;
    packages)
      case "$(system_pkg_manager)" in
        apt-get) system_root env DEBIAN_FRONTEND=noninteractive apt-get -y autoremove --purge;;
        dnf) local pkgs=(); mapfile -t pkgs < <(cleanup_old_packages)
          ((${#pkgs[@]} == 0)) || system_root dnf -y remove "${pkgs[@]}";;
      esac;;
    tmp) cleanup_tmp_find -delete;;
    docker) cleanup_docker system prune -f;;
  esac
}

cleanup_overview() {
  printf 'Filesystems\n'
  df -hT -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null || df -h
  printf '\nWhat can be cleaned\n'
  local t
  for t in "${CLEANUP_TASKS[@]}"; do
    cleanup_available "$t" || continue
    printf '  %-62s %s\n' "$(cleanup_label "$t")" "$(cleanup_estimate "$t")"
  done
}

cleanup_largest() {
  local dir
  dir="$(ui_input 'Directory to measure' '/')" || return
  [[ -d "$dir" ]] || { ui_error "Not a directory: $dir"; return 2; }
  ui_info "Measuring $dir (this stays on one filesystem and can take a minute)..."
  system_root du -xh --max-depth=1 -- "$dir" 2>/dev/null | sort -rh | head -n 20
}

cleanup_run() {
  local t labels=() ids=() picked rc=0 line
  ui_info 'Checking what can be cleaned...'
  for t in "${CLEANUP_TASKS[@]}"; do
    cleanup_available "$t" || continue
    ids+=("$t"); labels+=("$(cleanup_label "$t") — $(cleanup_estimate "$t")")
  done
  ((${#ids[@]})) || { ui_info 'Nothing to clean on this machine.'; return 0; }
  ui_hints '↑/↓ move' 'space/x toggle' 'enter confirm' 'esc back'
  picked="$(gum choose --no-limit --header 'Choose what to clean' --selected '*' "${labels[@]}")" || rc=$?
  ui_nav_status "$rc" || return
  [[ -n "$picked" ]] || { ui_info 'Nothing selected.'; return "$UI_BACK"; }
  local chosen=() i
  while IFS= read -r line; do
    for i in "${!labels[@]}"; do [[ "${labels[$i]}" == "$line" ]] && chosen+=("${ids[$i]}"); done
  done <<< "$picked"
  printf '\n'
  for t in "${chosen[@]}"; do printf '  • %s\n' "$(cleanup_label "$t")"; done
  ui_confirm "Clean the ${#chosen[@]} selected item(s)?" || return "$UI_BACK"
  cleanup_execute "${chosen[@]}"
}

# Run tasks in order and report space freed by each and in total.
cleanup_execute() {
  local t path before after freed total=0 failed=0 joined
  joined="$(IFS=,; printf '%s' "$*")"
  for t in "$@"; do
    path="$(cleanup_path "$t")"; [[ -e "$path" ]] || path=/
    before="$(system_avail_bytes "$path")"
    printf '\n'; ui_info "$(cleanup_label "$t")..."
    if opsforge_run "cleanup-$t" cleanup_do "$t"; then
      after="$(system_avail_bytes "$path")"; freed=$(( ${after:-0} - ${before:-0} )); ((freed > 0)) || freed=0
      total=$((total + freed))
      ui_success "$(cleanup_label "$t"): freed $(system_human_bytes "$freed")."
    else
      failed=$((failed + 1)); ui_error "$(cleanup_label "$t") failed."
    fi
  done
  printf '\n'
  ui_success "Total space freed: $(system_human_bytes "$total")."
  if ((failed == 0)); then opsforge_audit "disk-cleanup:$joined:$total" success; return 0; fi
  opsforge_audit "disk-cleanup:$joined:$total" failure
  return 1
}
