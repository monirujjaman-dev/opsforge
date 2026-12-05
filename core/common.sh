#!/usr/bin/env bash
opsforge_timestamp() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
opsforge_id() { printf '%s-%s' "$(date -u '+%Y%m%dT%H%M%S')" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"; }
opsforge_require() { command -v "$1" >/dev/null 2>&1 || { printf 'Required command not found: %s\n' "$1" >&2; return 127; }; }
opsforge_safe_name() { [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,62}$ ]]; }
opsforge_require_safe_name() { opsforge_safe_name "$1" || { opsforge_error "Invalid identifier: $1"; return 2; }; }
opsforge_file_exists() { [[ -f "$1" ]]; }
opsforge_atomic_write() {
  local target="$1" dir tmp
  dir="$(dirname -- "$target")"; mkdir -p "$dir"; tmp="$(mktemp "$dir/.opsforge.XXXXXX")"
  cat > "$tmp"; chmod 600 "$tmp"; mv -f -- "$tmp" "$target"
}
opsforge_now_epoch() { date +%s; }
opsforge_trim() { sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }
