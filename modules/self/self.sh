#!/usr/bin/env bash
# Self-management: `opsforge update` and `opsforge uninstall`.
#
# Both work on the tree OpsForge is running from ($OPSFORGE_ROOT). Steps that
# touch a directory the current user cannot write (for example /opt/opsforge
# and /usr/local/bin from the public installer) run through sudo; everything
# else runs as the current user so that configuration paths stay theirs.

opsforge_self_repository() { printf '%s' "${OPFORGE_REPOSITORY:-monirujjaman-dev/opsforge}"; }
opsforge_self_current_version() { tr -d '[:space:]' < "$OPSFORGE_ROOT/VERSION"; }

# Run "$@" directly when DIR is writable, otherwise through sudo.
opsforge_self_priv() {
  local dir="$1"; shift
  if [[ -w "$dir" ]]; then "$@"; else opsforge_sudo "$@"; fi
}

# Ask a yes/no question. Honours --yes (OPFORGE_ASSUME_YES=1); without a
# terminal it refuses rather than guessing.
opsforge_self_confirm() {
  local prompt="$1" reply
  [[ "${OPFORGE_ASSUME_YES:-0}" == 1 ]] && return 0
  if [[ ! -t 0 ]]; then opsforge_error "No terminal to confirm: $prompt Re-run with --yes."; return 1; fi
  if command -v gum >/dev/null 2>&1; then gum confirm --default=false "$prompt"; return; fi
  read -r -p "$prompt [y/N] " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# Refuse to treat obviously wrong directories as an OpsForge installation.
opsforge_self_check_tree() {
  local root="$1"
  case "$root" in
    ''|/|/bin|/boot|/etc|/home|/opt|/root|/usr|/usr/local|/usr/local/bin|/var|"$HOME")
      opsforge_error "Refusing to manage unsafe installation path: ${root:-<empty>}"; return 1;;
  esac
  [[ -f "$root/opsforge.sh" && -f "$root/VERSION" && -d "$root/core" ]] ||
    { opsforge_error "$root does not look like an OpsForge installation."; return 1; }
}

# Print the launchers (symlinks) that point at this installation.
opsforge_self_launchers() {
  local target candidate seen=''
  target="$(readlink -f -- "$OPSFORGE_ROOT/opsforge.sh")"
  for candidate in "${OPFORGE_BIN_DIR:-/usr/local/bin}/opsforge" "$HOME/.local/bin/opsforge"; do
    [[ -L "$candidate" ]] || continue
    [[ "$(readlink -f -- "$candidate")" == "$target" ]] || continue
    [[ "$seen" == *"|$candidate|"* ]] && continue
    seen+="|$candidate|"
    printf '%s\n' "$candidate"
  done
}

# True when version $1 is newer than $2 (both without a leading v).
opsforge_self_version_gt() {
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" == "$1" ]]
}

opsforge_self_latest_tag() {
  local repo tag
  repo="$(opsforge_self_repository)"
  tag="$(curl -fsSL --retry 3 "https://api.github.com/repos/${repo}/releases/latest" | jq -r '.tag_name // empty')" || true
  [[ -n "$tag" ]] || { opsforge_error "Could not resolve the latest release of $repo."; return 1; }
  printf '%s' "$tag"
}

opsforge_self_valid_tag() { [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]]; }

# Download release TAG into WORK, verify it the same way install.sh does and
# unpack it to WORK/unpack.
opsforge_self_fetch_release() {
  local tag="$1" work="$2" repo base archive expected actual
  repo="$(opsforge_self_repository)"
  base="https://github.com/${repo}/releases/download/${tag}"
  archive="opsforge-${tag}.tar.gz"
  opsforge_info "Downloading OpsForge ${tag} from ${repo}..."
  curl -fsSL --retry 3 "$base/$archive" -o "$work/$archive" || { opsforge_error "Could not download $archive."; return 1; }
  curl -fsSL --retry 3 "$base/SHA256SUMS" -o "$work/SHA256SUMS" || { opsforge_error 'Could not download SHA256SUMS.'; return 1; }
  expected="$(awk -v f="$archive" '($2 == f || $2 == "*" f) && length($1) == 64 && $1 ~ /^[0-9a-fA-F]+$/ { print tolower($1); exit }' "$work/SHA256SUMS")"
  [[ -n "$expected" ]] || { opsforge_error "Checksum entry for $archive is missing."; return 1; }
  actual="$(sha256sum "$work/$archive" | awk '{ print tolower($1) }')"
  [[ "$actual" == "$expected" ]] || { opsforge_error "Checksum mismatch for $archive. Nothing was changed."; return 1; }
  if tar -tzf "$work/$archive" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then opsforge_error 'Archive contains an unsafe path.'; return 1; fi
  mkdir "$work/unpack"
  tar -xzf "$work/$archive" -C "$work/unpack" --no-same-owner || { opsforge_error 'Could not unpack the archive.'; return 1; }
  [[ -f "$work/unpack/opsforge.sh" && -f "$work/unpack/VERSION" && -d "$work/unpack/core" ]] ||
    { opsforge_error 'Downloaded archive does not contain an OpsForge source tree.'; return 1; }
  [[ "$(tr -d '[:space:]' < "$work/unpack/VERSION")" == "${tag#v}" ]] ||
    { opsforge_error 'Archive version does not match the release tag.'; return 1; }
}

# Replace $OPSFORGE_ROOT with the tree in SOURCE. The old tree is kept until
# the new one is in place, and put back if the swap fails.
opsforge_self_swap() {
  local source="$1" root="$OPSFORGE_ROOT" parent name stage previous
  parent="$(dirname -- "$root")"; name="$(basename -- "$root")"
  stage="$parent/.$name.update.$$"; previous="$parent/.$name.previous.$$"
  [[ ! -e "$stage" && ! -e "$previous" ]] || { opsforge_error "Temporary path already exists next to $root."; return 1; }
  opsforge_self_priv "$parent" mkdir -m 0755 "$stage" || return 1
  # Plain copy (no -a) so a root-owned install stays root-owned.
  if ! opsforge_self_priv "$parent" cp -R "$source/." "$stage/" ||
     ! opsforge_self_priv "$parent" chmod -R u=rwX,go=rX "$stage" ||
     ! opsforge_self_priv "$parent" find "$stage" -type f -name '*.sh' -exec chmod 0755 {} +; then
    opsforge_self_priv "$parent" rm -rf -- "$stage"; opsforge_error 'Could not stage the new version.'; return 1
  fi
  opsforge_self_priv "$parent" mv -- "$root" "$previous" || { opsforge_self_priv "$parent" rm -rf -- "$stage"; opsforge_error "Could not move $root aside."; return 1; }
  if ! opsforge_self_priv "$parent" mv -- "$stage" "$root"; then
    opsforge_self_priv "$parent" mv -- "$previous" "$root"
    opsforge_self_priv "$parent" rm -rf -- "$stage"
    opsforge_error 'Could not install the new version; the previous version was restored.'; return 1
  fi
  opsforge_self_priv "$parent" rm -rf -- "$previous" || opsforge_warn "Could not remove the previous version at $previous."
}

# shellcheck disable=SC2120 # called with no options from the console menu
opsforge_self_update() {
  local target='' force=0 check_only=0 current tag work rc
  while (($#)); do
    case "$1" in
      --version) [[ -n "${2:-}" ]] || { opsforge_error '--version needs a release tag, for example v0.3.3.'; return 2; }; target="$2"; shift;;
      --version=*) target="${1#*=}";;
      --force) force=1;;
      --check) check_only=1;;
      -y|--yes) export OPFORGE_ASSUME_YES=1;;
      -h|--help) opsforge_help update; return 0;;
      *) opsforge_error "Unknown option for update: $1"; opsforge_help update >&2; return 2;;
    esac
    shift
  done
  [[ -z "$target" || "$target" == v* ]] || target="v$target"
  for bin in curl jq tar sha256sum awk; do opsforge_require "$bin" || return $?; done
  opsforge_self_check_tree "$OPSFORGE_ROOT" || return 1
  current="$(opsforge_self_current_version)"
  if [[ -n "$target" ]]; then tag="$target"; else tag="$(opsforge_self_latest_tag)" || return 1; fi
  opsforge_self_valid_tag "$tag" || { opsforge_error "Invalid release tag: $tag"; return 2; }

  if [[ "${tag#v}" == "$current" && "$force" != 1 ]]; then
    opsforge_success "OpsForge $current is up to date."; return 0
  fi
  if [[ -z "$target" && "$force" != 1 ]] && ! opsforge_self_version_gt "${tag#v}" "$current"; then
    opsforge_success "OpsForge $current is newer than the latest release ($tag). Nothing to do."; return 0
  fi
  if ((check_only)); then printf 'Update available: %s -> %s\n' "$current" "${tag#v}"; return 0; fi
  if [[ -e "$OPSFORGE_ROOT/.git" ]]; then
    opsforge_error "$OPSFORGE_ROOT is a Git checkout. Update it with: git -C '$OPSFORGE_ROOT' pull --ff-only"
    return 1
  fi

  work="$(mktemp -d)"
  if opsforge_self_fetch_release "$tag" "$work" &&
     opsforge_self_confirm "Replace OpsForge $current in $OPSFORGE_ROOT with ${tag#v}?" &&
     opsforge_self_swap "$work/unpack"; then rc=0; else rc=1; fi
  rm -rf "$work"
  if ((rc == 0)); then
    opsforge_audit "self:update:$current->${tag#v}" success
    opsforge_success "Updated OpsForge $current -> ${tag#v}. Configuration and data were not touched."
  else
    opsforge_audit "self:update:$current->${tag#v}" failed
  fi
  return "$rc"
}

# Remove a configuration/data/log directory, refusing anything too broad.
opsforge_self_remove_dir() {
  local dir="$1"
  [[ -n "$dir" && -e "$dir" ]] || return 0
  dir="$(readlink -f -- "$dir")"
  case "$dir" in
    /|/*/..|"$HOME"|"$HOME/.config"|"$HOME/.local"|"$HOME/.local/share"|"$HOME/.local/state"|/etc|/home|/opt|/root|/usr|/var)
      opsforge_warn "Not removing $dir: path is too broad. Remove it by hand if you are sure."; return 1;;
  esac
  rm -rf -- "$dir" && printf '  removed %s\n' "$dir"
}

opsforge_self_remove_timers() {
  local unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user" timer
  compgen -G "$unit_dir/opsforge-backup-*" >/dev/null || return 0
  for timer in "$unit_dir"/opsforge-backup-*.timer; do
    [[ -e "$timer" ]] || continue
    systemctl --user disable --now "$(basename -- "$timer")" >/dev/null 2>&1 || true
  done
  rm -f -- "$unit_dir"/opsforge-backup-*.service "$unit_dir"/opsforge-backup-*.timer
  systemctl --user daemon-reload >/dev/null 2>&1 || true
  printf '  removed OpsForge backup timers from %s\n' "$unit_dir"
}

# shellcheck disable=SC2120 # called with no options from the console menu
opsforge_self_uninstall() {
  local purge='' root="$OPSFORGE_ROOT" launcher checkout=0 choice
  local -a launchers=()
  while (($#)); do
    case "$1" in
      --purge) purge=1;;
      --keep-data) purge=0;;
      -y|--yes) export OPFORGE_ASSUME_YES=1;;
      -h|--help) opsforge_help uninstall; return 0;;
      *) opsforge_error "Unknown option for uninstall: $1"; opsforge_help uninstall >&2; return 2;;
    esac
    shift
  done
  opsforge_self_check_tree "$root" || return 1
  [[ -e "$root/.git" ]] && checkout=1
  mapfile -t launchers < <(opsforge_self_launchers)

  printf 'This removes OpsForge from this machine:\n'
  for launcher in "${launchers[@]}"; do printf '  launcher  %s\n' "$launcher"; done
  if ((checkout)); then printf '  (code at %s is a Git checkout and is kept)\n' "$root"
  else printf '  program   %s\n' "$root"; fi

  if [[ -z "$purge" ]]; then
    purge=0
    if [[ "${OPFORGE_ASSUME_YES:-0}" != 1 && -t 0 ]] && command -v gum >/dev/null 2>&1; then
      choice="$(gum choose --header 'Configuration, data and logs' 'Keep them' 'Remove them too')" || return 1
      [[ "$choice" == 'Remove them too' ]] && purge=1
    fi
  fi
  if ((purge)); then
    printf '  config    %s\n  data      %s\n  logs      %s\n  OpsForge backup timers (systemd user units)\n' \
      "$OPFORGE_CONFIG_DIR" "$OPFORGE_DATA_DIR" "$OPFORGE_LOG_DIR"
    printf 'Remote backups in your storage provider and running applications are not touched.\n'
  else
    printf 'Configuration, data and logs are kept:\n  %s\n  %s\n  %s\n' "$OPFORGE_CONFIG_DIR" "$OPFORGE_DATA_DIR" "$OPFORGE_LOG_DIR"
  fi
  opsforge_self_confirm 'Uninstall OpsForge?' || { opsforge_info 'Uninstall cancelled.'; return 1; }
  if ((purge)) && [[ "${OPFORGE_ASSUME_YES:-0}" != 1 ]]; then
    opsforge_self_confirm 'Permanently delete OpsForge configuration, data and logs?' || { opsforge_info 'Uninstall cancelled.'; return 1; }
  fi
  opsforge_audit "self:uninstall:purge=$purge" started

  for launcher in "${launchers[@]}"; do
    if opsforge_self_priv "$(dirname -- "$launcher")" rm -f -- "$launcher"; then printf '  removed %s\n' "$launcher"; fi
  done
  if ((!checkout)); then
    if ! opsforge_self_priv "$(dirname -- "$root")" rm -rf -- "$root"; then opsforge_error "Could not remove $root."; return 1; fi
    printf '  removed %s\n' "$root"
  fi
  if ((purge)); then
    opsforge_self_remove_timers
    opsforge_self_remove_dir "$OPFORGE_CONFIG_DIR"
    opsforge_self_remove_dir "$OPFORGE_DATA_DIR"
    opsforge_self_remove_dir "$OPFORGE_LOG_DIR"
  fi
  printf '\033[32m[OK]\033[0m OpsForge was uninstalled.\n'
}

# Console screens. They follow ui/ui.sh: Esc or Back returns, each action runs
# on its own screen through ui_action.
self_menu_update() {
  # shellcheck disable=SC2119
  opsforge_self_update || return
  ui_pause
  # The program tree was replaced; restart the console on the new version.
  ui_session_end
  exec "$OPSFORGE_ROOT/opsforge.sh"
}

self_menu_uninstall() {
  # shellcheck disable=SC2119
  opsforge_self_uninstall || return
  ui_pause
  ui_session_end
  exit 0
}

self_menu() {
  while true; do
    local c
    c="$(ui_menu 'OpsForge' 'Help' 'Check for updates' 'Update OpsForge' 'Uninstall OpsForge')" || return 0
    case "$c" in
      Help) opsforge_help | gum pager || true;;
      'Check for updates') ui_action "$c" opsforge_self_update --check;;
      'Update OpsForge') ui_action "$c" self_menu_update;;
      'Uninstall OpsForge') ui_action "$c" self_menu_uninstall;;
    esac
  done
}
